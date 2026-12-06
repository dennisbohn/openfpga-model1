#!/usr/bin/env python3
"""Compare the 3D layer of tools/render_ref.py with the picture MAME made of the same frame.

    python tools/render_check.py build/mamerun/render/420 [more directories]

MAME's picture (snap.png) holds the tile layers too. They are rebuilt here with
tools/tile_ref.py from the dumped tile RAM, character RAM and palette, in the order of
screen_update: backdrop, layer 1 opaque, layer 0 category 0, the 3D layer, category 1 of all
four maps, then the objects of command 0x41 where the picture so far is near black. Two
comparisons are printed:
  3D    the dots the 3D layer wrote and no category 1 tile dot covers: this model's colour
        against MAME's picture. This one does not depend on the tile colours, only on which
        dots the category 1 maps write.
  full  the whole rebuilt picture, all 190,464 dots, against MAME's.
If dots differ, build/render/diff_<frame>.png shows them (red: 3D dots, yellow: others) and
the first few are listed.
"""
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from render_ref import FrameDump, Renderer, PolyRom, WIDTH, HEIGHT, ROOT   # noqa: E402
from tile_ref import Tiles                                                 # noqa: E402


def load_snapshot(path):
    from PIL import Image
    im = Image.open(path).convert("RGB")
    if im.size != (WIDTH, HEIGHT):
        raise ValueError(f"{path}: {im.size}, not {WIDTH} x {HEIGHT}")
    d = im.tobytes()
    return [[d[k] << 16 | d[k + 1] << 8 | d[k + 2] for k in range(y * WIDTH * 3, (y + 1) * WIDTH * 3, 3)]
            for y in range(HEIGHT)]


def compose(r):
    """The whole picture as screen_update builds it, and the map of category 1 tile dots."""
    frame = r.frame
    tiles = Tiles(frame)
    pix = [[frame.pen(0)] * WIDTH for _ in range(HEIGHT)]
    tiles.draw(pix, 6, opaque=True)
    tiles.draw(pix, 4, opaque=True)
    tiles.draw(pix, 2)
    tiles.draw(pix, 0)
    for y in range(HEIGHT):
        row, src = pix[y], r.below.pix[y]
        if src.count(-1) != WIDTH:
            for x in range(WIDTH):
                if src[x] >= 0:
                    row[x] = src[x]
    over = [[0] * WIDTH for _ in range(HEIGHT)]
    for layer in (7, 5, 3, 1):
        tiles.draw(pix, layer, wrote=over)
    # objects of command 0x41: kept only where no channel of the picture so far is above 8
    for y in range(HEIGHT):
        row, src = pix[y], r.above.pix[y]
        if src.count(-1) != WIDTH:
            for x in range(WIDTH):
                c = row[x]
                if src[x] >= 0 and (c >> 16) <= 8 and ((c >> 8) & 0xff) <= 8 and (c & 0xff) <= 8:
                    row[x] = src[x]
    return pix, over, tiles


def check(r, verbose=True):
    frame = r.frame
    snap = load_snapshot(frame.snap)
    pix, over, tiles = compose(r)
    n3d = bad3d = hidden = full_bad = 0
    bad = []
    for y in range(HEIGHT):
        prow, srow, lrow, orow = pix[y], snap[y], r.below.pix[y], over[y]
        if prow != srow:
            for x in range(WIDTH):
                if prow[x] != srow[x]:
                    full_bad += 1
                    bad.append((x, y, False))
        for x in range(WIDTH):
            if lrow[x] >= 0:
                if orow[x]:
                    hidden += 1
                else:
                    n3d += 1
                    if lrow[x] != srow[x]:
                        bad3d += 1
                        bad.append((x, y, True))
    above = r.above.covered()
    print(f"frame {frame.frame} (screen frame number {frame.frame_number}, list {r.list_number}):")
    print(f"  3D:   {n3d} dots of the 3D layer not under category 1 tile dots ({hidden} more are "
          f"under them), {bad3d} differ from MAME's picture")
    print(f"  full: {WIDTH * HEIGHT} dots of the rebuilt picture, {full_bad} differ"
          + (f"; dots of command 0x41 objects: {above}" if above else ""))
    if tiles.unsupported:
        print(f"  tile layers in a window mode tile_ref.py does not have: {tiles.unsupported}")
    if bad and verbose:
        from PIL import Image
        im = Image.new("RGB", (WIDTH, HEIGHT))
        px = im.load()
        for y in range(HEIGHT):
            for x in range(WIDTH):
                c = snap[y][x]
                px[x, y] = ((c >> 16) // 4, ((c >> 8) & 0xff) // 4, (c & 0xff) // 4)
        for x, y, is3d in bad:
            px[x, y] = (255, 0, 0) if is3d else (255, 255, 0)
        out = os.path.join(ROOT, "build", "render", f"diff_{frame.frame}.png")
        os.makedirs(os.path.dirname(out), exist_ok=True)
        im.save(out)
        print(f"  differing dots drawn into {out}; the first:")
        for x, y, is3d in bad[:12]:
            print(f"    x {x} y {y}: MAME {snap[y][x]:06x}, rebuilt {pix[y][x]:06x}, "
                  f"3D layer {r.below.pix[y][x]:06x}" if r.below.pix[y][x] >= 0 else
                  f"    x {x} y {y}: MAME {snap[y][x]:06x}, rebuilt {pix[y][x]:06x}, no 3D dot")
    return 1 if bad3d or full_bad else 0


def main():
    dirs = [a for a in sys.argv[1:] if not a.startswith("-")]
    if not dirs:
        print(__doc__)
        return 1
    rom = PolyRom(romset.DEFAULT)
    status = 0
    for d in dirs:
        r = Renderer(rom, FrameDump(d)).run()
        status |= check(r)
    return status


if __name__ == "__main__":
    sys.exit(main())
