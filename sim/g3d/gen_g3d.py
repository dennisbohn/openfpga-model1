#!/usr/bin/env python3
"""Inputs and expected results for the testbenches of the 3D blocks B, C, D (rtl/g3d/), made
from the stage data of tools/hw3d_dump.py (which equals MAME dot for dot) or made up.

    python sim/g3d/gen_g3d.py b <dump dir> <out dir> [seed]     sort: records, tables -> order
    python sim/g3d/gen_g3d.py binherit <out dir> [seed]         sort: made-up groups with inherit
    python sim/g3d/gen_g3d.py c <dump dir> <out dir> [seed]     edge walk: order -> spans
    python sim/g3d/gen_g3d.py crand <out dir> [seed]            edge walk: made-up quads and scissors
    python sim/g3d/gen_g3d.py d <dump dir> <out dir> [seed]     row fill: spans -> dots
    python sim/g3d/gen_g3d.py drand <out dir> [seed]            row fill: made-up span words

Files (all numbers hexadecimal):
  mem.hex      the SDRAM image, "@word address" lines and words ($readmemh)
  seg.hex      segment table, 68-bit entries;  grp.hex  group table, 86-bit entries
  rowtab.hex   the row table of the span lists (D), 18-bit entries {tail block, fill}
  cfg.txt      numbers the testbench needs, one a line (see each writer)
  expect_*.txt what the block must produce
The memory map is the one g3d_sortedge's parameters default to (records 2E80000 and 2EC0000,
work areas 2F00000 and 2F20000, span areas 1000000 and 1100000, order stream 2FA0000).
"""
import os
import random
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from hw3d_model import Rec, EdgeWalker, transformed_key, sort_group, resolve_row  # noqa: E402

WIDTH, HEIGHT = 496, 384
REC_BASE = 0x2E80000          # engine 0; engine 1 at +0x40000
REC1_BASE = 0x2EC0000
ORDER_BASE = 0x2FA0000
SPAN_BASE = (0x1000000, 0x1100000)
BLOCK_LIMIT = 32768           # span blocks a picture
STATIC_BLOCKS = 2 * HEIGHT    # the first block of every row and layer


def u32(v):
    return v & 0xffffffff


def s32(v):
    v &= 0xffffffff
    return v - (1 << 32) if v & 0x80000000 else v


def f2b(x):
    return struct.unpack("<I", struct.pack("<f", x))[0]


# ---------------------------------------------------------------- reading the dump
def read_records(d):
    recs = []
    for line in open(os.path.join(d, "records.txt")):
        f = [int(t, 16) for t in line.split()]
        r = Rec()
        r.seq, r.group, r.above, r.key, r.colour, r.moire = f[0], f[1], bool(f[2]), f[3], f[4], bool(f[5])
        r.pts = [(s32(f[6 + 2 * i]), s32(f[7 + 2 * i])) for i in range(4)]
        recs.append(r)
    return recs


def read_groups(d):
    out = []
    for line in open(os.path.join(d, "groups.txt")):
        f = [int(t, 16) for t in line.split()]
        out.append((bool(f[0]), (s32(f[1]), s32(f[2]), s32(f[3]), s32(f[4])), f[5], f[6]))
    return out


def read_order(d):
    groups = []
    for line in open(os.path.join(d, "order.txt")):
        t = line.split()
        if t[0] == "g":
            groups.append([])
        else:
            groups[-1].append(int(t[0], 16))
    return groups


def read_rows(path):
    """spans.txt or runs.txt: {(layer, row): [words]}"""
    rows = {}
    cur = None
    for line in open(path):
        t = line.split()
        if t[0] == "r":
            cur = rows.setdefault((int(t[1], 16), int(t[2], 16)), [])
        else:
            cur.append(int(t[0], 16))
    return rows


# ---------------------------------------------------------------- writing
class Image:
    """A sparse SDRAM image in 32-bit words, by word address."""

    def __init__(self):
        self.w = {}

    def put(self, byte_addr, words):
        a = byte_addr >> 2
        for i, v in enumerate(words):
            self.w[a + i] = u32(v)

    def write(self, path):
        with open(path, "w") as f:
            last = None
            for a in sorted(self.w):
                if a != last:
                    f.write(f"@{a:x}\n")
                f.write(f"{self.w[a]:08x}\n")
                last = a + 1


def record_words(r, inherit=False):
    w1 = (int(r.above) << 31) | (int(inherit) << 30) | (int(r.moire) << 16) | (r.colour & 0xffff)
    pts = [((y & 0xffff) << 16) | (x & 0xffff) for x, y in r.pts]
    return [r.key, w1] + pts + [0, 0]


