#!/usr/bin/env python3
"""The test of the whole 3D layer (rtl/g3d/g3d_top.sv) on one frame of MAME: the same memory,
palette and walker state as sim/g3d/gen_walk.py, and the 3D layer's picture as
tools/render_ref.py draws it (which equals MAME's).

    sim/g3d/gen_chain.py build/mamerun/render/5312      writes build/sim/g3d_chain/
    sim/g3d/gen_chain.py --check                        compares D's picture with it
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
sys.path.insert(0, os.path.join(ROOT, "sim", "g3d"))
sys.path.insert(0, os.path.join(ROOT, "sim", "geo"))
import gen_walk  # noqa: E402
from render_ref import FrameDump, PolyRom, Renderer, WIDTH, HEIGHT  # noqa: E402
from hw3d_model import decode_colour  # noqa: E402

OUT = os.path.join(ROOT, os.environ.get("G3D_OUT", os.path.join("build", "sim", "g3d_chain")))


def generate(directory):
    gen_walk.OUT = OUT
    gen_walk.generate(directory)
    frame = FrameDump(directory)
    ref = Renderer(PolyRom(None), frame).run()
    with open(os.path.join(OUT, "expect_picture.txt"), "w") as f:
        for y in range(HEIGHT):
            # a dot of the 0x41 pass (bit 31 set here) is drawn over the 3D layer's
            f.writelines(f"{(a | 0x80000000) if a >= 0 else (b & 0xffffffff):08x}\n"
                         for a, b in zip(ref.above.pix[y], ref.below.pix[y]))
    print(f"picture: {ref.below.covered()} dots of the 3D layer, {ref.above.covered()} of the 0x41 pass")


def check():
    want = [int(x, 16) for x in open(os.path.join(OUT, "expect_picture.txt"))]
    want = [-1 if w == 0xffffffff else w for w in want]
    got = []
    for line in open(os.path.join(OUT, "picture.txt")):
        q = int(line, 16)
        got.append((decode_colour(q & 0xffff) | (0x80000000 if q & 0x20000 else 0)) if q & 0x10000 else -1)
    if len(got) != WIDTH * HEIGHT:
        print(f"FAIL {len(got)} dots read, {WIDTH * HEIGHT} expected")
        return 1
    bad = [(i % WIDTH, i // WIDTH) for i, (a, b) in enumerate(zip(got, want)) if a != b]
    covered = sum(1 for w in want if w >= 0)
    print(f"{WIDTH * HEIGHT} dots compared ({covered} of the 3D layer), {len(bad)} differ"
          + (f", first at x {bad[0][0]} y {bad[0][1]}" if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        sys.exit(check())
    generate(sys.argv[1])
