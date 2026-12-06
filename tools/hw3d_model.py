#!/usr/bin/env python3
"""A hardware-shaped model of the Model 1's 3D chain, checked against tools/render_ref.py (the
specification, which matches MAME), with a clock and memory budget.

    python tools/hw3d_model.py build/mamerun/render@build/mamerun/list_timing.txt \\
                               build/mamerun/render_play@build/mamerun/list_timing_play.txt
    python tools/hw3d_model.py build/mamerun/render/5312          one frame
    python tools/hw3d_model.py --selftest build/mamerun/render/5312
                               the paths Virtua Racing never takes (direct polygons, command
                               0x41), on lists made up for the purpose

An argument is a frame directory of tools/mame/dump_render.lua or a directory of such, with
"@file" naming the output of tools/mame/list_timing.lua for that run (needed for the latency).

The chain, one class or function per hardware block:
  A  Geometry     list walk, transform, cull, light, colour, clip, project -> quad records
  B  sort_group   stable sort, larger key first: LSD radix on a transformed key
  C  EdgeWalker   quads in painter order -> one span per row, appended to per-row lists
  D  resolve_row  a row's spans replayed into a 496-dot line buffer -> runs "colour until x"
  E  decode_runs  what the display does with a row's runs
Stage A takes its float32 arithmetic from render_ref.py (it is that model's geometry, cut
off where the quads would be sorted); B to E are integer only and written here.

Data formats (all SDRAM words are 32 bits):
  quad record, 6 words: sort key (the float's bits); {pass, group, moire, half, 15-bit colour};
      four points as {y[15:0], x[15:0]}. A quad with a coordinate outside 16 bits needs four
      more words (never in Virtua Racing; counted as "wide").
  sort entry, 2 words: transformed key, record index.
  span word: x left [31:23], length-1 [22:16] (1..128 dots; a longer span is split), moire [15],
      colour [14:0] = R[14:10] G[9:5] B[4:0] as they come out of the colour table.
      x left = 0x1FF marks a modifier word: the next span's colour is shown at half brightness
      (only the backdrop colour of a moire direct polygon needs that).
  span lists: per row and pass a chain of 8-word blocks, seven span words and a link word; the
      heads, tails and word counts are block RAM tables.
  run word: x of the run's last dot [25:17], transparent [16], half [15], colour [14:0].
"""
import functools
import math
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from render_ref import (FrameDump, Renderer, PolyRom, ROOT, MOIRE, WIDTH, HEIGHT, INT_MIN,   # noqa: E402
                        FRAC_SHIFT, bits, wrap32, cdiv, lround, pal5bit)

# ---- the clock, and what things cost in clocks
ROW_CLOCKS = 3160                 # given: one screen row
FRAME_ROWS = 408                  # given
FRAME_CLOCKS = ROW_CLOCKS * FRAME_ROWS
SD_SINGLE = 6                     # given: one SDRAM word read or written
SD_BURST8 = 22                    # given: an 8-word read burst; ASSUMED the same for a write burst
CLK_RECORD = 356                  # given: the float engine, per polygon record read
CLK_CLIP_TEST = 64                # estimate: 8 products and 8 compares for a record's two new
                                  # points against the four planes, at 4 clocks a float operation
CLK_CLIP_POINT = 160              # estimate: one cut (t, three interpolations, projection: 25
                                  # operations, three of them divisions)
CLK_COLOUR = 30                   # estimate: colour RAM, palette and three colour table words,
                                  # five single SDRAM reads for a quad handed to the clipper
CLK_DIRECT = 60                  # estimate: a direct polygon record (two float-to-int pairs, colour)
CLK_LIST_WORD = 3                 # estimate: the list walker, per list word
QUAD_WORDS = 6                    # a quad record in SDRAM
ENTRY_WORDS = 2                   # a sort entry
CLK_QUAD_SETUP = 8                # estimate: classify the points, find top and bottom
CLK_DIV = 16                      # estimate: one edge slope, a radix-4 divider
CLK_EDGE_ROW = 1                  # estimate: one row of the edge walk
CLK_LINE_DOT = 1                  # estimate: one Bresenham step
BLOCK = 8                         # words of a span block (one read burst)
FILL_WIDTHS = (1, 4, 16)          # dots the row fill writes per clock


class Rec:
    """A quad record: what stage A hands on."""
    __slots__ = ("seq", "key", "pts", "colour", "moire", "above", "group", "cinf")


def encode_colour(c24):
    """24-bit colour -> 16 bits: bit 15 'half brightness', 14:0 the 5-bit channels. Exact for
    every colour the renderer makes: colour table outputs, and the backdrop pen."""
    r, g, b = c24 >> 16, (c24 >> 8) & 0xff, c24 & 0xff
    full = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
    if decode_colour(full) == c24:
        return full
    half = 0x8000 | (r >> 2) << 10 | (g >> 2) << 5 | (b >> 2)
    if decode_colour(half) == c24:
        return half
    raise ValueError(f"colour {c24:06x} has no 16-bit form")


