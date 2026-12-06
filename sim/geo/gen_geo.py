#!/usr/bin/env python3
"""The test of the geometry microprogram (tools/geo_ucode.py): the jobs that the list walker
will hand the engines for one frame of MAME, the memory the engine reads, and the records the
hardware-shaped model (tools/hw3d_model.py, equal to MAME) expects.

    sim/geo/gen_geo.py build/mamerun/render/5312      writes build/sim/geo/
    sim/geo/gen_geo.py build/mamerun/render/5312 SEED  ... with a direct list (command 2) of
                                                      random records appended to the list
    sim/geo/gen_geo.py --check                        compares the simulation's writes

The jobs are made by a walk of the display list as render_ref.Renderer.render_pass does it
(both passes), one engine takes them all in list order. Commands 4, 5 and 6 change the memory
image at once; the generator says so if one comes after the first job (then the test is not
exact for the jobs before it, the walker will wait for the engines there).
"""
import json
import math
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from render_ref import FrameDump, PolyRom  # noqa: E402
from geo_ref import light_param, bits, unbits  # noqa: E402
from hw3d_model import Geometry  # noqa: E402
import geo_ucode as gu  # noqa: E402

OUT = os.path.join(ROOT, "build", "sim", "geo")


def s16(w):
    return w - 0x10000 if w & 0x8000 else w


class Walker:
    """The list walker's view state and its jobs."""

    def __init__(self, frame):
        st = frame.state
        self.lists = frame.lists
        self.dl = frame.lists[1 if self.shown(frame) else 0]
        self.vp = st.get("viewport", [0] * 6)
        z = st.get("zoom", [0, 0])                     # MAME keeps four times the list's zoom
        self.zoom = [bits(unbits(w) * 0.25) for w in z]
        self.trans = st.get("trans", [0, 0])
        self.light = st.get("light", [0, 0, 0])
        self.spec = st.get("spec_enable", 0)
        self.odd = frame.frame_number & 1
        self.jobs = []
        self.late = []                                 # memory commands after the first job
        self.tgp = list(frame.tgp_ram)
        self.lp = {k: w for k, w in frame.lightparam.items()}
        self.pram = dict(frame.poly_ram)

    @staticmethod
    def shown(frame):
        ctl = list(frame.listctl)
        if not ctl[0] & 4:
            ctl[0] = (ctl[0] & ~0x40) | (0x40 if ctl[0] & 8 else 0)
        return bool(ctl[0] & 0x40)

    def readi(self, a):
        return self.dl[a & 0x7fff] | self.dl[(a + 1) & 0x7fff] << 16

    def job(self, cmd, above, tex, padr, size):
        vp = [s16(w) for w in self.vp]
        xc, yc = vp[0], 383 - (vp[1] - 39)
        x1, y2, x2, y1 = vp[2], 383 - (vp[3] - 39), vp[4], 383 - (vp[5] - 39)
        w = [cmd] + list(self.t) + [x & 0xffffffff for x in (xc, yc, x1, x2, y1, y2)]
        w += self.zoom + list(self.trans) + list(self.light)
        w += [(self.spec & 1) | self.odd << 1 | above << 2, tex, padr, size, 0]
        assert len(w) == gu.JOB_WORDS - 1
        self.jobs.append(w + [0])

    def walk(self, above):
        self.t = [bits(x) for x in (1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0)]
        off = 0
        while True:
            typ = self.readi(off)
            if typ == 0:
                off += 2
            elif typ in (1, 0x41):
                if (typ == 0x41) == above:
                    tex, padr, size = self.readi(off + 2), self.readi(off + 4), self.readi(off + 6)
                    if tex != 0xffffffff and size < 0x1000000:
                        self.job(1, int(above), tex, padr, size)
                off += 8
            elif typ == 2:
                if not above:
                    self.job(2, 0, 0, gu.LIST_BASE + (0x4000 if self.dl is self.lists[1] else 0), off)
                off += 18
                while True:
                    t = self.readi(off + 2) & 3
                    if not t:
                        break
                    off += 12 if t == 2 else 20
                off += 4
            elif typ == 3:
                self.vp = [self.dl[(off + 4 + 2 * k) & 0x7fff] for k in range(6)]
                off += 16
            elif typ in (4, 5, 6):
                adr, n = self.readi(off + 2), self.readi(off + 4)
                if self.jobs:
                    self.late.append(typ)
                if typ == 4:
                    n += 1
                    for k in range(n):
                        self.tgp[adr - 0x40000 + k] = self.dl[(off + 6 + 2 * k) & 0x7fff]
                elif typ == 5:
                    for k in range(n):
                        self.pram[(adr - 0x800000 + k) & 0x3fffff] = self.readi(off + 6 + 2 * k)
                else:
                    for k in range(n):
                        self.lp[k + adr] = self.readi(off + 6 + 2 * k)
                off += 6 + n * 2
            elif typ == 7:
                self.spec = self.readi(off + 2) & 1
                off += 4
            elif typ == 8:
                off += 4
            elif typ == 9:
                self.zoom = [self.readi(off + 2), self.readi(off + 4)]
                off += 6
            elif typ == 0xa:
                self.light = [self.readi(off + 2), self.readi(off + 4), self.readi(off + 6)]
                off += 8
            elif typ == 0xb:
                self.t = [self.readi(off + 2 + 2 * k) for k in range(12)]
                off += 26
            elif typ == 0xc:
                self.trans = [self.readi(off + 2), self.readi(off + 4)]
                off += 6
            else:
                break


