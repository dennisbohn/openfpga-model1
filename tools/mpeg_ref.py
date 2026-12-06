#!/usr/bin/env python3
"""MPEG-1 Layer II as MAME's DSB board decodes it (src/devices/sound/mpeg_audio.cpp, mame0289,
BSD-3-Clause, Olivier Galibert), for the music of Star Wars Arcade: the reference for a decoder in
the core. Only what that game's data uses is built: Layer II, 32 kHz, 128 kbit/s, two channels
(stereo, no joint stereo), no CRC. Frames are found by MAME's rule: a bit-wise search for 0xFFF
followed by the bits 110 (MPEG-1, Layer II); the music ROM's frames start three bits into a byte.

    tools/mpeg_ref.py scan                  the streams in the music ROMs (where frames follow each
                                            other without a gap)
    tools/mpeg_ref.py wav N [seconds]       decode stream N (from scan) to build/dsb/stream_N.wav
    tools/mpeg_ref.py fixed N [bits]        decode stream N also in fixed point (the hardware's way)
                                            and print how far it is from the double-precision result

The arithmetic follows MAME: the scale factors and the dequantisation in double precision, the
"simplest idct32 ever" (a 32 x 32 matrix of cosines) into a buffer of 1024 values per channel,
the 512-tap window, output * 32768 + 0.5, truncated toward zero and clamped. Sums are formed with
numpy, so their order (and in rare cases the last bit of an output value) can differ from MAME's.
"""
import os
import sys
import wave

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
OUT = os.path.join(ROOT, "build", "dsb")
SRC = os.path.join(ROOT, "build", "dsb", "mame", "mpeg_audio.cpp")

# ---------------------------------------------------------------- MAME's tables (from its source)


def c_array(name):
    """the numbers of a static table in mpeg_audio.cpp, flattened"""
    text = open(SRC).read()
    i = text.index(name)
    i = text.index("{", i)
    depth = 0
    j = i
    while True:
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                break
        j += 1
    body = text[i:j]
    out = []
    for tok in body.replace("{", " ").replace("}", " ").replace("\n", " ").split(","):
        tok = tok.strip()
        if tok:
            out.append(tok)
    return out


SCALEFACTORS = np.array([float(x) for x in c_array("mpeg_audio::s_scalefactors[64]")])
SYNTH = np.array([float(x) for x in c_array("mpeg_audio::s_synthesis_filter[512]")])
PARAM_INDEX = np.array([int(x) for x in c_array("mpeg_audio::s_layer2_param_index[2][4][16]")]).reshape(2, 4, 16)
BAND_VALUES = np.array([int(x) for x in c_array("mpeg_audio::s_band_parameter_indexed_values[5][32][17]")]).reshape(5, 32, 17)
BAND_BITS = np.array([int(x) for x in c_array("mpeg_audio::s_band_parameter_index_bits_count[5][32]")]).reshape(5, 32)
TOTAL_BANDS = [27, 30, 8, 12, 30]
# band_info: modulo, s1, bits, cube_bits, s4, s5, range, s7, scale, offset (as MAME declares it)
BAND_INFOS = []
for row in c_array("mpeg_audio::s_band_infos[18]"):
    pass
_raw = c_array("mpeg_audio::s_band_infos[18]")
for k in range(18):
    f = _raw[10 * k:10 * k + 10]
    BAND_INFOS.append(dict(modulo=int(f[0], 0), bits=int(f[2]), cube_bits=int(f[3]),
                           scale=eval(f[8].replace("1.0/", "1.0/").strip()) if f[8] != "0" else 0.0,
                           offset=eval(f[9]) if f[9] != "0" else 0.0))
COS = np.array([[np.cos(i * (2 * j + 1) * np.pi / 64) for j in range(32)] for i in range(32)])


# ---------------------------------------------------------------- the bit stream


class Bits:
    def __init__(self, data):
        self.bits = np.unpackbits(np.frombuffer(data, dtype=np.uint8))
        self.pos = 0

    def gb(self, n):
        v = 0
        for k in range(n):
            v = (v << 1) | int(self.bits[self.pos + k])
        self.pos += n
        return v


