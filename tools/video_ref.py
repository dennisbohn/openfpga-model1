#!/usr/bin/env python3
"""The 2D layers alone as MAME draws them (tools/tile_ref.py) from memory dumps of tools/mame/dump_mem.lua,
and the comparison with the picture of sim/video/tb_video.sv (tools/sim_video.sh).

    tools/video_ref.py DIR FRAME [picture.ppm]

Writes build/sim/video/ref.png; with a picture: the number of differing dots, build/sim/video/diff.png
(left the core's picture, right the reference).
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tile_ref import Tiles, WIDTH, HEIGHT  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def pal5(v):
    return v << 3 | v >> 2


class Dump:
    def __init__(self, d, n):
        def words(name):
            b = open(os.path.join(d, f"mem_{n}_{name}.bin"), "rb").read()
            return struct.unpack(f"<{len(b) // 2}H", b)
        self.tile, self.char, self.palette = words("700000"), words("780000"), words("900000")

    def pen(self, k):
        v = self.palette[k]
        r, g, b = pal5(v & 31), pal5(v >> 5 & 31), pal5(v >> 10 & 31)
        if not v & 0x8000:
            r, g, b = r >> 1, g >> 1, b >> 1
        return r << 16 | g << 8 | b


def main():
    from PIL import Image
    f = Dump(sys.argv[1], int(sys.argv[2]))
    t = Tiles(f)
    pix = [[f.pen(0)] * WIDTH for _ in range(HEIGHT)]
    t.draw(pix, 6, opaque=True)
    t.draw(pix, 4, opaque=True)
    for layer in (2, 0, 7, 5, 3, 1):
        t.draw(pix, layer)
    os.makedirs(os.path.join(ROOT, "build", "sim", "video"), exist_ok=True)
    ref = Image.new("RGB", (WIDTH, HEIGHT))
    ref.putdata([(c >> 16, c >> 8 & 255, c & 255) for row in pix for c in row])
    ref.save(os.path.join(ROOT, "build", "sim", "video", "ref.png"))
    print("registers", " ".join(f"{x:04x}" for x in f.tile[0x5000:0x5008]), "| unsupported:", t.unsupported)
    if len(sys.argv) > 3:
        core = Image.open(sys.argv[3]).convert("RGB")
        a, b = list(core.getdata()), list(ref.getdata())
        bad = [k for k in range(len(a)) if a[k] != b[k]]
        print(f"{len(bad)} of {len(a)} dots differ")
        if bad:
            xs, ys = [k % WIDTH for k in bad], [k // WIDTH for k in bad]
            print(f"  x {min(xs)}..{max(xs)}, y {min(ys)}..{max(ys)}")
        both = Image.new("RGB", (WIDTH * 2, HEIGHT))
        both.paste(core, (0, 0))
        both.paste(ref, (WIDTH, 0))
        both.save(os.path.join(ROOT, "build", "sim", "video", "diff.png"))


if __name__ == "__main__":
    main()