def add_direct(frame, seed):
    """a direct list of 120 random records at the end of the shown list, as the self-test of
    tools/hw3d_model.py makes them: off-screen points, lines, repeated points, moire, absurd
    coordinates"""
    dl = frame.lists[1 if Walker.shown(frame) else 0]

    def readi(a):
        return dl[a & 0x7fff] | dl[(a + 1) & 0x7fff] << 16

    off = 0
    while True:
        t = readi(off)
        if t == 0:
            off += 2
        elif t in (1, 0x41):
            off += 8
        elif t == 2:
            off += 18
            while readi(off + 2) & 3:
                off += 12 if readi(off + 2) & 3 == 2 else 20
            off += 4
        elif t == 3:
            off += 16
        elif t == 4:
            off += 6 + (readi(off + 4) + 1) * 2
        elif t in (5, 6):
            off += 6 + readi(off + 4) * 2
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
    rnd = random.Random(seed)

    def put32(a, v):
        dl[a], dl[a + 1] = v & 0xffff, (v >> 16) & 0xffff

    def coord():
        c = rnd.random()
        if c < 0.03:
            return rnd.choice((1e6, -1e6, 3e9, -3e9, math.inf, 40000.0, -40000.0))
        return float(rnd.randint(-500, 500)) if c < 0.8 else rnd.uniform(-900.0, 900.0)

    put32(off, 2)
    put32(off + 2, 0x40000 if seed & 1 else 0x404f0)
    last = [coord(), coord()]
    for a, v in ((6, last[0]), (8, last[1]), (10, 1.0), (14, coord()), (16, coord()), (18, 1.0)):
        put32(off + a, bits(v))
    off += 18
    for _ in range(120):
        typ = rnd.choice((1, 1, 1, 2, 3))
        flags = typ | rnd.choice((0, 1, 2, 2, 2, 3)) << 8 | (0x2000 if rnd.random() < 0.3 else 0)             | (0x1000 if rnd.random() < 0.3 else 0)
        put32(off + 2, flags)
        put32(off + 4, rnd.randint(0, 255) << 24)
        p0 = [coord(), coord()]
        if rnd.random() < 0.2:
            p0 = list(last)
        for a, v in ((8, p0[0]), (10, p0[1]), (12, rnd.uniform(0.0, 50.0))):
            put32(off + a, bits(v))
        if typ == 2:
            off += 12
        else:
            p1 = list(p0) if rnd.random() < 0.3 else [coord(), coord()]
            put32(off + 14, bits(rnd.choice((0.0, 1.0, 5.0, -3.0))))
            for a, v in ((16, p1[0]), (18, p1[1]), (20, 1.0)):
                put32(off + a, bits(v))
            off += 20
        last = p0
    put32(off + 2, 0)
    put32(off + 4, 0xf)


