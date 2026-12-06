#!/usr/bin/env python3
"""The MPEG-1 Layer II decoder of the music board as the hardware computes it: integers only, bit
for bit what rtl/dsb/mpeg_l2.sv must give. tools/mpeg_ref.py is MAME's arithmetic (doubles); this
model is checked against it, and the RTL against this model.

    tools/mpeg_hw.py cmp [frames]      decode the music ROM's stream in both and compare
    tools/mpeg_hw.py wav [seconds]     the hardware's result as build/dsb/hw_0.wav

Only what Star Wars' data uses is built (tools/mpeg_ref.py): Layer II, stereo (mode 0 or 2),
32 kHz, 128 kbit/s, so MAME's parameter table 0 (27 bands); a frame of another kind is not decoded.
The frames are found as MAME finds them: from where the last frame's data ended, bit by bit,
twelve 1 bits and then the bits 110.

Fixed point (the numbers that matter for the RTL):
  dequantisation    P = n * SCALE[idx] (SCALE in Q1.24), shifted right by bits - 1 with rounding:
                    the sample before its scale factor, Q1.24 (n = x - s + offset * s, an integer)
  scale factor      S = P * SF[k] (SF in Q2.24) >> 25, rounded: the subband sample in Q3.23 (27 bits)
  matrix (idct32)   V[i] = sum_j S[j] * COS[i][j] (COS in Q1.25), >> 29, rounded: Q8.19 (27 bits)
  window            out[i] = sum of V * W (W in Q1.18, 20 bits), 16 products, kept whole
  output            trunc0(out * 32768 + 0.5) and clamped to 16 bits, as MAME's scale_and_clamp
The V values of the last 16 blocks (32 each) per channel are kept in a ring (MAME's 1024-value
buffer with its memmove is the same thing); they are never cleared, as in MAME, whose decoder
lives as long as the machine.
"""
import math
import os
import sys
import wave

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mpeg_ref as R  # noqa: E402

SF_FRAC, SCALE_FRAC, S_FRAC, COS_FRAC, V_FRAC, W_FRAC = 24, 24, 23, 25, 19, 18
if os.environ.get("MPEG_FRAC"):                    # trials: "sf,scale,s,cos,v,w"
    SF_FRAC, SCALE_FRAC, S_FRAC, COS_FRAC, V_FRAC, W_FRAC = (int(x) for x in os.environ["MPEG_FRAC"].split(","))


TRUNC = os.environ.get("MPEG_TRUNC", "1") == "1"   # the products cut off (floor), not rounded


def cut(x, n):
    """x / 2^n: floor (TRUNC) or rounded half up"""
    return x >> n if TRUNC else rnd_shift(x, n)


def rnd_shift(x, n):
    """x / 2^n rounded (half up), for Python ints"""
    return (x + (1 << (n - 1))) >> n if n > 0 else x


SF = [int(round(v * (1 << SF_FRAC))) for v in R.SCALEFACTORS]
SCALE = [int(round(b["scale"] * (1 << SCALE_FRAC))) for b in R.BAND_INFOS]
COS_BASE = [int(round(math.cos(k * math.pi / 64) * (1 << COS_FRAC))) for k in range(33)]


def cos_q(m):
    """cos(m pi / 64) from the 33 values of the first quarter, as the RTL forms it"""
    m &= 127
    if m <= 32:
        return COS_BASE[m]
    if m <= 64:
        return -COS_BASE[64 - m]
    if m <= 96:
        return -COS_BASE[m - 64]
    return COS_BASE[128 - m]


COS = np.array([[cos_q(i * (2 * j + 1)) for j in range(32)] for i in range(32)], dtype=np.int64)
W = np.array([int(round(v * (1 << W_FRAC))) for v in R.SYNTH], dtype=np.int64)
# parameter table 0 (MAME's s_band_parameter_indexed_values[0], s_band_parameter_index_bits_count[0])
T0_VALUES = R.BAND_VALUES[0]
T0_BITS = R.BAND_BITS[0]