def write_tables(out, segs, groups):
    """segs: (line address, count, last_valid, last_key); groups: (above, first seg, seg count, scissor)"""
    with open(os.path.join(out, "seg.hex"), "w") as f:
        for la, cnt, lv, lk in segs:
            f.write(f"{(la << 47) | (cnt << 33) | (int(lv) << 32) | lk:017x}\n")
    with open(os.path.join(out, "grp.hex"), "w") as f:
        for above, fs, ns, sc in groups:
            v = (int(above) << 85) | (fs << 75) | (ns << 64)
            for i, c in enumerate(sc):
                v |= (c & 0xffff) << (48 - 16 * i)
            f.write(f"{v:022x}\n")


class Placer:
    """Puts records into the two engines' areas in segments of varied sizes, alternating
    engines, as two geometry engines dealt objects in turn would leave them."""

    def __init__(self, rnd):
        self.rnd = rnd
        self.next = [REC_BASE >> 5, REC1_BASE >> 5]
        self.engine = 0
        self.line_of = {}             # record seq -> line address
        self.segs = []

    def size(self):
        c = self.rnd.random()
        if c < 0.05:
            return 0
        if c < 0.5:
            return self.rnd.randint(1, 8)
        if c < 0.9:
            return self.rnd.randint(9, 60)
        return self.rnd.randint(61, 400)

    def group(self, records, img):
        """records in list order (no inherit flags; last_valid and last_key random, which
        must then change nothing); returns (first segment, segment count)"""
        first = len(self.segs)
        i = 0
        while True:
            n = min(self.size(), len(records) - i)
            la = self.next[self.engine]
            for k in range(n):
                r = records[i + k]
                self.line_of[r.seq] = la + k
                img.put((la + k) << 5, record_words(r))
            self.next[self.engine] += n
            self.segs.append((la, n, self.rnd.random() < 0.5, self.rnd.getrandbits(32)))
            self.engine ^= 1
            i += n
            if i == len(records) and self.rnd.random() < 0.7:
                break
        return first, len(self.segs) - first


def write_cfg(out, *vals):
    with open(os.path.join(out, "cfg.txt"), "w") as f:
        for v in vals:
            f.write(f"{v:x}\n")


# ---------------------------------------------------------------- B
def make_b(dump, out, seed):
    rnd = random.Random(seed)
    recs = read_records(dump)
    groups = read_groups(dump)
    order = read_order(dump)
    img = Image()
    pl = Placer(rnd)
    gtab = []
    for gi, (above, sc, first, count) in enumerate(groups):
        fs, ns = pl.group(recs[first:first + count], img)
        gtab.append((above, fs, ns, sc))
    expect = []
    for gi, seqs in enumerate(order):
        expect.append(len(seqs))
        expect.extend(pl.line_of[s] for s in seqs)
    finish_b(out, img, pl.segs, gtab, expect)


def finish_b(out, img, segs, gtab, expect):
    os.makedirs(out, exist_ok=True)
    img.write(os.path.join(out, "mem.hex"))
    write_tables(out, segs, gtab)
    write_cfg(out, len(gtab), len(expect))
    with open(os.path.join(out, "expect_order.txt"), "w") as f:
        f.writelines(f"{w:08x}\n" for w in expect)
    print(f"{out}: {len(gtab)} groups, {len(segs)} segments, {len(expect)} order words")


