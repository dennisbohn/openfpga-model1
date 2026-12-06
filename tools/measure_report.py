#!/usr/bin/env python3
"""Print what tools/measure.sh measured: ALMs, registers, M10K, DSP and Fmax of a block.

    tools/measure_report.py <block>        one block, with its entities
    tools/measure_report.py --all          one line per built block

The numbers are read from the fitter and timing reports in build/measure/<block>/output_files.
Fmax is the slow 1100 mV 85 C model, the corner the Pocket's builds are judged by.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = os.path.join(ROOT, "build", "measure")


def read(path):
    with open(path, errors="replace") as f:
        return f.read()


def summary(blk):
    out = os.path.join(BASE, blk, "output_files")
    fit = read(os.path.join(out, blk + ".fit.summary"))

    def grab(pattern):
        m = re.search(pattern, fit)
        return m.group(1).replace(",", "") if m else "?"

    res = {
        "alm": grab(r"Logic utilization \(in ALMs\) : ([\d,]+)"),
        "reg": grab(r"Total registers : ([\d,]+)"),
        "bits": grab(r"Total block memory bits : ([\d,]+)"),
        "m10k": grab(r"Total RAM Blocks : ([\d,]+)"),
        "dsp": grab(r"Total DSP Blocks : ([\d,]+)"),
    }
    sta = read(os.path.join(out, blk + ".sta.rpt"))
    fmax = []
    m = re.search(r"; Slow 1100mV 85C Model Fmax Summary\s*;\n\+[-+]+\+\n;[^\n]*\n\+[-+]+\+\n(.*?)\n\+[-+]+\+", sta, re.S)
    if m:
        for line in m.group(1).splitlines():
            cols = [c.strip() for c in line.strip(";").split(";")]
            if len(cols) >= 3:
                fmax.append((cols[2], cols[0]))
    res["fmax"] = fmax
    return res


def entities(blk):
    """Rows of 'Fitter Resource Utilization by Entity': name, ALMs needed, M10K, DSP."""
    rpt = read(os.path.join(BASE, blk, "output_files", blk + ".fit.rpt"))
    m = re.search(r"; Fitter Resource Utilization by Entity\s*;\n\+[-+]+\+\n(;[^\n]*)\n\+[-+]+\+\n(.*?)\n\+[-+]+\+", rpt, re.S)
    if not m:
        return []
    head = [c.strip() for c in m.group(1).strip(";").split(";")]
    idx = {name: i for i, name in enumerate(head)}
    rows = []
    for line in m.group(2).splitlines():
        cols = line.strip(";").split(";")
        if len(cols) < len(head):
            continue
        name = cols[0].rstrip()
        depth = (len(name) - len(name.lstrip())) // 3
        alm = cols[idx["ALMs needed [=A-B+C]"]].split("(")[0].strip()
        rows.append((depth, name.strip().lstrip("|"), alm,
                     cols[idx["M10Ks"]].strip(), cols[idx["DSP Blocks"]].strip()))
    return rows


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    if sys.argv[1] == "--all":
        print(f"{'block':18s} {'ALM':>7s} {'reg':>7s} {'M10K':>5s} {'DSP':>4s}  Fmax (slow 85C)")
        for blk in sorted(os.listdir(BASE)):
            try:
                s = summary(blk)
            except OSError:
                print(f"{blk:18s} (not built)")
                continue
            fm = ", ".join(f"{c} {f}" for c, f in s["fmax"])
            print(f"{blk:18s} {s['alm']:>7s} {s['reg']:>7s} {s['m10k']:>5s} {s['dsp']:>4s}  {fm}")
        return 0
    blk = sys.argv[1]
    s = summary(blk)
    fm = ", ".join(f"{c} {f}" for c, f in s["fmax"])
    print(f"{blk}: {s['alm']} ALM, {s['reg']} registers, {s['m10k']} M10K ({s['bits']} bits), {s['dsp']} DSP; Fmax {fm}")
    depth_max = int(sys.argv[2]) if len(sys.argv) > 2 else 2
    for depth, name, alm, m10k, dsp in entities(blk):
        if depth <= depth_max:
            print(f"  {'  ' * depth}{name:40s} {alm:>9s} ALM {m10k:>4s} M10K {dsp:>3s} DSP")
    return 0


if __name__ == "__main__":
    sys.exit(main())