def rom():
    d = open(os.path.join(LOCAL, "mame", "roms", "swa", "mpr-16514.57"), "rb").read()
    d += open(os.path.join(LOCAL, "mame", "roms", "swa", "mpr-16515.58"), "rb").read()
    return d


def frame_starts(data):
    """bit positions of the 15-bit pattern 0xFFF + 110"""
    b = np.unpackbits(np.frombuffer(data, dtype=np.uint8))
    w = np.lib.stride_tricks.sliding_window_view(b, 15)
    pat = np.array([1] * 12 + [1, 1, 0], dtype=np.uint8)
    return np.nonzero(np.all(w == pat, axis=1))[0]


def streams(data):
    """runs of frames that follow each other (frame length 576 bytes at 128 kbit/s, 32 kHz)"""
    hits = set(int(h) for h in frame_starts(data))
    flen = 144 * 128000 // 32000 * 8
    out = []
    seen = set()
    for h in sorted(hits):
        if h in seen:
            continue
        n = 0
        p = h
        while p in hits:
            seen.add(p)
            n += 1
            p += flen
        if n >= 3:
            out.append((h, n))
    return out


# ---------------------------------------------------------------- the decoder (MAME's steps)


def q(x, frac):
    """x rounded to a fixed-point value with `frac` fraction bits (None: unchanged)"""
    return x if frac is None else np.round(np.asarray(x) * (1 << frac)) / (1 << frac)