def make_binherit(out, seed, *_):
    """Made-up groups that exercise the running key: records that inherit it, segments that
    set it (last_valid) or not, layer passes that reset it, groups and segments without
    records, ties, -0.0, constant digits, NaNs."""
    rnd = random.Random(seed)
    img = Image()
    pl = Placer(rnd)
    gtab = []
    expect = []
    seq = 0
    pool = [f2b(x) for x in (0.0, -0.0, 1.0, -1.0, 2.5, 100.0, -3.75, 1e-30, -1e30, 7.0, 0.5)]
    pool += [0x7fc00000, 0xffc00001, 0x41200000, 0x41200001, 0x41210000, 0xc1200000]
    n_groups = rnd.randint(6, 12)
    switch = rnd.randint(1, n_groups - 1)          # first group of the 0x41 pass
    rk = 0
    for g in range(n_groups):
        above = g >= switch
        if g == 0 or g == switch:
            rk = 0
        kind = rnd.random()
        n = rnd.choice((0, 1, 2, rnd.randint(3, 30), rnd.randint(30, 300), rnd.randint(300, 1500)))
        recs, inh = [], {}
        for i in range(n):
            r = Rec()
            r.seq, r.above, r.moire, r.colour = seq, above, False, rnd.getrandbits(16)
            r.pts = [(rnd.randint(-5, 500), rnd.randint(-5, 390)) for _ in range(4)]
            if kind < 0.2:
                r.key = 0x42000000 | rnd.getrandbits(8)              # only the low digit differs
            elif kind < 0.3:
                r.key = 0x3f800000                                   # all equal
            elif rnd.random() < 0.4:
                r.key = rnd.choice(pool)
            else:
                r.key = rnd.getrandbits(32)
            recs.append(r)
            seq += 1
        # segments: the records that inherit are at a segment's start
        first = len(pl.segs)
        i = 0
        resolved = []
        while True:
            m = min(pl.size(), n - i)
            la = pl.next[pl.engine]
            n_inh = rnd.choice((0, 0, 1, 2, m)) if m else 0
            for k in range(m):
                r = recs[i + k]
                inherit = k < min(n_inh, m)
                pl.line_of[r.seq] = la + k
                w = record_words(r, inherit)
                if inherit:
                    w[0] = rnd.getrandbits(32)                       # must be ignored
                img.put((la + k) << 5, w)
                rr = Rec()
                rr.seq, rr.key = r.seq, (rk if inherit else r.key)
                resolved.append(rr)
            lv = rnd.random() < 0.6
            lk = rnd.choice(pool) if rnd.random() < 0.5 else rnd.getrandbits(32)
            if lv:
                rk = lk
            pl.segs.append((la, m, lv, lk))
            pl.next[pl.engine] += m
            pl.engine ^= 1
            i += m
            if i == n and rnd.random() < 0.6:
                break
        gtab.append((above, first, len(pl.segs) - first, (0, WIDTH - 1, 0, HEIGHT - 1)))
        ordered, _, _ = sort_group(resolved)
        expect.append(n)
        expect.extend(pl.line_of[r.seq] for r in ordered)
    finish_b(out, img, pl.segs, gtab, expect)


# ---------------------------------------------------------------- C
def write_c(out, img, gtab, expect_rows, n_groups, segs=()):
    os.makedirs(out, exist_ok=True)
    img.write(os.path.join(out, "mem.hex"))
    write_tables(out, segs, gtab)
    write_cfg(out, n_groups)
    with open(os.path.join(out, "expect_spans.hex"), "w") as f:
        for layer in (0, 1):                     # per layer and row: the count, then the words
            for y in range(HEIGHT):
                words = expect_rows.get((layer, y), [])
                f.write(f"{len(words):08x}\n")
                f.writelines(f"{w:08x}\n" for w in words)
    n = sum(len(v) for v in expect_rows.values())
    print(f"{out}: {n_groups} groups, {n} span words expected")


def place_order(img, rnd, groups_recs, gtab_in):
    """Records into the engine areas, the order stream after them as B writes it."""
    pl = Placer(rnd)
    gtab = []
    words = []
    for (above, sc), recs in zip(gtab_in, groups_recs):
        fs, ns = pl.group(recs, img)
        gtab.append((above, fs, ns, sc))
    return pl, gtab


def make_c(dump, out, seed):
    rnd = random.Random(seed)
    recs = read_records(dump)
    groups = read_groups(dump)
    order = read_order(dump)
    by_seq = {r.seq: r for r in recs}
    img = Image()
    pl, gtab = place_order(img, rnd, [recs[f:f + c] for _, _, f, c in groups],
                           [(a, sc) for a, sc, _, _ in groups])
    stream = []
    for seqs in order:
        stream.append(len(seqs))
        stream.extend(pl.line_of[s] for s in seqs)
    img.put(ORDER_BASE, stream)
    rows = read_rows(os.path.join(dump, "spans.txt"))
    write_c(out, img, gtab, rows, len(groups), pl.segs)


KINDS = "olfswx"     # ordinary, lines, flat, shared y values, wild coordinates, far off


