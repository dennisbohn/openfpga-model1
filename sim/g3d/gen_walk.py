#!/usr/bin/env python3
"""The test of stage A as a whole (rtl/g3d/g3d_geo.sv: the list walker and two geometry
engines) on one frame of MAME: its memory, the palette, the walker's view state at the frame's
start, and what the hardware-shaped model (tools/hw3d_model.py, equal to MAME) expects.

    sim/g3d/gen_walk.py build/mamerun/render/5312 [SEED]    writes build/sim/g3d_geo/
    sim/g3d/gen_walk.py --check                              compares the simulation's output

SEED appends a direct list of random records, as sim/geo/gen_geo.py does.
The check follows the segment table in list order, reads each segment's records where the
engine wrote them, and compares the whole stream with the model's records in emission order;
then the groups (pass, scissor, records).
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
sys.path.insert(0, os.path.join(ROOT, "sim", "geo"))
from render_ref import FrameDump, PolyRom  # noqa: E402
from geo_ref import light_param, bits, fdiv  # noqa: E402
from hw3d_model import Geometry  # noqa: E402
import geo_ucode as gu  # noqa: E402
import gen_geo  # noqa: E402

OUT = os.path.join(ROOT, "build", "sim", "g3d_geo")


def s16(w):
    return w - 0x10000 if w & 0x8000 else w


def generate(directory, seed=None):
    frame = FrameDump(directory)
    frame.lists = (list(frame.lists[0]), list(frame.lists[1]))
    if seed is not None:
        gen_geo.add_direct(frame, seed)
    rom = PolyRom(None)
    w = gen_geo.Walker(frame)
    os.makedirs(OUT, exist_ok=True)

    mem = {}
    for k, x in enumerate(rom.w):
        if x:
            mem[gu.ROM_BASE + k] = x
    tgp = frame.tgp_ram
    for k in range(0, len(tgp), 2):
        x = tgp[k] | tgp[k + 1] << 16
        if x:
            mem[gu.TGPRAM_BASE + k // 2] = x
    for k, x in frame.poly_ram.items():
        mem[gu.PRAM_BASE + k] = x
    for k in range(0, len(frame.xlat) - 1, 2):
        mem[gu.XLAT_BASE + k // 2] = frame.xlat[k] | frame.xlat[k + 1] << 16
    for mode, raw in frame.lightparam.items():
        for j, x in enumerate(light_param(raw)[:3]):
            mem[gu.LP_BASE + 4 * mode + j] = bits(x)
        mem[gu.LP_BASE + 4 * mode + 3] = raw >> 24
    lists = frame.lists[0] + frame.lists[1]
    for k in range(0, 0x10000, 2):
        x = lists[k] | lists[k + 1] << 16
        if x:
            mem[gu.LIST_BASE + k // 2] = x
    with open(os.path.join(OUT, "mem.hex"), "w") as f:
        last = None
        for adr in sorted(mem):
            if adr != last:
                f.write(f"@{adr:06x}\n")
            f.write(f"{mem[adr]:08x}\n")
            last = adr + 1
    with open(os.path.join(OUT, "pal.hex"), "w") as f:
        f.writelines(f"{x:04x}\n" for x in frame.palette[:0x2000])
    with open(os.path.join(OUT, "div255.mem"), "w") as f:
        f.writelines(f"{bits(fdiv(float(k), 255.0)):08x}\n" for k in range(256))

    # the walker's state when the frame starts: words 13..25 of a job, specular, the scissor
    vp = [s16(x) for x in w.vp]
    xc, yc, x1, y2, x2, y1 = vp[0], 383 - (vp[1] - 39), vp[2], 383 - (vp[3] - 39), vp[4], 383 - (vp[5] - 39)
    st = [x & 0xffffffff for x in (xc, yc, x1, x2, y1, y2)] + w.zoom + list(w.trans) + list(w.light)
    with open(os.path.join(OUT, "walker.hex"), "w") as f:
        f.writelines(f"{x:08x}\n" for x in st)
        f.writelines(f"{x & 0xffffffff:08x}\n" for x in (w.spec & 1, x1, x2, y1, y2,
                                                           1 if gen_geo.Walker.shown(frame) else 0,
                                                           frame.frame_number & 1,
                                                           int((frame.listctl[1] & 0x1f) == 0x1f)))

    geo = Geometry(rom, frame).run()
    recs = []
    for r in geo.records:
        attr = (0x80000000 if r.above else 0) | (0x10000 if r.moire else 0) | r.colour
        recs.append([r.key, attr] + [(y & 0xffff) << 16 | (x & 0xffff) for x, y in r.pts] + [r.cinf, 0])
    groups = [[int(above), sc[0], sc[1], sc[2], sc[3], count] for above, sc, first, count in geo.groups]
    with open(os.path.join(OUT, "expect.json"), "w") as f:
        json.dump({"records": recs, "groups": groups}, f)
    print(f"frame {frame.frame}: {geo.st['records']} records, {len(recs)} quads, {len(groups)} groups expected")


def check():
    exp = json.load(open(os.path.join(OUT, "expect.json")))
    mem = {}
    for line in open(os.path.join(OUT, "writes.txt")):
        a, v = line.split()
        mem[int(a, 16)] = int(v, 16)
    segs = {}
    for line in open(os.path.join(OUT, "segs.txt")):
        a, v = line.split()
        segs[int(a, 16)] = int(v, 16)
    grps = []
    for line in open(os.path.join(OUT, "groups.txt")):
        grps.append(int(line.split()[1], 16))
    stream, counts = [], []
    for n in range(len(segs)):
        v = segs[n]
        line, count = v >> 47, (v >> 33) & 0x3fff
        counts.append(count)
        for q in range(count):
            stream.append([mem.get(8 * line + 8 * q + j) for j in range(8)])
    want = exp["records"]
    bad = sum(1 for a, b in zip(stream, want) if a != b) + abs(len(stream) - len(want))
    first = next((i for i, (a, b) in enumerate(zip(stream, want)) if a != b), None)
    if first is not None:
        print("  first difference:", [hex(x) if x is not None else None for x in stream[first]], "expected",
              [hex(x) for x in want[first]])
    print(f"{len(segs)} segments, {len(stream)} records in list order, {len(want)} expected, {bad} differ"
          + (f" (first at {first})" if first is not None else ""))
    def f16(x):
        x &= 0xffff
        return x - 0x10000 if x & 0x8000 else x
    got = []
    for g in grps:
        above, gfirst, gn = g >> 85 & 1, g >> 75 & 0x3ff, g >> 64 & 0x7ff
        recs = sum(counts[gfirst:gfirst + gn])
        if recs:                          # the model has no group without records
            got.append([above, f16(g >> 48), f16(g >> 32), f16(g >> 16), f16(g), recs])
    gbad = int(len(got) != len(exp["groups"]))
    for n, (g, e) in enumerate(zip(got, exp["groups"])):
        if g != e:
            gbad += 1
            print(f"group {n}: {g}, expected {e}")
    print(f"{len(grps)} groups, {len(exp['groups'])} expected, {gbad} differ")
    return 1 if bad or gbad else 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        sys.exit(check())
    generate(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else None)