class Decoder:
    def __init__(self, qs=None, qc=None, qv=None, qw=None):
        """qs, qc, qv, qw: fraction bits of the subband samples, the cosines, the 1024-value
        buffer and the window (None: double precision, MAME's way)"""
        self.buf = np.zeros((2, 1024))
        self.bpos = [512, 512]
        self.qs, self.qv = qs, qv
        self.cos = q(COS, qc)
        self.win = q(SYNTH, qw)

    def frame(self, bs):
        """one frame at the bit stream's position (just after the 15-bit sync); 1152 x 2 samples"""
        prot = bs.gb(1)
        bitrate_index = bs.gb(4)
        srate = bs.gb(2)
        bs.gb(1)
        bs.gb(1)
        stereo_mode = bs.gb(2)
        bs.gb(2)                       # mode extension (joint stereo only)
        bs.gb(2)
        bs.gb(2)
        if not prot:
            bs.gb(16)
        assert stereo_mode == 0 and srate == 2 and bitrate_index == 8, "not the format of this game"
        ch = 2
        pidx = PARAM_INDEX[ch - 1][srate][bitrate_index]
        total = TOTAL_BANDS[pidx]
        # bit allocation
        alloc = np.zeros((2, 32), dtype=int)
        for band in range(total):
            for c in range(ch):
                alloc[c][band] = BAND_VALUES[pidx][band][bs.gb(BAND_BITS[pidx][band])]
        # scale factor selection and scale factors
        scfsi = np.zeros((2, 32), dtype=int)
        for band in range(total):
            for c in range(ch):
                if alloc[c][band]:
                    scfsi[c][band] = bs.gb(2)
        scf = np.zeros((2, 3, 32), dtype=int)
        for band in range(total):
            for c in range(ch):
                if alloc[c][band]:
                    s = scfsi[c][band]
                    if s == 0:
                        scf[c][0][band] = bs.gb(6); scf[c][1][band] = bs.gb(6); scf[c][2][band] = bs.gb(6)
                    elif s == 1:
                        v = bs.gb(6); scf[c][0][band] = v; scf[c][1][band] = v; scf[c][2][band] = bs.gb(6)
                    elif s == 2:
                        v = bs.gb(6); scf[c][0][band] = v; scf[c][1][band] = v; scf[c][2][band] = v
                    else:
                        scf[c][0][band] = bs.gb(6); v = bs.gb(6); scf[c][1][band] = v; scf[c][2][band] = v
        amp = np.zeros((2, 3, 32))
        for band in range(total):
            for c in range(ch):
                if alloc[c][band]:
                    for step in range(3):
                        amp[c][step][band] = SCALEFACTORS[scf[c][step][band]]
        out = np.zeros((1152, 2), dtype=np.int16)
        n = 0
        for upper in range(3):
            for middle in range(4):
                bdata = np.zeros((2, 3, 32))
                for band in range(total):
                    for c in range(ch):
                        bdata[c, :, band] = self.triplet(bs, alloc[c][band]) * amp[c][upper][band]
                for lower in range(3):
                    for c in range(ch):
                        p = self.bpos[c]
                        self.buf[c][p:p + 32] = q(self.cos @ q(bdata[c][lower], self.qs), self.qv)
                        out[n:n + 32, c] = self.synth(self.buf[c][p + 16:], self.win)
                        self.bpos[c] -= 32
                        if self.bpos[c] < 0:
                            self.buf[c][17 * 32:32 * 32] = self.buf[c][0:15 * 32].copy()
                            self.bpos[c] = 16 * 32
                    n += 32
        return out

    @staticmethod
    def triplet(bs, idx):
        if idx == 0:
            return np.zeros(3)
        info = BAND_INFOS[idx]
        if idx in (1, 2, 4):
            m = info["modulo"]
            v = bs.gb(info["cube_bits"])
            vals = [v % m, (v // m) % m, (v // m // m) % m]
        else:
            vals = [bs.gb(info["bits"]) for _ in range(3)]
        scale = float(1 << (info["bits"] - 1))
        return np.array([((x - scale) / scale + info["offset"]) * info["scale"] for x in vals])

    @staticmethod
    def synth(inp, win):
        """MAME's resynthesis and scale_and_clamp for 32 samples"""
        o = np.zeros(32)
        for j in range(0, 512, 64):
            for i in range(16):
                o[i] += inp[i + j] * win[i + j] - inp[32 - i + j] * win[32 + i + j]
            o[16] -= inp[16 + j] * win[32 + 16 + j]
            for i in range(17, 32):
                o[i] -= inp[32 - i + j] * win[i + j] + inp[i + j] * win[32 + i + j]
        v = o * 32768 + 0.5
        return np.clip(np.trunc(v), -32768, 32767).astype(np.int16)


def decode(data, start_bit, frames, **quant):
    bs = Bits(data)
    dec = Decoder(**quant)
    out = []
    for k in range(frames):
        bs.pos = start_bit + k * 576 * 8 + 15
        out.append(dec.frame(bs))
    return np.concatenate(out)


def main():
    data = rom()
    st = streams(data)
    if sys.argv[1] == "scan":
        tot = 0
        for k, (h, n) in enumerate(st):
            tot += n
            print(f"stream {k:2d}: byte {h // 8:07x} bit {h % 8}, {n} frames, {n * 1152 / 32000:6.1f} s")
        print(f"{len(st)} streams, {tot} frames, {tot * 1152 / 32000:.0f} s")
        return
    k = int(sys.argv[2])
    h, n = st[k]
    if sys.argv[1] == "wav":
        secs = float(sys.argv[3]) if len(sys.argv) > 3 else 10.0
        n = min(n, int(secs * 32000 / 1152) + 1)
        pcm = decode(data, h, n)
        os.makedirs(OUT, exist_ok=True)
        path = os.path.join(OUT, f"stream_{k}.wav")
        with wave.open(path, "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(32000)
            w.writeframes(pcm.astype("<i2").tobytes())
        print(f"{len(pcm)} samples, {path}")
    if sys.argv[1] == "fixed":
        n = min(n, int(sys.argv[3]) if len(sys.argv) > 3 else 100)
        ref = decode(data, h, n).astype(int)
        for qs, qc, qv, qw in ((23, 17, 17, 17), (20, 15, 15, 15), (17, 15, 13, 15), (15, 14, 12, 14),
                               (17, 17, 15, 17), (15, 15, 13, 15)):
            got = decode(data, h, n, qs=qs, qc=qc, qv=qv, qw=qw).astype(int)
            d = got - ref
            print(f"fraction bits: samples {qs}, cosines {qc}, buffer {qv}, window {qw}: "
                  f"max difference {np.abs(d).max()}, mean {np.abs(d).mean():.3f}, "
                  f"equal {100 * np.mean(d == 0):.1f} %")


if __name__ == "__main__":
    main()