def rand_quad(rnd, seq, above, kinds=KINDS):
    r = Rec()
    r.seq, r.above = seq, above
    r.moire = rnd.random() < 0.3
    r.colour = rnd.getrandbits(15) | (0x8000 if rnd.random() < 0.2 else 0)
    r.key = rnd.getrandbits(32)
    while True:
        c = rnd.random()
        k = "o" if c < 0.35 else "l" if c < 0.5 else "f" if c < 0.6 else "s" if c < 0.75 else "w" if c < 0.9 else "x"
        if k in kinds:
            break

    def pt(spread):
        return (rnd.randint(-spread, WIDTH + spread), rnd.randint(-spread, HEIGHT + spread))
    if c < 0.35:                                     # ordinary, on screen
        cx, cy = rnd.randint(-20, WIDTH + 20), rnd.randint(-20, HEIGHT + 20)
        s = rnd.choice((2, 8, 40, 200, 600))
        r.pts = [(cx + rnd.randint(-s, s), cy + rnd.randint(-s, s)) for _ in range(4)]
    elif c < 0.5:                                    # lines and dots: two or one distinct points
        a, b = pt(rnd.choice((0, 20, 300))), pt(rnd.choice((0, 20, 300)))
        if rnd.random() < 0.3:
            b = (a[0] + rnd.randint(-3, 3), a[1] + rnd.randint(-3, 3))
        r.pts = [rnd.choice((a, b)) for _ in range(4)]
        r.pts[0] = a
        if rnd.random() < 0.9:
            r.pts[rnd.randint(1, 3)] = b
    elif c < 0.6:                                    # flat: one row
        y = rnd.randint(-5, HEIGHT + 5)
        r.pts = [(rnd.randint(-100, 600), y) for _ in range(4)]
    elif c < 0.75:                                   # shared y values, non-convex orders
        ys = [rnd.randint(-30, HEIGHT + 30) for _ in range(2)]
        r.pts = [(rnd.randint(-100, 600), rnd.choice(ys)) for _ in range(4)]
    elif c < 0.9:                                    # wild coordinates (direct polygons)
        r.pts = [(rnd.randint(-32768, 32767), rnd.randint(-32768, 32767)) for _ in range(4)]
    else:                                            # far off, steep, tiny
        r.pts = [(rnd.randint(-2000, 2500), rnd.randint(-2000, 2400)) for _ in range(4)]
    return r


def make_crand(out, seed, kinds=KINDS):
    """Made-up quads; a test whose span lists would not fit into a picture's span area (8,192
    blocks) is made again with fewer quads."""
    for attempt in range(12):
        if make_crand_try(out, random.Random(seed * 100 + attempt), kinds, 0.6 ** attempt):
            return
    raise SystemExit("crand: no test that fits")


