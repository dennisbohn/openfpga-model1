#!/usr/bin/env python3
"""Run the testbenches of the 3D blocks B and C (both in g3d_sortedge: the sort, the edge walk)
and D (g3d_rowfill) on the
kept MAME frames and on made-up tests, under several memory timings, and sum up.

    python tools/test_g3d.py [b] [c] [d]          (default: all three)

Needs the frame dumps of tools/hw3d_dump.py in build/hw3d/a<frame> (attract, from
build/mamerun/render/<frame>) and build/hw3d/p<frame> (race, from build/mamerun/render_play);
missing ones are made. Test directories go to build/sim/g3d/<block>/, the testbench output to
build/sim/g3d/<block>.log.

Memory timings (sim/g3d/tb_mem.sv):
  fast     answers 4 clocks after a read, one line word a clock
  random   answers after 3..20 clocks, takes a job in 70 % of the clocks, a line word every
           second clock
  sdram    one job at a time: a single read or a write 6 clocks, a line read 22 (the costs
           tools/hw3d_model.py counts with); the clocks reported are for this timing
  psram    one job at a time: a single read or a write 9 clocks, a line read 24 with a word
           every second clock (the PSRAM in synchronous burst mode, as planned)
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ATTRACT = [5312, 3800, 3000, 5000, 600, 1000]
RACE = [2800, 3400, 4000, 2400, 3600, 4200, 3900]
TIMINGS = {
    "fast": "+mode=0 +lat=4",
    "random": "+mode=0 +lat=3 +latr=17 +rdy=70 +gap=2",
    "sdram": "+mode=1",
    "psram": "+mode=1 +single=9 +wr=9 +line=24 +gap=2",
}


def frames():
    out = []
    for f in ATTRACT:
        out.append((f"a{f}", f"build/mamerun/render/{f}"))
    for f in RACE:
        out.append((f"p{f}", f"build/mamerun/render_play/{f}"))
    return out


def ensure_dump(name, src):
    d = os.path.join("build", "hw3d", name)
    if not os.path.exists(os.path.join(d, "runs.txt")):
        subprocess.run([sys.executable, "tools/hw3d_dump.py", src, d], check=True)
    return d


def gen(*args):
    subprocess.run([sys.executable, "sim/g3d/gen_g3d.py", *args], check=True, stdout=subprocess.DEVNULL)


def run(blk, runs, obj="", vflags=""):
    """Build the block's testbench (a variant `obj` with Verilator flags `vflags`, e.g. other
    parameters) and run it once per entry of `runs`; returns the output."""
    os.makedirs("build/sim/g3d", exist_ok=True)
    tag = blk + (f"_{obj}" if obj else "")
    lst = f"build/sim/g3d/runs_{tag}.txt"
    with open(lst, "w") as f:
        f.writelines(r + "\n" for r in runs)
    env = dict(os.environ, OBJ=obj, VFLAGS=vflags)
    p = subprocess.run(["sh", "tools/sim_g3d.sh", blk, lst], capture_output=True, text=True, env=env)
    log = p.stdout + p.stderr
    with open(f"build/sim/g3d/{tag}.log", "w") as f:
        f.write(log)
    if p.returncode:
        print(log[-3000:])
        raise SystemExit(f"{blk}: simulation failed")
    return log


def summarize(blk, log, item, runs):
    lines = [l for l in log.splitlines() if l.startswith(blk.upper() + " ")]
    if len(lines) != len(runs):
        print(f"{blk.upper()}: {len(runs)} runs but {len(lines)} results")
    comp = diff = 0
    for l in lines:
        m = re.search(r"(\d+) " + item + r" compared, (\d+) differ", l)
        if m:
            comp += int(m.group(1))
            diff += int(m.group(2))
    fails = [l for l in log.splitlines() if "FAIL" in l]
    print(f"{blk.upper()}: {len(lines)} runs, {comp} {item} compared, {diff} differ"
          + (f", {len(fails)} FAIL lines" if fails else ""))
    for l in lines:
        m = re.search(r"(\d+) " + item + r" compared, (\d+) differ", l)
        if not m or m.group(2) != "0":
            print("  " + l)
    for tname in ("sdram", "psram"):
        rows = [(r, l) for r, l in zip(runs, lines) if r.endswith(TIMINGS[tname]) and "/rand" not in r
                and "/inherit" not in r and "/lines" not in r and "/wild" not in r]
        if not rows:
            continue
        print(f"  clocks with the {tname} timing:")
        for r, l in rows:
            m = re.search(r"; (\d+) clocks", l)
            m2 = re.search(r"sort before it (\d+)", l)
            extra = f"   (sort before it {int(m2.group(1))})" if m2 and m2.group(1) != "0" else ""
            print(f"    {r.split()[0][5:]:32s} {int(m.group(1)) if m else -1:>9}{extra}"
                  + ("   chained" if "+chain=1" in r else ""))
    return lines


def ucode():
    subprocess.run([sys.executable, "tools/g3d_sortedge_ucode.py"], check=True, stdout=subprocess.DEVNULL)


def test_b():
    ucode()
    runs = []
    for name, src in frames():
        d = ensure_dump(name, src)
        for seed in (1, 2):
            t = f"build/sim/g3d/b/{name}_{seed}"
            gen("b", d, t, str(seed))
            for tname, targs in TIMINGS.items():
                if seed == 2 and tname == "fast":
                    continue
                runs.append(f"+dir={t} {targs}")
    for seed in range(1, 21):
        t = f"build/sim/g3d/b/inherit_{seed}"
        gen("binherit", t, str(seed))
        for tname in ("fast", "random") if seed > 3 else TIMINGS:
            runs.append(f"+dir={t} {TIMINGS[tname]}")
    log = run("b", runs)
    return summarize("b", log, "order words", runs)


def main():
    os.chdir(ROOT)
    which = sys.argv[1:] or ["b", "c", "d"]
    for blk in which:
        {"b": test_b, "c": test_c, "d": test_d}[blk]()
    return 0


def test_c():
    ucode()
    runs = []
    for name, src in frames():
        d = ensure_dump(name, src)
        t = f"build/sim/g3d/c/{name}"
        gen("c", d, t, "1")
        for tname, targs in TIMINGS.items():
            runs.append(f"+dir={t} {targs}")
        # the sort first (from the segment tables), then the edge walk on its order stream
        runs.append(f"+dir={t} +chain=1 {TIMINGS['random']}")
    for seed in range(1, 31):
        t = f"build/sim/g3d/c/rand_{seed}"
        gen("crand", t, str(seed))
        for tname in ("fast", "random") if seed > 3 else TIMINGS:
            runs.append(f"+dir={t} {TIMINGS[tname]} +pic={seed & 1}")
    # only lines (most of them cut to the scissor), only wild coordinates
    for kind, n in (("l", "lines"), ("w", "wild")):
        for seed in range(1, 11):
            t = f"build/sim/g3d/c/{n}_{seed}"
            gen("crand", t, str(100 + seed), kind)
            runs.append(f"+dir={t} {TIMINGS['random' if seed & 1 else 'fast']}")
    log = run("c", runs)
    return summarize("c", log, "span words", runs)


def test_d():
    runs = []
    worst = ["a5312", "a3800", "a1000", "p4000", "p4200", "p3900", "p3600"]
    for name, src in frames():
        d = ensure_dump(name, src)
        t = f"build/sim/g3d/d/{name}"
        gen("d", d, t, "1" if name[0] == "a" else "2")
        runs.append(f"+dir={t} +rowclk=0 {TIMINGS['fast']}")
        runs.append(f"+dir={t} +rowclk=0 {TIMINGS['random']}")
        runs.append(f"+dir={t} +rowclk=0 {TIMINGS['sdram']}")
        runs.append(f"+dir={t} +rowclk=3160 +head=4000 {TIMINGS['sdram']}")
    for seed in range(1, 11):
        t = f"build/sim/g3d/d/rand_{seed}"
        gen("drand", t, str(seed))
        runs.append(f"+dir={t} +rowclk=0 {TIMINGS['fast']}")
        runs.append(f"+dir={t} +rowclk=0 {TIMINGS['random']}")
    log = run("d", runs)
    out = summarize("d", log, "dots", runs)
    # the lists of the 0x41 pass (layer 1), made up
    runs1 = [f"+dir=build/sim/g3d/d/rand_{seed} +rowclk=0 {TIMINGS[t]}" for seed in range(1, 11)
             for t in ("fast", "random")]
    log = run("d", runs1, "layer1", "-GLAYER=1")
    summarize("d", log, "dots", runs1)
    # line buffers and head start at the display's real row period
    print("D at the real row period (3160 clocks), sdram timing: late rows by buffers and head start")
    for nbuf in (2, 4, 8, 16):
        sweep = [f"+dir=build/sim/g3d/d/{w} +rowclk=3160 +head={h} {TIMINGS['sdram']}"
                 for w in worst for h in (0, 500, 1000, 2000, 4000)]
        log = run("d", sweep, f"nbuf{nbuf}", f"-GNBUF={nbuf}")
        lines = [l for l in log.splitlines() if l.startswith("D ")]
        for w in worst:
            res = []
            for h in (0, 500, 1000, 2000, 4000):
                for l in lines:
                    if f"/{w}:" in l and f"head start {h}:" in l:
                        late = re.search(r"(\d+) rows late", l).group(1)
                        diff = re.search(r"(\d+) differ", l).group(1)
                        slack = re.search(r"least slack (-?\d+)", l).group(1)
                        res.append(f"head {h}: {late} late/{diff} wrong (slack {slack})")
            print(f"  {nbuf} buffers {w:6s} " + "; ".join(res))
    return out


if __name__ == "__main__":
    sys.exit(main())
