#!/usr/bin/env python3
"""The test of the float engine: one real display list of Virtua Racing, as jobs for the
microprogram of tools/fpe_ucode.py, and the quads the reference model computes from it.

    sim/fpe/gen_test.py vr.zip build/mamerun/dlist_5312.bin      writes build/sim/fpe/
    sim/fpe/gen_test.py --check                                    compares the simulation's output

A job is 25 words: 1, the 12 words of the matrix, screen centre x y, zoom x y, view shift x y,
the light direction x y z, then the object's polygon address, size and colour address. A zero
word ends the list. A quad is 12 words: the pixel x y of its four points, its depth, its
brightness (0..63), its colour address, the moire flag.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import geo_ref as gr  # noqa: E402
import fpe_ucode as fu  # noqa: E402

OUT = os.path.join(ROOT, "build", "sim", "fpe")


def generate(zpath, dlpath):
    rom = gr.PolyRom(zpath)
    best = None
    for which in (0, 1):
        geo = gr.Geo(rom, engine=True, recip=fu.RECIP)
        jobs = []

        def on_object(v, tex, poly, size):
            if tex == 0xffffffff or size >= 0x1000000 or poly & 0x800000:
                return
            jobs.append([1] + [gr.bits(x) for x in v.t]
                        + [gr.bits(x) for x in (v.xc, v.yc, v.zoomx, v.zoomy, v.viewx, v.viewy)]
                        + [gr.bits(x) for x in v.light] + [poly & 0x7fffff, size, tex])

        gr.walk(gr.DList(dlpath, which), geo, on_object)
        if best is None or geo.stat["records"] > best[0].stat["records"]:
            best = (geo, jobs, which)
    geo, jobs, which = best

    os.makedirs(OUT, exist_ok=True)
    rom_path = os.path.join(OUT, "rom.mem")
    if not os.path.exists(rom_path):
        with open(rom_path, "w") as f:
            f.write("\n".join(f"{w:08x}" for w in rom.w))
            f.write("\n")
    ram = [0] * 0x10000
    pos = fu.JOB_BASE & 0xffff
    for job in jobs:
        assert len(job) == fu.JOB_WORDS
        ram[pos:pos + len(job)] = [w & 0xffffffff for w in job]
        pos += len(job)
    assert pos < (fu.LP_BASE & 0xffff)
    lp = fu.LP_BASE & 0xffff
    for mode in range(16):
        a, d, s, p = geo.v.lp.get(mode, (0.0, 0.0, 0.0, 0))
        ram[lp + 4 * mode:lp + 4 * mode + 4] = [gr.bits(a), gr.bits(d), gr.bits(s), p]
    with open(os.path.join(OUT, "ram.mem"), "w") as f:
        f.write("\n".join(f"{w:08x}" for w in ram))
        f.write("\n")
    with open(os.path.join(OUT, "expect.txt"), "w") as f:
        for pts, z, lum, tex, moire in geo.quads:
            w = []
            for p in pts:
                w += [p[3] & 0xffffffff, p[4] & 0xffffffff]
            w += [gr.bits(z), lum, tex & 0xffffffff, moire]
            f.write(" ".join(f"{x:08x}" for x in w) + "\n")
    print(f"list {which}: {len(jobs)} jobs, {geo.stat['records']} records, {len(geo.quads)} quads expected")


def check():
    exp = [line.split() for line in open(os.path.join(OUT, "expect.txt"))]
    out = [line.strip() for line in open(os.path.join(OUT, "out.mem")) if not line.startswith("//")]
    base = fu.OUT_BASE & 0xffff
    bad = 0
    names = ("x0", "y0", "x1", "y1", "x2", "y2", "x3", "y3", "depth", "brightness", "colour", "moire")
    for n, quad in enumerate(exp):
        got = out[base + n * fu.QUAD_WORDS:base + (n + 1) * fu.QUAD_WORDS]
        if got != quad:
            bad += 1
            if bad <= 5:
                diff = [f"{names[k]} {got[k]} (expected {quad[k]})" for k in range(12) if got[k] != quad[k]]
                print(f"quad {n}: " + ", ".join(diff))
    extra = out[base + len(exp) * fu.QUAD_WORDS]
    print(f"{len(exp)} quads compared, {bad} differ" + ("" if int(extra, 16) == 0 else "; the engine wrote more quads than expected"))
    return 1 if bad else 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--check":
        sys.exit(check())
    generate(sys.argv[1], sys.argv[2])
