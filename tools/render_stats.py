#!/usr/bin/env python3
"""The workload of the Model 1's 3D layer, frame by frame, as tools/render_ref.py counts it.

    python tools/render_stats.py build/mamerun/render/5312          one frame in detail
    python tools/render_stats.py build/mamerun/render               a table of all frames dumped
                                                                    there, and the maxima

The directories are those written by tools/mame/dump_render.lua. Columns of the table:
  obj      objects (display list command 1)
  rec      polygon records read from the polygon ROM (each 10 words; an object has a 6 word
           header and a 1 word end mark besides)
  cull     quads left after "not linked" and back face culling: what goes to the clipper
  clip     quads after frustum clipping (what is sorted and filled)
  cut      quads the clipper changed without splitting them
  split    quads the clipper turned into two or more
  drop     quads the clipper removed entirely
  line     quads the fill drew as a line (only two distinct screen points)
  dots     dots written, overdraw included (a moire quad counts its written dots only)
  cover    dots of the screen the 3D layer wrote at least once
  over     dots / cover
  spans    horizontal spans filled
  big      dots of the largest quad
  maxh     most rows in one quad         maxw   widest span of one quad
  keys     distinct sort keys (the float z of a quad; see render_ref.py's draw_objects)

    python tools/render_stats.py --rows build/mamerun/render build/mamerun/render_play

The workload per screen row, for a renderer that stores spans per row instead of a picture.
A span is one horizontal run of one quad on one row: a moire span counts as one, a quad drawn
as a line counts as one span on every row it touches. Columns:
  spans    spans of the frame, counted this way
  maxsp    most spans on one row            @row   that row
  maxdot   most dots written on one row, overdraw included      @row   that row
  cover    most dots of one row the 3D layer covers: what a front-to-back fill with a
           "dot already written" test writes on that row
  vis      most spans on one row that still show at least one dot in the finished picture
  vissp    spans of the frame that still show at least one dot
  moire    most moire spans on one row
  colours  distinct colours (R, G, B after the colour table) of the quads that wrote dots
Then the distribution over all rows of all frames, and the maxima.
"""
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from render_ref import (FrameDump, Renderer, PolyRom, ROOT, MOIRE, WIDTH, HEIGHT,   # noqa: E402
                        print_stats, summary, histogram, bucket_names)

COLUMNS = (("frame", "frame"), ("obj", "objects"), ("rec", "records"), ("cull", "to_clipper"),
           ("clip", "after_clip"), ("cut", "clip_cut"), ("split", "clip_split"),
           ("drop", "clip_dropped"), ("line", "lines"), ("dots", "dots"), ("cover", "covered"),
           ("over", "overdraw"), ("spans", "spans"), ("big", "largest"), ("maxh", "max_height"),
           ("maxw", "max_width"), ("keys", "sort_keys"))


class _Recorder:
    """Stands in for a picture's rows while a line is drawn and notes the dots set per row."""

    class _Row:
        def __init__(self, owner, y):
            self.owner, self.y = owner, y

        def __setitem__(self, x, colour):
            self.owner.pix[self.y][x] = colour
            self.owner.xs.setdefault(self.y, []).append(x)

    def __init__(self, pix):
        self.pix = pix
        self.xs = {}

    def __getitem__(self, y):
        return self._Row(self, y)


