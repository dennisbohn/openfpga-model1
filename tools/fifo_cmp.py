#!/usr/bin/env python3
"""Compare what the V60 takes from the coprocessor's result FIFO in the system simulation
(build/sim/m1sys/pops.txt, written by sim/m1sys/tb_m1sys.sv) with what MAME's V60 got in the
same order (the reads of D80000 in build/v60ref/reads.txt).

    tools/fifo_cmp.py

The two runs send the same commands as long as the game does the same, so the results must be
the same words in the same order; the first difference is printed with its neighbours.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def mame_words(limit):
    out = []
    cur = {}
    with open(os.path.join(ROOT, "build", os.environ.get("REFNAME", "v60ref"), "reads.txt")) as f:
        for line in f:
            sp, a, v = line.split()
            a = int(a, 16)
            if (a & 0xfe0000) != 0xd80000:
                continue
            k = a & 3
            if k == 0 and cur:
                out.append(cur)
                cur = {}
                if len(out) >= limit:
                    return out
            cur[k] = int(v, 16)
    if cur:
        out.append(cur)
    return out


def sim_words():
    out = []
    cur = None
    with open(os.path.join(ROOT, "build", "sim", "m1sys", "pops.txt")) as f:
        for line in f:
            h, v = line.split()
            if h == "0":
                if cur is not None:
                    out.append(cur)
                cur = {0: int(v, 16) & 0xff, 1: int(v, 16) >> 8}
            elif cur is not None:
                cur[2] = int(v, 16) & 0xff
                cur[3] = int(v, 16) >> 8
    if cur is not None:
        out.append(cur)
    return out


def show(w):
    return "".join(f"{w[k]:02x}" if k in w else "--" for k in (3, 2, 1, 0))


def main():
    sim = sim_words()
    ref = mame_words(len(sim) + 4)
    n = min(len(sim), len(ref))
    for i in range(n):
        if any(sim[i].get(k) != ref[i].get(k) for k in ref[i]):
            print(f"result {i} differs: simulation {show(sim[i])}, MAME {show(ref[i])}")
            for j in range(max(0, i - 3), min(n, i + 4)):
                print(f"  {j:6d}  simulation {show(sim[j])}  MAME {show(ref[j])}")
            return 1
    print(f"{n} results equal (simulation took {len(sim)}, MAME's reference has at least {len(ref)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