class NotThisKind(Exception):
    pass


class HwDecoder:
    def __init__(self):
        self.ring = np.zeros((2, 16, 32), dtype=np.int64)     # V blocks, [channel][block][value]
        self.cur = [0, 0]                                     # the block written next

    # ---- one frame: bs.pos just after the 15 sync bits; 1152 x 2 samples
    def frame(self, bs):
        prot = bs.gb(1)
        bri = bs.gb(4)
        sri = bs.gb(2)
        bs.gb(2)
        mode = bs.gb(2)
        bs.gb(2)
        bs.gb(4)
        if not prot:
            bs.gb(16)
        if mode not in (0, 2) or R.PARAM_INDEX[1][sri][bri] != 0:
            raise NotThisKind((mode, sri, bri))
        total = 27
        alloc = [[0] * 32, [0] * 32]
        for band in range(total):
            for c in range(2):
                alloc[c][band] = int(T0_VALUES[band][bs.gb(int(T0_BITS[band]))])
        scfsi = [[0] * 32, [0] * 32]
        for band in range(total):
            for c in range(2):
                if alloc[c][band]:
                    scfsi[c][band] = bs.gb(2)
        scf = [[[0] * 32 for _ in range(3)] for _ in range(2)]
        for band in range(total):
            for c in range(2):
                if alloc[c][band]:
                    s = scfsi[c][band]
                    a = bs.gb(6)
                    if s == 0:
                        b, d = bs.gb(6), bs.gb(6)
                    elif s == 1:
                        b, d = a, bs.gb(6)
                    elif s == 2:
                        b, d = a, a
                    else:
                        b = bs.gb(6)
                        d = b
                    scf[c][0][band], scf[c][1][band], scf[c][2][band] = a, b, d
        out = np.zeros((1152, 2), dtype=np.int16)
        n = 0
        for upper in range(3):
            for middle in range(4):
                smp = np.zeros((2, 3, 32), dtype=np.int64)    # Q3.23
                for band in range(total):
                    for c in range(2):
                        idx = alloc[c][band]
                        if idx:
                            for k, x in enumerate(self.triplet(bs, idx)):
                                smp[c][k][band] = self.sample(x, idx, scf[c][upper][band])
                for lower in range(3):
                    for c in range(2):
                        out[n:n + 32, c] = self.block(c, smp[c][lower])
                    n += 32
        return out

    @staticmethod
    def triplet(bs, idx):
        info = R.BAND_INFOS[idx]
        if idx in (1, 2, 4):
            m = info["modulo"]
            v = bs.gb(info["cube_bits"])
            return [v % m, (v // m) % m, (v // m // m) % m]
        return [bs.gb(info["bits"]) for _ in range(3)]

    @staticmethod
    def sample(x, idx, k):
        """the subband sample in Q3.23"""
        info = R.BAND_INFOS[idx]
        bits = info["bits"]
        s = 1 << (bits - 1)
        nn = x - s + int(round(info["offset"] * s))           # (x - s)/s + offset, times s
        p = cut(nn * SCALE[idx], bits - 1)                     # Q1.24
        return cut(p * SF[k], SCALE_FRAC + SF_FRAC - S_FRAC)

    def block(self, c, s):
        """matrix, window, output: 32 samples of channel c"""
        v = COS @ s                                            # Q.48
        v = (v >> (S_FRAC + COS_FRAC - V_FRAC)) if TRUNC else             ((v + (1 << (S_FRAC + COS_FRAC - V_FRAC - 1))) >> (S_FRAC + COS_FRAC - V_FRAC))
        b = self.cur[c]
        self.ring[c][b] = v
        # MAME's input[r] = buffer[pos + 16 + r]: block (16 + r) // 32 after the newest, value
        # (16 + r) % 32
        flat = np.concatenate([self.ring[c][(b + k) % 16] for k in range(16)])

        def inp(r):
            return flat[16 + r]
        o = [0] * 32
        for j in range(0, 512, 64):
            for i in range(16):
                o[i] += int(inp(i + j)) * int(W[i + j]) - int(inp(32 - i + j)) * int(W[32 + i + j])
            o[16] -= int(inp(16 + j)) * int(W[32 + 16 + j])
            for i in range(17, 32):
                o[i] -= int(inp(32 - i + j)) * int(W[i + j]) + int(inp(i + j)) * int(W[32 + i + j])
        self.cur[c] = (b - 1) % 16
        f = V_FRAC + W_FRAC - 15                               # out * 32768 in Q.f
        res = []
        for x in o:
            y = x + (1 << (f - 1))                             # + 0.5
            t = y >> f if y >= 0 else -((-y) >> f)             # toward zero
            res.append(max(-32768, min(32767, t)))
        return res


def find_frame(bs, limit):
    """MAME's scan: twelve 1 bits, then 110; False if the limit comes first"""
    if limit - bs.pos < 16:
        return False
    sync = bs.gb(12)
    while True:
        while sync != 0xFFF and bs.pos < limit:
            sync = ((sync << 1) | bs.gb(1)) & 0xFFF
        if limit - bs.pos < 4:
            return False
        if bs.gb(3) == 6:
            return True
        bs.pos -= 3
        sync = ((sync << 1) | bs.gb(1)) & 0xFFF


def run(model, data, start_bit, frames, limit=None):
    bs = R.Bits(data)
    bs.pos = start_bit
    limit = limit or len(data) * 8
    out = []
    starts = []
    for _ in range(frames):
        try:
            if not find_frame(bs, limit):
                break
        except IndexError:                                   # the end of the ROM
            break
        starts.append(bs.pos - 15)
        try:
            out.append(model.frame(bs))
        except IndexError:                                   # a frame cut by the end of the ROM
            starts.pop()
            break
    return np.concatenate(out), starts


def write_rtl_tables():
    """rtl/dsb/mpeg_l2_pkg.sv: the small constant tables as functions (logic ROMs);
    rtl/dsb/mpeg_window.mem: the synthesis window for a block RAM ($readmemh, 20-bit words)"""
    out = ["// Written by tools/mpeg_hw.py rtl: the constant tables of rtl/dsb/mpeg_l2.sv. Do not edit.",
           "// From MAME's src/devices/sound/mpeg_audio.cpp (BSD-3-Clause, Olivier Galibert), in fixed point.",
           "package mpeg_l2_pkg;",
           "", f"// cos(k pi / 64), k = 0..32, Q1.{COS_FRAC}",
           "function automatic logic signed [26:0] cos_base(input logic [5:0] k);", "  case (k)"]
    out += [f"    6'd{k}: cos_base = 27'sd{v};" for k, v in enumerate(COS_BASE)]
    out += ["    default: cos_base = 27'sd0;", "  endcase", "endfunction", "",
            f"// MAME's scale factors, Q2.{SF_FRAC} (63: 0)",
            "function automatic logic signed [26:0] sf_tab(input logic [5:0] k);", "  case (k)"]
    out += [f"    6'd{k}: sf_tab = 27'sd{v};" for k, v in enumerate(SF)]
    out += ["    default: sf_tab = 27'sd0;", "  endcase", "endfunction", "",
            f"// the dequantisation's scale of a band parameter (1..17), Q1.{SCALE_FRAC}",
            "function automatic logic signed [26:0] scale_tab(input logic [4:0] idx);", "  case (idx)"]
    out += [f"    5'd{k}: scale_tab = 27'sd{v};" for k, v in enumerate(SCALE) if k]
    out += ["    default: scale_tab = 27'sd0;", "  endcase", "endfunction", "", "endpackage", ""]
    path = os.path.join(R.ROOT, "rtl", "dsb", "mpeg_l2_pkg.sv")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w", newline="\n").write("\n".join(out))
    print(path)
    path = os.path.join(R.ROOT, "rtl", "dsb", "mpeg_window.mem")
    # the signs of the window's terms are a matter of the address (a mod 64 below 16: +, else -):
    # they are stored with the values, so the circuit only adds
    open(path, "w", newline="\n").write("".join(f"{int(v if k % 64 < 16 else -v) & 0xfffff:05x}\n"
                                                for k, v in enumerate(W)))
    print(path)
    # rtl/dsb/mpeg_tab.mem: every constant table in one block ROM of 1024 x 27 bits (2026-11-23: as logic the
    # tables were the largest part of the decoder): 0-511 the window (signs as above), 512 + k cos_base(k),
    # 576 + k the scale factors, 640 + p the dequantisation's scale of band parameter p
    tab = [0] * 1024
    for k, v in enumerate(W):
        tab[k] = int(v if k % 64 < 16 else -v)
    for k, v in enumerate(COS_BASE):
        tab[512 + k] = int(v)
    for k, v in enumerate(SF):
        tab[576 + k] = int(v)
    for k, v in enumerate(SCALE):
        if k:
            tab[640 + k] = int(v)
    path = os.path.join(R.ROOT, "rtl", "dsb", "mpeg_tab.mem")
    open(path, "w", newline="\n").write("".join(f"{v & 0x7ffffff:07x}\n" for v in tab))
    print(path)


def main():
    if sys.argv[1] == "rtl":
        write_rtl_tables()
        return
    data = R.rom()
    h, n = R.streams(data)[0]
    if sys.argv[1] == "cmp":
        frames = int(sys.argv[2]) if len(sys.argv) > 2 else 200
        hw, st1 = run(HwDecoder(), data, h, frames)
        ref, st2 = run(R.Decoder(), data, h, frames)
        assert st1 == st2
        flen = 576 * 8
        odd = [k for k in range(1, len(st1)) if st1[k] - st1[k - 1] != flen]
        print(f"{len(st1)} frames found by MAME's scan, {len(odd)} not a frame length after the one before")
        d = hw.astype(int) - ref.astype(int)
        print(f"{len(d)} samples x 2: max difference {np.abs(d).max()}, mean {np.abs(d).mean():.4f}, "
              f"equal {100 * np.mean(d == 0):.2f} %")
    elif sys.argv[1] == "tbref":                   # the test bench's input and expected samples
        frames = int(sys.argv[2]) if len(sys.argv) > 2 else 20
        hw, st = run(HwDecoder(), data, h, frames)
        os.makedirs(R.OUT, exist_ok=True)
        open(os.path.join(R.OUT, "mpeg.bin"), "wb").write(data)
        with open(os.path.join(R.OUT, "tb_ref.txt"), "w") as f:
            f.write(f"{h:x} {len(data) * 8:x} {len(st)}\n")
            for l, r in hw:
                f.write(f"{int(l) & 0xffff:04x} {int(r) & 0xffff:04x}\n")
        print(f"{len(st)} frames, {len(hw)} sample pairs, start bit {h:x}")
    elif sys.argv[1] == "tbref2":                  # for sim/dsb/tb_dsb.sv: START END (byte addresses, hex) [frames]
        start, end = int(sys.argv[2], 16), int(sys.argv[3], 16)
        frames = int(sys.argv[4]) if len(sys.argv) > 4 else 12
        hw, st = run(HwDecoder(), data, start * 8, frames, limit=end * 8)
        os.makedirs(R.OUT, exist_ok=True)
        with open(os.path.join(R.ROOT, "build", "sim", "dsb", "dsb_ref.txt"), "w") as f:
            for l, r in hw:
                f.write(f"{int(l) & 0xffff:04x} {int(r) & 0xffff:04x}\n")
        print(f"{len(st)} frames from byte {start:x}, {len(hw)} sample pairs")
    elif sys.argv[1] == "wav":
        secs = float(sys.argv[2]) if len(sys.argv) > 2 else 10
        pcm, _ = run(HwDecoder(), data, h, int(secs * 32000 / 1152) + 1)
        path = os.path.join(R.OUT, "hw_0.wav")
        with wave.open(path, "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(32000)
            w.writeframes(pcm.astype("<i2").tobytes())
        print(path)


if __name__ == "__main__":
    main()