def make_crand_try(out, rnd, kinds, scale):
    img = Image()
    n_groups = rnd.randint(4, 10)
    switch = rnd.randint(1, n_groups)
    groups_recs, gtab_in = [], []
    seq = 0
    for g in range(n_groups):
        above = g >= switch
        c = rnd.random()
        if c < 0.3:
            sc = (0, WIDTH - 1, 0, HEIGHT - 1)
        elif c < 0.9:
            x1, x2 = sorted(rnd.randint(0, WIDTH - 1) for _ in range(2))
            y1, y2 = sorted(rnd.randint(0, HEIGHT - 1) for _ in range(2))
            sc = (x1, x2, y1, y2)
        else:                                        # empty or inverted rectangles
            sc = (rnd.randint(0, WIDTH - 1), rnd.randint(0, WIDTH - 1),
                  rnd.randint(0, HEIGHT - 1), rnd.randint(0, HEIGHT - 1))
        n = int(rnd.choice((0, 1, rnd.randint(2, 40), rnd.randint(40, 250))) * scale)
        recs = [rand_quad(rnd, seq + i, above, kinds) for i in range(n)]
        seq += n
        groups_recs.append(recs)
        gtab_in.append((above, sc))
    pl, gtab = place_order(img, rnd, groups_recs, gtab_in)
    walker = EdgeWalker()
    stream = []
    for (above, sc), recs in zip(gtab_in, groups_recs):
        order = list(recs)
        rnd.shuffle(order)                           # any drawing order will do here
        stream.append(len(order))
        for r in order:
            stream.append(pl.line_of[r.seq])
            walker.quad(r, sc)
    img.put(ORDER_BASE, stream)
    rows = {(layer, y): walker.rows[layer][y] for layer in (0, 1) for y in range(HEIGHT)}
    # g3d_sortedge: a block that fills goes on in the next block, after the first block and a chunk's last in a
    # new chunk of eight
    extra = sum(8 * -(-(len(w) // 7) // 8) for w in rows.values())
    if STATIC_BLOCKS + extra > BLOCK_LIMIT:
        return False
    write_c(out, img, gtab, rows, n_groups, pl.segs)
    return True


# ---------------------------------------------------------------- D
def write_d(out, rnd, rows, pic, expect_rows):
    """Span lists as g3d_sortedge leaves them: the first block of (layer, row) is block
    layer*384 + row, then chunks of eight blocks with consecutive numbers from 768 on (here the
    chunks in a shuffled order); a block is its link (word 0) and seven span words."""
    os.makedirs(out, exist_ok=True)
    img = Image()
    base = SPAN_BASE[pic]
    need = []
    for layer in (0, 1):
        for y in range(HEIGHT):
            words = rows.get((layer, y), [])
            need.append(-(-max(0, -(-len(words) // 7) - 1) // 8))      # chunks
    chunks = list(range(STATIC_BLOCKS, STATIC_BLOCKS + 8 * sum(need), 8))
    rnd.shuffle(chunks)
    assert STATIC_BLOCKS + 8 * len(chunks) <= BLOCK_LIMIT
    tab = [0] * (4 * HEIGHT)
    for layer in (0, 1):
        for y in range(HEIGHT):
            words = rows.get((layer, y), [])
            blk = layer * HEIGHT + y
            fill = 0
            for i, w in enumerate(words):
                if fill == 7:
                    nb = chunks.pop() if blk < STATIC_BLOCKS or blk % 8 == 7 else blk + 1
                    img.put(base + blk * 32, [nb])
                    blk, fill = nb, 0
                img.put(base + blk * 32 + 4 + fill * 4, [w])
                fill += 1
            tab[(2 * pic + layer) * HEIGHT + y] = (blk << 3) | fill
    # the other picture's half of the table points at garbage, which D must not read
    for i in range(4 * HEIGHT):
        if i // (2 * HEIGHT) != pic:
            tab[i] = (rnd.randint(0, 32767) << 3) | rnd.randint(0, 7)
    img.write(os.path.join(out, "mem.hex"))
    with open(os.path.join(out, "rowtab.hex"), "w") as f:
        f.writelines(f"{v:05x}\n" for v in tab)
    write_cfg(out, pic)
    with open(os.path.join(out, "expect_dots.txt"), "w") as f:
        for layer in (0, 1):
            for y in range(HEIGHT):
                dots = expect_rows[(layer, y)]
                f.write(" ".join(f"{d:05x}" for d in dots) + "\n")
    print(f"{out}: picture {pic}, {sum(len(v) for v in rows.values())} span words, "
          f"{STATIC_BLOCKS + 8 * sum(need)} blocks")


def runs_to_dots(runs):
    """A row's run words as 17-bit dots {hit, half, colour15}, 0 where transparent."""
    dots = []
    for w in runs:
        e = (w >> 17) & 0x1ff
        d = 0 if w & 0x10000 else 0x10000 | (w & 0xffff)
        dots.extend([d] * (e + 1 - len(dots)))
    return dots


def make_d(dump, out, seed):
    rnd = random.Random(seed)
    spans = read_rows(os.path.join(dump, "spans.txt"))
    runs = read_rows(os.path.join(dump, "runs.txt"))
    expect = {k: runs_to_dots(v) for k, v in runs.items()}
    write_d(out, rnd, spans, seed & 1, expect)


def make_drand(out, seed, *_):
    rnd = random.Random(seed)
    rows, expect = {}, {}
    for layer in (0, 1):
        for y in range(HEIGHT):
            n = rnd.choice((0, 0, 1, 3, 7, 8, 14, 15, rnd.randint(0, 60), rnd.randint(60, 300)))
            words = []
            for _ in range(n):
                if rnd.random() < 0.15:
                    words.append(0x1ff << 23)        # half brightness for the next span
                    continue
                xa = rnd.randint(0, WIDTH - 1)
                ln = rnd.randint(1, min(128, WIDTH - xa)) if rnd.random() < 0.7 else rnd.randint(1, 4)
                ln = min(ln, WIDTH - xa)
                words.append(xa << 23 | (ln - 1) << 16 | (0x8000 if rnd.random() < 0.3 else 0)
                             | rnd.getrandbits(15))
            rows[(layer, y)] = words
            expect[(layer, y)] = runs_to_dots(resolve_row(y, words)[0])
    write_d(out, rnd, rows, seed & 1, expect)


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    mode = sys.argv[1]
    if mode in ("b", "c", "d"):
        dump, out = sys.argv[2], sys.argv[3]
        seed = int(sys.argv[4]) if len(sys.argv) > 4 else 1
        {"b": make_b, "c": make_c, "d": make_d}[mode](dump, out, seed)
    else:
        out = sys.argv[2]
        seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
        extra = sys.argv[4:]                     # crand: the kinds of quads (default all)
        {"binherit": make_binherit, "crand": make_crand, "drand": make_drand}[mode](out, seed, *extra)
    return 0


if __name__ == "__main__":
    sys.exit(main())
