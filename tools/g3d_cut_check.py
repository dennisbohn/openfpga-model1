#!/usr/bin/env python3
"""How the line cut of g3d_sortedge (and g3d_edge) - exact rational arithmetic, in the microprogram - compares
with MAME's draw_wireframe_line cut (double precision, as tools/hw3d_model.py's
EdgeWalker.line has it), over many lines that leave a scissor rectangle.

    python tools/g3d_cut_check.py [count] [seed]

The two agree unless an end's exact coordinate is a half-integer and the double rounding of
t*cd lands just beside it. Reports how many cut ends were exact half-integers and how many
ends differ.
"""
import random
import sys
from fractions import Fraction


def lround(x):
    import math
    return int(math.floor(abs(x) + 0.5)) * (-1 if x < 0 else 1)


def mame_cut(x1, y1, x2, y2, sc):
    """The cut of hw3d_model.EdgeWalker.line: None when nothing is left, else the ends."""
    cx1, cx2, cy1, cy2 = sc
    lx1, ly1 = float(x1), float(y1)
    cdx, cdy = float(x2) - lx1, float(y2) - ly1
    p = (-cdx, cdx, -cdy, cdy)
    q = (lx1 - cx1, cx2 - lx1, ly1 - cy1, cy2 - ly1)
    t0, t1 = 0.0, 1.0
    for i in range(4):
        if p[i] == 0.0:
            if q[i] < 0.0:
                return None
        else:
            t = q[i] / p[i]
            if p[i] < 0.0:
                t0 = max(t0, t)
            else:
                t1 = min(t1, t)
    if t0 > t1:
        return None
    if t1 < 1.0:
        x2, y2 = lround(lx1 + t1 * cdx), lround(ly1 + t1 * cdy)
    if t0 > 0.0:
        x1, y1 = lround(lx1 + t0 * cdx), lround(ly1 + t0 * cdy)
    return x1, y1, x2, y2


def exact_round(v):
    """lround of a Fraction: half away from zero."""
    a = abs(v)
    r = (a.numerator * 2 + a.denominator) // (2 * a.denominator)
    return r if v >= 0 else -r


def exact_cut(x1, y1, x2, y2, sc):
    """The same cut in exact rationals, as the microprogram computes it. Also returns how
    many of the moved ends had an exact half-integer coordinate."""
    cx1, cx2, cy1, cy2 = sc
    cdx, cdy = x2 - x1, y2 - y1
    t0, t1 = Fraction(0), Fraction(1)
    for c1, cd, lo, hi in ((x1, cdx, cx1, cx2), (y1, cdy, cy1, cy2)):
        if cd == 0:
            if c1 < lo or c1 > hi:
                return None, 0
            continue
        ne, nx = ((lo - c1), (hi - c1)) if cd > 0 else ((c1 - hi), (c1 - lo))
        t0 = max(t0, Fraction(ne, abs(cd)))
        t1 = min(t1, Fraction(nx, abs(cd)))
    if t0 > t1:
        return None, 0
    halves = 0
    ends = [x1, y1, x2, y2]
    for t, k in ((t1, 2), (t0, 0)):
        if (k == 2 and t < 1) or (k == 0 and t > 0):
            vx, vy = x1 + t * cdx, y1 + t * cdy
            halves += (vx.denominator == 2) + (vy.denominator == 2)
            ends[k], ends[k + 1] = exact_round(vx), exact_round(vy)
    return tuple(ends), halves


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 200000
    rnd = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
    cut = halves = differ = dropped_mismatch = 0
    examples = []
    for i in range(count):
        if i % 2:
            # small lines near a small rectangle: many half-integer crossings
            sc = (rnd.randint(0, 6), rnd.randint(6, 12), rnd.randint(0, 6), rnd.randint(6, 12))
            pts = [(rnd.randint(-8, 20), rnd.randint(-8, 20)) for _ in range(2)]
        else:
            x1, x2 = sorted(rnd.randint(0, 495) for _ in range(2))
            y1, y2 = sorted(rnd.randint(0, 383) for _ in range(2))
            sc = (x1, x2, y1, y2)
            s = rnd.choice((30, 600, 3000, 40000))
            pts = [(rnd.randint(-s, 495 + s), rnd.randint(-s, 383 + s)) for _ in range(2)]
        (ax, ay), (bx, by) = pts
        if (ax, ay) == (bx, by):
            continue
        m = mame_cut(ax, ay, bx, by, sc)
        e, h = exact_cut(ax, ay, bx, by, sc)
        if m != (ax, ay, bx, by) and m is not None:
            cut += 1
        halves += h
        if (m is None) != (e is None):
            dropped_mismatch += 1
        elif m != e:
            differ += 1
            if len(examples) < 5:
                examples.append(((ax, ay, bx, by), sc, m, e))
    print(f"{count} lines, {cut} cut by MAME's rule, {halves} cut ends with an exact half-integer "
          f"coordinate; ends that differ: {differ} lines; dropped by one and kept by the other: {dropped_mismatch}")
    for ex in examples:
        print("  line %s scissor %s: MAME %s, exact %s" % ex)
    return 0


if __name__ == "__main__":
    sys.exit(main())