def generate(directory, seed=None):
    frame = FrameDump(directory)
    frame.lists = (list(frame.lists[0]), list(frame.lists[1]))
    if seed is not None:
        add_direct(frame, seed)
    rom = PolyRom(None)
    w = Walker(frame)
    enabled = (frame.listctl[1] & 0x1f) == 0x1f
    if enabled:
        w.walk(False)
        w.walk(True)
    w.jobs.append([3] + [0] * (gu.JOB_WORDS - 1))          # stop
    w.jobs[0][30] = gu.REC_BASE
    os.makedirs(OUT, exist_ok=True)

    mem = {}
    for k, x in enumerate(rom.w):
        if x:
            mem[gu.ROM_BASE + k] = x
    for k in range(0, len(w.tgp), 2):
        x = w.tgp[k] | w.tgp[k + 1] << 16
        if x:
            mem[gu.TGPRAM_BASE + k // 2] = x
    for k, x in w.pram.items():
        mem[gu.PRAM_BASE + k] = x
    for k in range(0, len(frame.xlat) - 1, 2):
        mem[gu.XLAT_BASE + k // 2] = frame.xlat[k] | frame.xlat[k + 1] << 16
    for k in range(0x400):
        mem[gu.PAL_BASE + k] = frame.palette[0x1000 + k]
    mem[gu.PAL_BASE + 0x400] = frame.palette[0]
    for mode, raw in w.lp.items():
        a, d, s, p = light_param(raw)
        for j, x in enumerate((bits(a), bits(d), bits(s), p)):
            mem[gu.LP_BASE + 4 * mode + j] = x
    lists = list(frame.lists[0]) + list(frame.lists[1])
    for k in range(0, 0x10000, 2):                    # both lists, for direct polygons
        x = lists[k] | lists[k + 1] << 16
        if x:
            mem[gu.LIST_BASE + k // 2] = x
    for n, job in enumerate(w.jobs):
        for j, x in enumerate(job):
            mem[gu.JOB_BASE + gu.JOB_WORDS * n + j] = x & 0xffffffff
    with open(os.path.join(OUT, "mem.hex"), "w") as f:
        last = None
        for adr in sorted(mem):
            if adr != last:
                f.write(f"@{adr:06x}\n")
            f.write(f"{mem[adr]:08x}\n")
            last = adr + 1

    geo = Geometry(rom, frame).run()
    recs = []
    for r in geo.records:
        attr = (0x80000000 if r.above else 0) | (0x10000 if r.moire else 0) | r.colour
        pts = [(y & 0xffff) << 16 | (x & 0xffff) for x, y in r.pts]
        recs.append([r.key, attr] + pts + [r.cinf, 0])
    objs = [o[3] for o in geo.objects]
    with open(os.path.join(OUT, "expect.json"), "w") as f:
        json.dump({"records": recs, "jobs": len(w.jobs) - 1, "object_quads": objs,
                   "commands": {str(k): v for k, v in geo.st["commands"].items()}}, f)
    print(f"frame {frame.frame}: {len(w.jobs) - 1} jobs, {geo.st['records']} records, {len(recs)} quads expected"
          + (f"; memory commands after the first job: {w.late}" if w.late else ""))


def check():
    exp = json.load(open(os.path.join(OUT, "expect.json")))
    mem = {}
    for line in open(os.path.join(OUT, "writes.txt")):
        f = line.split()
        if len(f) == 2:
            mem[int(f[0], 16)] = int(f[1], 16)
    names = ("key", "attr", "p0", "p1", "p2", "p3", "w6", "w7")
    bad = 0
    recs = exp["records"]
    for n, want in enumerate(recs):
        got = [mem.get(gu.REC_BASE + gu.REC_WORDS * n + j) for j in range(gu.REC_WORDS)]
        if got != want:
            bad += 1
            if bad <= 8:
                diff = [f"{names[j]} {got[j] if got[j] is None else hex(got[j])} (expected {hex(want[j])})"
                        for j in range(8) if got[j] != want[j]]
                print(f"record {n}: " + ", ".join(diff))
    extra = mem.get(gu.REC_BASE + gu.REC_WORDS * len(recs)) is not None
    counts = [mem.get(gu.JOB_BASE + gu.JOB_WORDS * n + 30, 0) & 0x7fffffff for n in range(exp["jobs"])]
    total = sum(counts)
    starts = [mem.get(gu.JOB_BASE + gu.JOB_WORDS * n + 28) for n in range(exp["jobs"])]
    cleared = [mem.get(gu.JOB_BASE + gu.JOB_WORDS * n) for n in range(exp["jobs"])]
    at = gu.REC_BASE
    for n in range(exp["jobs"]):
        if starts[n] != at or cleared[n] != 0:
            print(f"job {n}: first record at {starts[n]}, expected {at:x}; command word {cleared[n]}")
            bad += 1
            break
        at += gu.REC_WORDS * counts[n]
    print(f"{len(recs)} records compared, {bad} differ; the jobs report {total} records"
          + ("; the engine wrote more records than expected" if extra else ""))
    return 1 if bad or extra or total != len(recs) else 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        sys.exit(check())
    generate(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else None)
