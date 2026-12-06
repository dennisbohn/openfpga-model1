#!/usr/bin/env python3
"""The data between the stages of tools/hw3d_model.py, as files a testbench can read, so that
each hardware block of the 3D chain can be checked alone against the model (which equals
MAME dot for dot).

    python tools/hw3d_dump.py build/mamerun/render/5312 [out_dir]

writes into out_dir (default build/hw3d/<frame>), all numbers hexadecimal, one item a line:
  records.txt  stage A's output in emission order: seq group above key colour16 moire
               x0 y0 x1 y1 x2 y2 x3 y3   (key = the float's bits, colour16 = bit 15 half
               brightness, 14:0 RGB; coordinates as 32-bit two's complement)
  groups.txt   above x_left x_right y_top y_bottom first count   (the group's scissor)
  order.txt    stage B's output: per group, the seq numbers in drawing order, one a line,
               each group introduced by a line "g <group>"
  spans.txt    stage C's output: "r <layer> <row> <n>" and the row's n span words
  runs.txt     stage D's output: "r <layer> <row> <n>" and the row's n run words
"""
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from render_ref import FrameDump, PolyRom, ROOT, HEIGHT  # noqa: E402
from hw3d_model import Geometry, EdgeWalker, sort_group, resolve_row  # noqa: E402


def u32(v):
    return v & 0xffffffff


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    frame = FrameDump(sys.argv[1])
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "build", "hw3d", str(frame.frame))
    os.makedirs(out, exist_ok=True)
    rom = PolyRom(os.environ.get("G3D_IMG") or romset.DEFAULT)
    geo = Geometry(rom, frame).run()

    with open(os.path.join(out, "records.txt"), "w") as f:
        for r in geo.records:
            pts = " ".join(f"{u32(x):x} {u32(y):x}" for x, y in r.pts)
            f.write(f"{r.seq:x} {r.group:x} {int(r.above):x} {r.key:08x} {r.colour:04x} {int(r.moire):x} {pts}\n")
    walker = EdgeWalker()
    with open(os.path.join(out, "groups.txt"), "w") as fg, open(os.path.join(out, "order.txt"), "w") as fo:
        for g, (above, sc, first, count) in enumerate(geo.groups):
            fg.write(f"{int(above):x} {u32(sc[0]):x} {u32(sc[1]):x} {u32(sc[2]):x} {u32(sc[3]):x} {first:x} {count:x}\n")
            ordered, _, _ = sort_group(geo.records[first:first + count])
            fo.write(f"g {g:x}\n")
            for r in ordered:
                fo.write(f"{r.seq:x}\n")
                walker.quad(r, sc)
    with open(os.path.join(out, "spans.txt"), "w") as fs, open(os.path.join(out, "runs.txt"), "w") as fr:
        for layer in (0, 1):
            for y in range(HEIGHT):
                words = walker.rows[layer][y]
                fs.write(f"r {layer:x} {y:x} {len(words):x}\n")
                fs.writelines(f"{w:08x}\n" for w in words)
                runs, _ = resolve_row(y, words)
                fr.write(f"r {layer:x} {y:x} {len(runs):x}\n")
                fr.writelines(f"{w:08x}\n" for w in runs)
    print(f"{out}: {len(geo.records)} records in {len(geo.groups)} groups, "
          f"{walker.words()} span words")
    return 0


if __name__ == "__main__":
    sys.exit(main())
