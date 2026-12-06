#!/usr/bin/env python3
"""Compare the 3D layer of a frame of the system simulation (sim/m1sys/tb_m1sys.sv writes
build/sim/m1sys/g3d_<n>.txt) with MAME's 3D layer of the frame two earlier, as
tools/render_ref.py draws it from tools/mame/dump_render.lua's dump (which equals MAME).

    python tools/g3d_frame_cmp.py 422 build/mamerun/render/420 [--png out.png] [--img build/image/swa.img --tag swa_]

The 3D layer shows a picture two frames after MAME (docs/stage4.md), so the simulation's
frame n is compared with MAME's frame n - 2.
"""
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from render_ref import FrameDump, PolyRom, Renderer, ROOT, WIDTH, HEIGHT  # noqa: E402


def main():
    n, directory = int(sys.argv[1]), sys.argv[2]
    rom = sys.argv[sys.argv.index("--img") + 1] if "--img" in sys.argv else romset.DEFAULT
    tag = sys.argv[sys.argv.index("--tag") + 1] if "--tag" in sys.argv else ""
    got = []
    for line in open(os.path.join(ROOT, "build", "sim", "m1sys", f"g3d_{tag}{n}.txt")):
        v = int(line, 16)
        got.append(v & 0xffffff if v >> 24 else -1)
    ref = Renderer(PolyRom(rom), FrameDump(directory)).run()
    # the dots of the 0x41 pass (Star Wars' opening text) are shown over the 3D layer's
    want = [a if a >= 0 else b for y in range(HEIGHT) for a, b in zip(ref.above.pix[y], ref.below.pix[y])]
    bad = [i for i, (a, b) in enumerate(zip(got, want)) if a != b]
    covered = sum(1 for c in want if c >= 0)
    print(f"frame {n} against MAME's {directory}: {len(want)} dots ({covered} of the 3D layer), "
          f"{len(bad)} differ" + (f", first at x {bad[0] % WIDTH} y {bad[0] // WIDTH}: "
                                  f"{got[bad[0]]:x} instead of {want[bad[0]]:x}" if bad else ""))
    if "--png" in sys.argv:
        import zlib
        import struct
        out = sys.argv[sys.argv.index("--png") + 1]
        rows = b"".join(b"\0" + b"".join(
            bytes(((0xff0000 if got[y * WIDTH + x] != want[y * WIDTH + x] else max(got[y * WIDTH + x], 0)) >> s) & 0xff
                  for s in (16, 8, 0)) for x in range(WIDTH)) for y in range(HEIGHT))

        def chunk(t, d):
            return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
        with open(out, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", WIDTH, HEIGHT, 8, 2, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
        print(out)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