def decode_colour(c16):
    r, g, b = pal5bit((c16 >> 10) & 31), pal5bit((c16 >> 5) & 31), pal5bit(c16 & 31)
    if c16 & 0x8000:
        r, g, b = r >> 1, g >> 1, b >> 1
    return r << 16 | g << 8 | b


def recolour(cinf, moire, palette, xlat, odd):
    """The colour of a record from its colour inputs (record word 6), with the palette, the colour
    table and the frame parity of the picture it is drawn for: what geo_ucode's colour() makes,
    and the colour unit of g3d_sortedge when it recolours a picture for MAME's repeat. 16 bits:
    bit 15 half brightness (the backdrop pen of a moire direct polygon), 14:0 R G B."""
    obj = cinf >> 31 & 1
    lum = cinf >> 24 & 0x7f
    tx = cinf & 0xffff
    if not obj and moire and (tx & 0x3ff) == 0:            # the backdrop pen, no colour table
        p = palette[0]
        return (0 if p & 0x8000 else 0x8000) | (p & 0x1f) << 10 | (p >> 5 & 0x1f) << 5 | (p >> 10 & 0x1f)
    c = palette[0x1000 | (tx & 0x3ff)]
    if obj and (tx >> 10 & 3) == 1 and odd:                 # blinking: R G B <- G B R
        c = (c >> 5 & 0x1f) | (c >> 10 & 0x1f) << 5 | (c & 0x1f) << 10
    if obj and tx & 0x400:
        lum = 0x3f
    r = xlat[(c & 0x1f) << 8 | lum] >> 3 & 0x1f
    g = xlat[(c >> 5 & 0x1f) << 8 | lum | 0x2000] >> 3 & 0x1f
    b = xlat[(c >> 10 & 0x1f) << 8 | lum | 0x4000] >> 3 & 0x1f
    return r << 10 | g << 5 | b


# ---------------------------------------------------------------------------- stage A
class Geometry(Renderer):
    """Stage A. The list walk and push_object of render_ref.py; instead of being sorted and
    filled, the quads leave as records, in MAME's emission order, with the number of the sort
    group (a group ends at every viewport command and at the end of each pass) and the
    group's scissor rectangle. The work is noted per object so that it can be dealt to N
    engines."""

    def __init__(self, rom, frame):
        super().__init__(rom, frame)
        self.records = []
        self.groups = []            # (above, (x1, x2, y1, y2), first record, count)
        self.objects = []           # (records read, quads to the clipper, clip points, quads out)
        self.direct_records = 0

    def push_object(self, tex_adr, poly_adr, size):
        st = self.st
        before = (st["records"], st["to_clipper"], st["clip_points"], len(self.quaddb))
        super().push_object(tex_adr, poly_adr, size)
        self.objects.append((st["records"] - before[0], st["to_clipper"] - before[1],
                             st["clip_points"] - before[2], len(self.quaddb) - before[3]))

    def push_direct(self, off):
        before = len(self.quaddb)
        off = super().push_direct(off)
        self.direct_records += len(self.quaddb) - before
        return off

    def draw_objects(self):
        db = self.quaddb
        if db:
            v = self.v
            scissor = (max(v.x1, 0), min(v.x2, WIDTH - 1), max(v.y1, 0), min(v.y2, HEIGHT - 1))
            above = self.target is self.above
            for q in db:
                r = Rec()
                r.seq = len(self.records)
                r.key = bits(q.z)
                r.pts = [(p[3], p[4]) for p in q.p]
                r.colour = encode_colour(q.col & 0xffffff)
                r.cinf = self.cinfs[q.src] if q.src >= 0 else q.cinf
                r.moire = bool(q.col & MOIRE)
                r.above = above
                r.group = len(self.groups)
                self.records.append(r)
            self.groups.append((above, scissor, len(self.records) - len(db), len(db)))
        self.quaddb = []

    def clocks(self, engines, alternate=True):
        """Clocks of stage A with `engines` float engines: the busiest engine, plus the list
        walker. The objects are dealt alternately, or (alternate=False) each to the engine
        that is free first. Every quad handed to the clipper costs its colour lookups, every
        quad that leaves the SDRAM writes of its record and its sort entry; both are counted
        as engine time, which a small queue between engine and SDRAM would avoid."""
        load = [0] * engines
        for k, (rec, clip, points, quads) in enumerate(self.objects):
            e = k % engines if alternate else load.index(min(load))
            load[e] += (rec * CLK_RECORD + clip * (CLK_CLIP_TEST + CLK_COLOUR) + points * CLK_CLIP_POINT
                        + quads * (QUAD_WORDS + ENTRY_WORDS) * SD_SINGLE)
        walker = self.st.get("list_words", 0) * CLK_LIST_WORD + self.direct_records * (
            CLK_DIRECT + (QUAD_WORDS + ENTRY_WORDS) * SD_SINGLE)
        return max(load) + walker