class RowRenderer(Renderer):
    """The renderer with a count of spans and dots for every screen row. The model itself is
    untouched: the two places that write dots are wrapped."""

    def __init__(self, rom, frame):
        super().__init__(rom, frame)
        self.row_spans = [0] * HEIGHT
        self.row_dots = [0] * HEIGHT
        self.row_moire = [0] * HEIGHT
        self.row_list = [[] for _ in range(HEIGHT)]    # (first x, last x, step) in drawing order
        self.colours = set()
        self.log = self.note_quad

    def note_quad(self, q, c):
        if c[2]:
            self.colours.add(q.col & 0xffffff)

    def hline(self, xa, xb, y, color):
        if xa <= xb and self.target is self.below:
            self.row_spans[y] += 1
            if color & MOIRE:
                xs = xa + ((xa ^ y) & 1)
                n = (xb - xs) // 2 + 1 if xs <= xb else 0
                self.row_moire[y] += 1
                if n:
                    self.row_list[y].append((xs, xs + 2 * (n - 1), 2))
            else:
                n = xb - xa + 1
                self.row_list[y].append((xa, xb, 1))
            self.row_dots[y] += n
        super().hline(xa, xb, y, color)

    def wire_line(self, x1, y1, x2, y2, color, moire):
        if self.target is not self.below:
            return super().wire_line(x1, y1, x2, y2, color, moire)
        pix = self.target.pix
        rec = _Recorder(pix)
        self.target.pix = rec
        try:
            super().wire_line(x1, y1, x2, y2, color, moire)
        finally:
            self.target.pix = pix
        c = self.cur
        if c[2]:                                       # the rows the line touched
            for y in range(c[3], c[4] + 1):
                self.row_spans[y] += 1
                if moire:
                    self.row_moire[y] += 1
        for y, xs in rec.xs.items():
            self.row_dots[y] += len(xs)
            if moire or len(xs) == 1:
                self.row_list[y].extend((x, x, 1) for x in xs)
            else:
                self.row_list[y].append((min(xs), max(xs), 1))

    def front_to_back(self):
        """Per row: the dots a fill in the reverse order writes when it skips dots already
        written, and the number of spans that write at least one."""
        written = [0] * HEIGHT
        visible = [0] * HEIGHT
        for y in range(HEIGHT):
            done = bytearray(WIDTH)
            for xa, xb, step in reversed(self.row_list[y]):
                free = done[xa:xb + 1:step].count(0)
                if free:
                    visible[y] += 1
                    written[y] += free
                    done[xa:xb + 1:step] = bytes([1]) * ((xb - xa) // step + 1)
        return written, visible


def percentile(ordered, p):
    return ordered[min(len(ordered) - 1, max(0, -(-len(ordered) * p // 100) - 1))]


def distribution(part, title):
    print(f"per row, {len(part['spans'])} rows ({title}):   median     90 %     99 %  maximum")
    for key, name in (("spans", "spans on a row"), ("vis", "spans still showing"),
                      ("dots", "dots written, with overdraw"), ("cover", "dots covered")):
        o = sorted(part[key])
        print(f"  {name:<34}" + " ".join(f"{percentile(o, p):8d}" for p in (50, 90, 99, 100)))


def rows_report(rom, bases):
    names = ("frame", "spans", "maxsp", "@row", "maxdot", "@row", "cover", "vis", "vissp", "moire", "colours")
    every = {"spans": [], "dots": [], "cover": [], "vis": []}
    for base in bases:
        if os.path.exists(os.path.join(base, "state.txt")):
            dirs = [base]
        else:
            dirs = [os.path.join(base, n) for n in sorted((n for n in os.listdir(base) if n.isdigit()), key=int)]
        print(base)
        print(" ".join(f"{n:>7}" for n in names))
        rows = []
        part = {k: [] for k in every}
        for d in dirs:
            r = RowRenderer(rom, FrameDump(d)).run()
            cover = [WIDTH - row.count(-1) for row in r.below.pix]
            written, visible = r.front_to_back()
            if written != cover:
                print(f"  frame {r.frame.frame}: front to back writes differ from the covered dots")
            ys = max(range(HEIGHT), key=lambda y: r.row_spans[y])
            yd = max(range(HEIGHT), key=lambda y: r.row_dots[y])
            row = (r.frame.frame, sum(r.row_spans), r.row_spans[ys], ys, r.row_dots[yd], yd, max(cover),
                   max(visible), sum(visible), max(r.row_moire), len(r.colours))
            rows.append(row)
            print(" ".join(f"{v:7d}" for v in row))
            part["spans"].extend(r.row_spans)
            part["dots"].extend(r.row_dots)
            part["cover"].extend(cover)
            part["vis"].extend(visible)
        if len(rows) > 1:
            print(" ".join(f"{n:>7}" for n in names))
            print("    max " + " ".join("       " if k in (3, 5) else f"{max(x[k] for x in rows):7d}"
                                         for k in range(1, len(names))))
        for k in every:
            every[k].extend(part[k])
        distribution(part, f"{len(rows)} frames of {base}")
    if len(bases) > 1:
        distribution(every, "all of them")
    return 0


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("-")]
    if not args:
        print(__doc__)
        return 1
    rom = PolyRom(romset.DEFAULT)
    if "--rows" in sys.argv:
        return rows_report(rom, args)
    if os.path.exists(os.path.join(args[0], "state.txt")):
        for d in args:
            print_stats(Renderer(rom, FrameDump(d)).run())
        return 0
    dirs = sorted((int(n), os.path.join(args[0], n)) for n in os.listdir(args[0]) if n.isdigit())
    rows = []
    heights, widths, dots = [], [], []
    extra = {"objects41": 0, "direct_quads": 0, "polyram": 0, "blink": 0, "unlit": 0,
             "viewports": 0, "sorts": 0, "moire_quads": 0, "single": 0, "flat": 0, "empty": 0}
    print(" ".join(f"{name:>6}" for name, _ in COLUMNS))
    for _, d in dirs:
        r = Renderer(rom, FrameDump(d)).run()
        s = summary(r)
        rows.append(s)
        heights.extend(r.st["heights"])
        widths.extend(r.st["widths"])
        dots.extend(r.st["quad_dots"])
        for k in extra:
            extra[k] = max(extra[k], s[k])
        print(" ".join(f"{s[key]:6.2f}" if key == "overdraw" else f"{s[key]:6d}" for _, key in COLUMNS))
    print(" ".join(f"{name:>6}" for name, _ in COLUMNS))
    print(" ".join("   max" if key == "frame" else
                   f"{max(s[key] for s in rows):6.2f}" if key == "overdraw" else
                   f"{max(s[key] for s in rows):6d}" for _, key in COLUMNS))
    for _, key in COLUMNS[1:]:
        best = max(rows, key=lambda s: s[key])
        print(f"  largest {key}: {best[key]:.2f} in frame {best['frame']}" if key == "overdraw"
              else f"  largest {key}: {best[key]} in frame {best['frame']}")
    print(f"maxima of the rest: " + ", ".join(f"{k} {v}" for k, v in extra.items()))
    print(f"largest object: {max(s['max_object_records'] for s in rows)} records; most clip points "
          f"in a frame: {max(s['clip_points'] for s in rows)}; most list words walked: "
          f"{max(s['list_words'] for s in rows)}; most ROM words read: {max(s['rom_words'] for s in rows)}")
    n = len(heights)
    names = bucket_names()
    print(f"all {n} quads drawn in these {len(rows)} frames:")
    print("  rows per quad:        " + "  ".join(f"{a}:{c}" for a, c in zip(names, histogram(heights))))
    print("  widest span per quad: " + "  ".join(f"{a}:{c}" for a, c in zip(names, histogram(widths))))
    print("  dots per quad:        " + "  ".join(
        f"<={b}:{sum(1 for d in dots if d <= b)}" for b in (4, 16, 64, 256, 1024, 4096, 16384, 190464)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
