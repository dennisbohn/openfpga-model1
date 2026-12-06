#!/usr/bin/env python3
"""The input helper's table (rtl/m1/m1_inlayer.sv has the format) from a game's rules:

    tools/inlayer.py [games/vr/input_layer.json]     writes build/image/vr_input.bin (256 bytes)
                                                      and inlayer.mem (64 words, for $readmemh)

The table is a file of its own next to the game's image (vr_input.bin, core/data.json's slot 3,
loaded to 140_6000 of the core's memory space); the image holds the game's ROMs only.
"""
import json
import os
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KEYS = {"up": 0, "down": 1, "left": 2, "right": 3, "a": 4, "b": 5, "x": 6, "y": 7, "l": 8, "r": 9,
        "l2": 10, "r2": 11, "l3": 12, "r3": 13, "select": 14, "start": 15}
MAGIC = 0x494C3031


def num(x):
    return int(x, 0) if isinstance(x, str) else int(x)


def table(path):
    j = json.load(open(path, encoding="utf-8"))
    inputs = j["inputs"]
    watches = list(j["watches"])
    assert len(watches) <= 4, "four watches at most"
    w = [0] * 64
    pos = bytearray(64)
    npos = 0
    w[0] = MAGIC
    for k, name in enumerate(watches):
        w[1 + k] = num(j["watches"][name]) & 0x3ffffff
    for key, target in j.get("base", {}).items():
        k = KEYS[key]
        w[5 + k // 8] |= inputs[target] << (4 * (k % 8))
        w[7] |= 1 << k
    modes = j["modes"]
    assert len(modes) <= 4, "four modes at most"
    entries = []
    for m, mode in enumerate(modes):
        conds = mode["when"]
        assert 1 <= len(conds) <= 2, "one or two conditions a mode"
        for c, cond in enumerate(conds):
            mask = num(cond["mask"])
            w[8 + 4 * m + c] = 1 << 31 | watches.index(cond["watch"]) << 24 | mask << 8 | (num(cond["value"]) & mask)
        block = 0
        for key in mode.get("block", []):
            block |= 1 << KEYS[key]
        if "wheel" in mode:
            wh = mode["wheel"]
            p = wh["positions"]
            assert npos + len(p) <= 64, "64 positions at most"
            assert 0 <= wh.get("start", 0) < len(p)
            pos[npos:npos + len(p)] = bytes(p)
            w[10 + 4 * m] = 1 << 31 | (1 << 30 if wh.get("repeat") else 0) | wh.get("start", 0) << 16 | len(p) << 8 | npos
            npos += len(p)
        w[11 + 4 * m] = block
        for key, target in mode.get("keys", {}).items():
            entries.append(1 << 31 | m << 27 | KEYS[key] << 23 | inputs[target] << 16)
        if "cycle" in mode:
            cy = mode["cycle"]
            nxt = 0
            for v in range(4):
                nxt |= inputs[cy["next"][str(v)]] << (4 * v)
            entries.append(1 << 31 | 1 << 30 | m << 27 | KEYS[cy["key"]] << 23 | watches.index(cy["watch"]) << 21 | nxt)
    assert len(entries) <= 8, "eight entries at most"
    for k, e in enumerate(entries):
        w[24 + k] = e
    # (Word 32, bytes 0 and 1, held the steering's rates, at last "smooth", the game's own number for the core
    # menu's "Smooth Steering"; that is gone since 2026-12-06 - the d-pad steers at once again.)
    # "lever": the thrust lever of a game with flight controls (rtl/m1/m1_lever.sv), the word's other two bytes:
    # "rate" counts a frame (0: 4 a frame as without rules; 172 and more: at once), "rest" where it goes back to
    # when neither key is held (28 open .. 200 closed; 0: it stays where it is put).
    assert "ramp" not in j and "smooth" not in j, '"ramp" and "smooth" are gone (Smooth Steering, 2026-12-06)'
    lv = j.get("lever", {})
    assert int(lv.get("rest", 0)) == 0 or 28 <= int(lv["rest"]) <= 200, "the lever rests between 28 and 200"
    w[32] = (int(lv.get("rate", 0)) & 255) << 16 | (int(lv.get("rest", 0)) & 255) << 24
    for k in range(16):
        w[48 + k] = struct.unpack_from("<I", pos, 4 * k)[0]
    return w


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "games", "vr", "input_layer.json")
    w = table(path)
    out = os.path.join(ROOT, "build", "image")
    os.makedirs(out, exist_ok=True)
    name = os.path.basename(os.path.dirname(os.path.abspath(path))) + "_input.bin"     # games/<game>/ -> <game>_input.bin
    open(os.path.join(out, name), "wb").write(struct.pack("<64I", *w))
    open(os.path.join(out, "inlayer.mem"), "w").write("".join(f"{x:08x}\n" for x in w))
    print("input helper's table:", sum(1 for x in w if x), "words used,", os.path.join(out, name))


if __name__ == "__main__":
    main()