# ---------------------------------------------------------------------------- stage B
def transformed_key(key_bits):
    """The float's bits as an unsigned number that grows when the sort must put the quad
    later: MAME draws larger z first, and +0 and -0 compare equal."""
    if key_bits == 0x80000000:
        key_bits = 0
    u = (key_bits ^ 0x80000000) if not key_bits & 0x80000000 else (~key_bits & 0xffffffff)
    return ~u & 0xffffffff


def sort_group(records):
    """Stage B for one group: four counting passes of 8 bits, least significant first, over
    {transformed key, record index} entries that start in emission order. A pass whose digit
    is the same in every key is skipped (the histograms are made while stage A emits).
    Returns the records in drawing order, the passes done and the clocks."""
    entries = [(transformed_key(r.key), r) for r in records]
    n = len(entries)
    hist = [[0] * 256 for _ in range(4)]
    for d, _ in entries:
        for k in range(4):
            hist[k][(d >> (8 * k)) & 255] += 1
    todo = [k for k in range(4) if max(hist[k], default=0) != n]
    clocks = 0
    for i, k in enumerate(todo):
        start = [0] * 256
        for b in range(1, 256):
            start[b] = start[b - 1] + hist[k][b - 1]
        out = [None] * n
        for e in entries:
            b = (e[0] >> (8 * k)) & 255
            out[start[b]] = e
            start[b] += 1
        entries = out
        last = i == len(todo) - 1
        # read the entries in bursts, write them one word at a time (the last pass writes
        # only the index)
        clocks += -(-n * ENTRY_WORDS // 8) * SD_BURST8 + n * (1 if last else ENTRY_WORDS) * SD_SINGLE
    if not todo:
        clocks += n * SD_SINGLE                      # copy the indices once
    return [r for _, r in entries], len(todo), clocks


def mame_order(records):
    """The order model1_v.cpp's comparison gives (as render_ref.py applies it)."""
    def compare(a, b):
        za, zb = struct.unpack("<f", struct.pack("<I", a.key))[0], struct.unpack("<f", struct.pack("<I", b.key))[0]
        if za < zb:
            return 1
        if za > zb:
            return -1
        return -1 if a.seq < b.seq else 1
    return sorted(records, key=functools.cmp_to_key(compare))


# ---------------------------------------------------------------------------- stage C
class EdgeWalker:
    """Stage C. One quad at a time, in drawing order: the edges are set up (one division an
    edge) and walked a row at a time; every row gives one span, cut to the group's scissor
    rectangle, appended to that row's list. This is fill_quad of model1_v.cpp in 32-bit
    integer arithmetic."""

    def __init__(self):
        self.rows = [[[] for _ in range(HEIGHT)], [[] for _ in range(HEIGHT)]]   # [pass][row] span words
        self.quads = self.divisions = self.row_steps = self.line_dots = 0
        self.wide = 0
        self.span_count = 0

    # -- output
    def emit(self, y, xa, xb):
        """A span of the current quad: the dots xa..xb of row y."""
        self.span_count += 1
        out = self.rows[self.above][y]
        half = self.colour & 0x8000
        word = (0x8000 if self.moire else 0) | (self.colour & 0x7fff)
        while xa <= xb:
            n = min(128, xb - xa + 1)
            if half:
                out.append(0x1ff << 23)
            out.append(xa << 23 | (n - 1) << 16 | word)
            xa += n

    def quad(self, rec, scissor):
        self.quads += 1
        self.colour, self.moire, self.above = rec.colour, rec.moire, 1 if rec.above else 0
        self.cx1, self.cx2, self.cy1, self.cy2 = scissor
        if any(not -32768 <= c <= 32767 for p in rec.pts for c in p):
            self.wide += 1
        s = rec.pts
        a = s[0]
        b = a
        ndist = 1
        for i in range(1, 4):
            if s[i] == a:
                continue
            if ndist == 1:
                b = s[i]
                ndist = 2
            elif s[i] != b:
                ndist = 3
                break
        if ndist == 2:
            self.line(a[0], a[1], b[0], b[1])
            return
        px = [wrap32(x << FRAC_SHIFT) for x, _ in s] * 2
        py = [y for _, y in s] * 2
        pmin = pmax = 0
        for i in range(1, 4):
            if py[i] < py[pmin]:
                pmin = i
            if py[i] > py[pmax]:
                pmax = i
        cury, limy = py[pmin], py[pmax]
        if cury == limy:
            self.last_row(cury, min(px[:4]), max(px[:4]))
            return
        if cury > self.cy2 or limy <= self.cy1:
            return
        if limy > self.cy2:
            limy = self.cy2
        ps1, ps2 = pmin + 4, pmin
        x1 = x2 = sl1 = sl2 = 0
        start = True
        while True:
            if start or py[ps1 - 1] == py[ps2 + 1]:
                if not start:
                    x1, x2 = self.edge_pair(x1, x2, sl1, sl2, cury, py[ps1 - 1])
                    cury = py[ps1 - 1]
                    if cury >= limy:
                        break
                    ps1 -= 1
                    ps2 += 1
                start = False
                while py[ps1 - 1] == cury:
                    ps1 -= 1
                while py[ps2 + 1] == cury:
                    ps2 += 1
                x1, x2 = px[ps1], px[ps2]
                sl1 = self.slope(x1 - px[ps1 - 1], cury - py[ps1 - 1])
                sl2 = self.slope(x2 - px[ps2 + 1], cury - py[ps2 + 1])
            elif py[ps1 - 1] < py[ps2 + 1]:
                x1, x2 = self.edge_pair(x1, x2, sl1, sl2, cury, py[ps1 - 1])
                cury = py[ps1 - 1]
                if cury >= limy:
                    break
                ps1 -= 1
                while py[ps1 - 1] == cury:
                    ps1 -= 1
                x1 = px[ps1]
                sl1 = self.slope(x1 - px[ps1 - 1], cury - py[ps1 - 1])
            else:
                x1, x2 = self.edge_pair(x1, x2, sl1, sl2, cury, py[ps2 + 1])
                cury = py[ps2 + 1]
                if cury >= limy:
                    break
                ps2 += 1
                while py[ps2 + 1] == cury:
                    ps2 += 1
                x2 = px[ps2]
                sl2 = self.slope(x2 - px[ps2 + 1], cury - py[ps2 + 1])
        if cury == limy:
            self.last_row(cury, x1, x2)

    def slope(self, dx, dy):
        self.divisions += 1
        return cdiv(wrap32(dx), dy)

    def span(self, y, x1, x2):
        """The span between two 16.16 edge positions, cut to the scissor; nothing when the
        ends are out of order."""
        xx1, xx2 = x1 >> FRAC_SHIFT, x2 >> FRAC_SHIFT
        if xx1 <= self.cx2 or xx2 >= self.cx1:
            if xx1 < self.cx1:
                xx1 = self.cx1
            if xx2 > self.cx2:
                xx2 = self.cx2
            if xx1 <= xx2:
                self.emit(y, xx1, xx2)

    def last_row(self, y, x1, x2):
        if self.cy1 <= y <= self.cy2:
            self.span(y, x1, x2)

    def edge_pair(self, x1, x2, sl1, sl2, y1, y2):
        """The rows y1 .. y2-1 between two edges; returns the edge positions reached, in the
        caller's order."""
        if y1 > self.cy2:
            return x1, x2
        if y2 <= self.cy1:
            delta = y2 - y1
            return wrap32(x1 + delta * sl1), wrap32(x2 + delta * sl2)
        if y2 > self.cy2:
            y2 = self.cy2 + 1
        if y1 < self.cy1:
            delta = self.cy1 - y1
            x1 = wrap32(x1 + delta * sl1)
            x2 = wrap32(x2 + delta * sl2)
            y1 = self.cy1
        swapped = x1 > x2 or (x1 == x2 and sl1 > sl2)
        if swapped:
            x1, x2, sl1, sl2 = x2, x1, sl2, sl1
        while y1 < y2:
            self.row_steps += 1
            self.span(y1, x1, x2)
            x1 = wrap32(x1 + sl1)
            x2 = wrap32(x2 + sl2)
            y1 += 1
        return (x2, x1) if swapped else (x1, x2)

    def line(self, x1, y1, x2, y2):
        """A quad with two distinct screen points: a Bresenham line, cut to the scissor first.
        The cut is model1_v.cpp's, in double precision; integer hardware must reproduce its
        rounding (it only acts on lines that leave the view, which frustum-clipped quads
        never do). Each row's dots form one run and leave as one span."""
        lx1, ly1 = float(x1), float(y1)
        cdx, cdy = float(x2) - lx1, float(y2) - ly1
        p = (-cdx, cdx, -cdy, cdy)
        q = (lx1 - self.cx1, self.cx2 - lx1, ly1 - self.cy1, self.cy2 - ly1)
        t0, t1 = 0.0, 1.0
        for i in range(4):
            if p[i] == 0.0:
                if q[i] < 0.0:
                    return
            else:
                t = q[i] / p[i]
                if p[i] < 0.0:
                    t0 = max(t0, t)
                else:
                    t1 = min(t1, t)
        if t0 > t1:
            return
        if t1 < 1.0:
            x2, y2 = lround(lx1 + t1 * cdx), lround(ly1 + t1 * cdy)
        if t0 > 0.0:
            x1, y1 = lround(lx1 + t0 * cdx), lround(ly1 + t0 * cdy)
        dx, dy = abs(x2 - x1), abs(y2 - y1)
        sx = 1 if x1 < x2 else -1
        sy = 1 if y1 < y2 else -1
        err = dx - dy
        row, lo, hi = None, 0, 0
        while True:
            self.line_dots += 1
            if 0 <= x1 < WIDTH and 0 <= y1 < HEIGHT:
                if row == y1 and lo - 1 <= x1 <= hi + 1:
                    lo, hi = min(lo, x1), max(hi, x1)
                else:
                    if row is not None:
                        self.emit(row, lo, hi)
                    row, lo, hi = y1, x1, x1
            if x1 == x2 and y1 == y2:
                break
            e2 = 2 * err
            if e2 > -dy:
                err -= dy
                x1 += sx
            if e2 < dx:
                err += dx
                y1 += sy
        if row is not None:
            self.emit(row, lo, hi)

    # -- cost
    def words(self):
        return sum(len(r) for p in self.rows for r in p)

    def blocks(self):
        return sum(-(-len(r) // (BLOCK - 1)) for p in self.rows for r in p)

    def clocks(self):
        """Per quad: the index and the record from SDRAM (one burst), the setup and the
        divisions, a clock a row; per span word one SDRAM write, and one more for the link
        whenever a block is full and another is started."""
        links = sum(max(0, -(-len(r) // (BLOCK - 1)) - 1) for p in self.rows for r in p)
        return (self.quads * (SD_BURST8 + 3 + CLK_QUAD_SETUP) + self.divisions * CLK_DIV
                + self.row_steps * CLK_EDGE_ROW + self.line_dots * CLK_LINE_DOT
                + (self.words() + links) * SD_SINGLE)


# ---------------------------------------------------------------------------- stage D
def resolve_row(y, words):
    """Stage D for one row: the span words in list order (back to front) into a line buffer
    of 496 dots, then the runs. Returns the run words and, for each fill width W, the clocks
    of the fill alone."""
    line = [-1] * WIDTH
    fill = [0] * len(FILL_WIDTHS)
    half = 0
    for w in words:
        xa = w >> 23
        if xa == 0x1ff:
            half = 0x8000
            continue
        xb = xa + ((w >> 16) & 127)
        c = (w & 0x7fff) | half
        half = 0
        if w & 0x8000:
            xs = xa + ((xa ^ y) & 1)
            if xs <= xb:
                line[xs:xb + 1:2] = [c] * ((xb - xs) // 2 + 1)
        else:
            line[xa:xb + 1] = [c] * (xb - xa + 1)
        for k, width in enumerate(FILL_WIDTHS):
            fill[k] += xb // width - xa // width + 1
    runs = []
    x = 0
    while x < WIDTH:
        c = line[x]
        e = x
        while e + 1 < WIDTH and line[e + 1] == c:
            e += 1
        runs.append(e << 17 | (0x10000 if c < 0 else c))
        x = e + 1
    return runs, fill


def resolve_clocks(n_words, fill, n_runs, width):
    """Clocks of stage D for a row: the span blocks are read in bursts while the fill runs
    (the slower of the two counts), then the line buffer is scanned `width` dots a clock and
    the runs are written in bursts. A row without spans is one run."""
    if not n_words:
        return SD_SINGLE
    read = -(-n_words // (BLOCK - 1)) * SD_BURST8
    return max(read, fill) + -(-WIDTH // width) + -(-n_runs // 8) * SD_BURST8


# ---------------------------------------------------------------------------- stage E
def decode_runs(runs):
    """Stage E: a row's runs as 496 colours, -1 for transparent."""
    row = []
    for w in runs:
        e = (w >> 17) & 0x1ff
        c = -1 if w & 0x10000 else decode_colour(w & 0xffff)
        row.extend([c] * (e + 1 - len(row)))
    return row


# ---------------------------------------------------------------------------- one frame
class Result:
    pass


def run_frame(rom, frame, reference=None):
    """All stages for one frame; compares the decoded runs with render_ref.py's picture."""
    res = Result()
    geo = Geometry(rom, frame).run()
    res.frame = frame.frame
    res.quads = len(geo.records)
    res.objects = len(geo.objects)
    res.records = geo.st["records"]
    # engines: 1, 2 dealt alternately, and "2f": 2 with each object to the engine free first
    res.a = {1: geo.clocks(1), 2: geo.clocks(2), "2f": geo.clocks(2, alternate=False)}
    res.a_parts = (geo.st["records"] * CLK_RECORD, geo.st["to_clipper"] * CLK_CLIP_TEST,
                   geo.st["clip_points"] * CLK_CLIP_POINT, geo.st["to_clipper"] * CLK_COLOUR,
                   res.quads * (QUAD_WORDS + ENTRY_WORDS) * SD_SINGLE)
    walker = EdgeWalker()
    res.b = res.passes = 0
    res.order_ok = True
    res.nan = sum(1 for r in geo.records if (r.key & 0x7fffffff) > 0x7f800000)
    for above, scissor, first, count in geo.groups:
        group = geo.records[first:first + count]
        ordered, passes, clocks = sort_group(group)
        res.b += clocks
        res.passes = max(res.passes, passes)
        if [r.seq for r in ordered] != [r.seq for r in mame_order(group)]:
            res.order_ok = False
        for r in ordered:
            walker.quad(r, scissor)
    res.groups = len(geo.groups)
    res.c = walker.clocks()
    res.spans = walker.span_count
    res.span_words = walker.words()
    res.span_blocks = walker.blocks()
    res.wide = walker.wide
    res.divisions, res.row_steps, res.line_dots = walker.divisions, walker.row_steps, walker.line_dots
    # D and E, and the check
    if reference is None:
        reference = Renderer(rom, frame).run()
    res.bad_dots = 0
    res.row_runs = []
    res.row_words = [len(r) for r in walker.rows[0]]
    res.d_rows = {w: [] for w in FILL_WIDTHS}
    res.e_rows = []
    has_above = any(walker.rows[1])
    for layer, target in ((0, reference.below), (1, reference.above)):
        if layer == 1 and not has_above:
            if target.covered():
                res.bad_dots += target.covered()
            continue
        for y in range(HEIGHT):
            words = walker.rows[layer][y]
            runs, fill = resolve_row(y, words)
            got = decode_runs(runs)
            if got != target.pix[y]:
                res.bad_dots += sum(1 for a, b in zip(got, target.pix[y]) if a != b)
            if layer == 0:
                res.row_runs.append(len(runs))
                res.e_rows.append(-(-len(runs) // 8) * SD_BURST8)
                for k, w in enumerate(FILL_WIDTHS):
                    res.d_rows[w].append(resolve_clocks(len(words), fill[k], len(runs), w))
            else:
                for k, w in enumerate(FILL_WIDTHS):
                    res.d_rows[w][y] += resolve_clocks(len(words), fill[k], len(runs), w)
    res.d = {w: sum(res.d_rows[w]) for w in FILL_WIDTHS}
    # the head start stage D needs so that every row is done one row time before it is shown
    res.lead = {}
    for w in FILL_WIDTHS:
        t = lead = 0
        for y in range(HEIGHT):
            t += res.d_rows[w][y]
            lead = max(lead, t - (y - 1) * ROW_CLOCKS)
        res.lead[w] = lead
    res.runs = sum(res.row_runs)
    return res


# ---------------------------------------------------------------------------- latency
def load_timing(path):
    """tools/mame/list_timing.lua's file: frame -> (time of the last list write, time and
    value of the last write to 680000), times in hundredths of a MAME scanline."""
    t = {}
    for line in open(path):
        f = line.split()
        if len(f) < 8:
            continue
        ctl = f[8:f.index("ctl2:")]
        last = max(int(f[3]), int(f[6]))
        t[int(f[0])] = (last, [(int(c.split("=")[0]), int(c.split("=")[1], 16)) for c in ctl])
    return t


def select_time(timing, frame):
    """The time the list of picture `frame` was selected, as a fraction of a frame before the
    frame in which MAME first shows it (MAME draws at the notifier following the write). A
    picture is shown for two frames: the write is in this frame's interval or the one before."""
    for f in (frame, frame - 1):
        if f in timing and timing[f][1]:
            return (42400 - timing[f][1][-1][0]) / 42400.0
    return None


def latency(res, head, engines, width, racing):
    """Frames after MAME's picture at which the hardware's can start: stage A starts when the
    list is selected, `head` frames before MAME shows it; B and C follow; then either all of
    D, or only the head start D needs to stay ahead of the beam."""
    done = -head * FRAME_CLOCKS + res.a[engines] + res.b + res.c
    done += res.lead[width] if racing else res.d[width]
    return max(0, math.ceil(done / FRAME_CLOCKS))


# ---------------------------------------------------------------------------- reports
def percentile(ordered, p):
    return ordered[min(len(ordered) - 1, max(0, -(-len(ordered) * p // 100) - 1))]


def frame_dirs(base):
    if os.path.exists(os.path.join(base, "state.txt")):
        return [base]
    return [os.path.join(base, n) for n in sorted((n for n in os.listdir(base) if n.isdigit()), key=int)]


def report(rom, sets):
    k = 1000.0
    every = []
    for base, timing_path in sets:
        timing = load_timing(timing_path) if timing_path else None
        print(f"\n{base}" + (f"   (list timing: {timing_path})" if timing_path else ""))
        print("clocks in thousands; a frame is %d, a picture period %d" % (FRAME_CLOCKS / k, 2 * FRAME_CLOCKS / k))
        print(" frame  quads   A,N=1   A,N=2      B  pass      C   D,W=1   D,W=4  D,W=16  spans  words"
              "   runs maxrun  wrong | frames after MAME: N=1 N=2 racing, N=1 N=2 resolved first (W=4)")
        results = []
        for d in frame_dirs(base):
            frame = FrameDump(d)
            res = run_frame(rom, frame)
            res.head = select_time(timing, frame.frame) if timing else None
            results.append(res)
            lat = ""
            if res.head is not None and res.quads:
                lat = " |   %d %d   %d %d   (selected %.2f frame ahead)" % (
                    latency(res, res.head, 1, 4, True), latency(res, res.head, 2, 4, True),
                    latency(res, res.head, 1, 4, False), latency(res, res.head, 2, 4, False), res.head)
            print("%6d %6d %7.0f %7.0f %6.0f %5d %6.0f %7.0f %7.0f %7.0f %6d %6d %6d %6d %6d%s%s" % (
                res.frame, res.quads, res.a[1] / k, res.a[2] / k, res.b / k, res.passes, res.c / k,
                res.d[1] / k, res.d[4] / k, res.d[16] / k, res.spans, res.span_words, res.runs,
                max(res.row_runs), res.bad_dots, "" if res.order_ok else " ORDER", lat))
        every.extend(results)
        summary(results, base)
    if len(sets) > 1:
        summary(every, "all sets")
    return 1 if any(r.bad_dots or not r.order_ok for r in every) else 0


def summary(results, title):
    k = 1000.0
    n = len(results)
    print(f"\n{title}: {n} frames, {sum(1 for r in results if r.bad_dots)} with wrong dots, "
          f"{sum(1 for r in results if not r.order_ok)} with a sort order other than MAME's, "
          f"NaN keys {sum(r.nan for r in results)}, quads with coordinates beyond 16 bits "
          f"{sum(r.wide for r in results)}")

    def best(name, f):
        r = max(results, key=f)
        print(f"  largest {name}: {f(r) / k:.0f} thousand clocks = {f(r) / FRAME_CLOCKS:.2f} frames (frame {r.frame})")
    best("A with one engine", lambda r: r.a[1])
    best("A with two engines, objects alternately", lambda r: r.a[2])
    best("A with two engines, each object to the free one", lambda r: r.a["2f"])
    best("B", lambda r: r.b)
    best("C", lambda r: r.c)
    for w in FILL_WIDTHS:
        best(f"D, {w} dots a clock", lambda r, w=w: r.d[w])
    for w in FILL_WIDTHS:
        best(f"head start of D to stay ahead of the beam, {w} dots a clock", lambda r, w=w: r.lead[w])
    r = max(results, key=lambda r: r.a[1])
    parts = r.a_parts
    print(f"  where A's clocks go in frame {r.frame}: records {parts[0] / k:.0f}, plane tests {parts[1] / k:.0f}, "
          f"cuts {parts[2] / k:.0f}, colour lookups {parts[3] / k:.0f}, SDRAM writes of the quads {parts[4] / k:.0f} thousand")
    r = max(results, key=lambda r: r.c)
    print(f"  where C's clocks go in frame {r.frame}: {r.quads} quads fetched and set up "
          f"{r.quads * (SD_BURST8 + 3 + CLK_QUAD_SETUP) / k:.0f}, {r.divisions} divisions {r.divisions * CLK_DIV / k:.0f}, "
          f"{r.row_steps} rows and {r.line_dots} line dots {(r.row_steps + r.line_dots) / k:.0f}, "
          f"{r.span_words} span words written {r.span_words * SD_SINGLE / k:.0f} thousand")
    print(f"  maxima: quads {max(r.quads for r in results)}, sort passes {max(r.passes for r in results)}, "
          f"sort groups {max(r.groups for r in results)}, spans {max(r.spans for r in results)}, "
          f"span words {max(r.span_words for r in results)}, span blocks {max(r.span_blocks for r in results)} "
          f"({max(r.span_blocks for r in results) * BLOCK} SDRAM words), runs in a picture {max(r.runs for r in results)}")
    rows_words = sorted(w for r in results for w in r.row_words)
    rows_runs = sorted(w for r in results for w in r.row_runs)
    print(f"  per row, {len(rows_runs)} rows:            median     90 %     99 %  maximum")
    print("    span words                  " + " ".join(f"{percentile(rows_words, p):8d}" for p in (50, 90, 99, 100)))
    print("    runs                        " + " ".join(f"{percentile(rows_runs, p):8d}" for p in (50, 90, 99, 100)))
    for w in FILL_WIDTHS:
        o = sorted(c for r in results for c in r.d_rows[w])
        print(f"    D clocks, {w:2d} dots a clock    " + " ".join(f"{percentile(o, p):8d}" for p in (50, 90, 99, 100))
              + f"   rows over a row time ({ROW_CLOCKS}): {sum(1 for c in o if c > ROW_CLOCKS)}")
    o = sorted(c for r in results for c in r.e_rows)
    print("    E clocks (read the runs)    " + " ".join(f"{percentile(o, p):8d}" for p in (50, 90, 99, 100)))
    timed = [r for r in results if getattr(r, "head", None) is not None and r.quads > 100]
    if timed:
        heads = sorted(r.head for r in timed)
        print(f"  list selected before MAME shows it: {heads[0]:.3f} to {heads[-1]:.3f} of a frame "
              f"({len(timed)} frames with a scene)")
        for racing in (True, False):
            for engines in (1, 2, "2f"):
                for w in (4,):
                    lat = [latency(r, r.head, engines, w, racing) for r in timed]
                    print(f"    {'racing the beam' if racing else 'resolved first '}, N={engines}, W={w:2d}: "
                          + ", ".join(f"{v} frames late: {lat.count(v)}" for v in sorted(set(lat))))
        over = [r.frame for r in timed if r.a[1] > 2 * FRAME_CLOCKS]
        print(f"    frames whose stage A with one engine exceeds a picture period: {over}")


# ---------------------------------------------------------------------------- self-test
def selftest(rom, directory):
    """Lists made up to reach what Virtua Racing never does, each compared with render_ref.py:
    objects moved to command 0x41, and direct polygons that leave the screen, are lines,
    are moire in the backdrop colour, or have absurd coordinates."""
    import random
    status = 0
    # 1: every third object as command 0x41
    frame = FrameDump(directory)
    geo = Geometry(rom, frame)
    dl = geo.dl
    off = n = 0
    while True:
        t = geo.readi(off)
        if t == 0:
            off += 2
        elif t in (1, 0x41):
            n += 1
            if n % 3 == 0:
                dl[off] = 0x41
            off += 8
        elif t == 2:
            off = geo.skip_direct(off)
        elif t == 3:
            off += 16
        elif t == 4:
            off += 6 + (geo.readi(off + 4) + 1) * 2
        elif t in (5, 6):
            off += 6 + geo.readi(off + 4) * 2
        elif t in (7, 8):
            off += 4
        elif t in (9, 0xc):
            off += 6
        elif t == 0xa:
            off += 8
        elif t == 0xb:
            off += 26
        else:
            break
    end = off
    ref = Renderer(rom, frame).run()
    res = run_frame(rom, frame, ref)
    print(f"command 0x41 for every third object: {ref.below.covered()} dots below, {ref.above.covered()} above, "
          f"{res.bad_dots} wrong, order {'as MAME' if res.order_ok else 'WRONG'}")
    status |= bool(res.bad_dots or not res.order_ok)

    # 2: direct polygons appended to the list
    def f32bits(x):
        return struct.unpack("<I", struct.pack("<f", x))[0]

    for seed in range(4):
        rnd = random.Random(seed)
        frame = FrameDump(directory)
        dl = frame.lists[Renderer(rom, frame).list_number]

        def put32(a, v):
            dl[a], dl[a + 1] = v & 0xffff, (v >> 16) & 0xffff

        def coord():
            c = rnd.random()
            if c < 0.03:
                return rnd.choice((1e6, -1e6, 3e9, -3e9, math.inf, 40000.0, -40000.0))
            return float(rnd.randint(-500, 500)) if c < 0.8 else rnd.uniform(-900.0, 900.0)

        off = end
        put32(off, 2)
        put32(off + 2, 0x40000 if seed & 1 else 0x404f0)
        last = [coord(), coord()]
        for a, v in ((6, last[0]), (8, last[1]), (10, 1.0), (14, coord()), (16, coord()), (18, 1.0)):
            put32(off + a, f32bits(v))
        off += 18
        for _ in range(120):
            typ = rnd.choice((1, 1, 1, 2, 3))
            flags = typ | rnd.choice((0, 1, 2, 2, 2, 3)) << 8 | (0x2000 if rnd.random() < 0.3 else 0) \
                | (0x1000 if rnd.random() < 0.3 else 0)
            put32(off + 2, flags)
            put32(off + 4, rnd.randint(0, 255) << 24)
            p0 = [coord(), coord()]
            if rnd.random() < 0.2:
                p0 = list(last)                      # repeated points: lines and single dots
            for a, v in ((8, p0[0]), (10, p0[1]), (12, rnd.uniform(0.0, 50.0))):
                put32(off + a, f32bits(v))
            if typ == 2:
                off += 12
            else:
                p1 = list(p0) if rnd.random() < 0.3 else [coord(), coord()]
                put32(off + 14, f32bits(rnd.choice((0.0, 1.0, 5.0, -3.0))))
                for a, v in ((16, p1[0]), (18, p1[1]), (20, 1.0)):
                    put32(off + a, f32bits(v))
                off += 20
            last = p0
        put32(off + 2, 0)
        put32(off + 4, 0xf)
        ref = Renderer(rom, frame).run()
        res = run_frame(rom, frame, ref)
        print(f"direct polygons, seed {seed}: {ref.st['direct_quads']} quads, {ref.st['lines']} lines "
              f"({ref.hit.get('fill: line cut to the view', 0)} cut to the view), spans cut left/right "
              f"{ref.hit.get('fill: span cut at the view' + chr(39) + 's left', 0)}/"
              f"{ref.hit.get('fill: span cut at the view' + chr(39) + 's right', 0)}, wide quads {res.wide}, "
              f"{res.bad_dots} wrong dots, order {'as MAME' if res.order_ok else 'WRONG'}")
        status |= bool(res.bad_dots or not res.order_ok)
    return status


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("-")]
    if not args:
        print(__doc__)
        return 1
    rom = PolyRom(os.environ.get("G3D_IMG") or romset.DEFAULT)
    if "--selftest" in sys.argv:
        return selftest(rom, args[0])
    return report(rom, [(a.split("@") + [None])[:2] for a in args])


if __name__ == "__main__":
    sys.exit(main())
