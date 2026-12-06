#!/usr/bin/env python3
"""Dynamic census of the V60: which instructions a MAME trace actually executed, how often,
and what v60u would spend on them.

    TR_NOLOOP=1 TR_FROM=2400 TR_TO=2700 sh tools/mame_run.sh tools/mame/trace_window.lua \
        -debug -debugger none
    tools/v60_dyn.py vr.zip build/mamerun/v60.tr [frames]

Every traced address is decoded once from the ROM image (tools/v60_census.py, formats from
MAME's disassembler) and weighted with its count. Addresses outside the program ROM (code
that runs from RAM) are counted and left out of the mix. The cost per instruction is the
estimate of v60_census.insn_cost, not a measurement.
"""
import collections
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import v60_census as vc  # noqa: E402

# what tools/v60u_ucode.py implements today
DONE_OPS = {"mov", "add", "sub", "and", "or", "xor", "cmp", "bsr", "jsr", "rsr", "nop", "br",
            "bv", "bnv", "bl", "bnl", "be", "bne", "bnh", "bh", "bn", "bp", "blt", "bge", "ble", "bgt"}
DONE_AMS = {"Rn(flag byte)", "Rn", "[Rn]", "[Rn+]", "[-Rn]", "disp8[Rn]", "disp16[Rn]", "disp32[Rn]",
            "disp8[PC]", "disp16[PC]", "disp32[PC]", "addr", "#quick", "#imm8", "#imm16", "#imm32"}


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    ops, tables = vc.load_tables()
    mem = vc.Mem(sys.argv[1])
    frames = float(sys.argv[3]) if len(sys.argv) > 3 else 0
    counts = collections.Counter()
    irqs = 0
    with open(sys.argv[2], errors="replace") as f:
        for line in f:
            if len(line) > 8 and line[6] == ":":
                counts[line[:6]] += 1
            elif "interrupted" in line:
                irqs += 1
    total = sum(counts.values())
    print(f"{total} instructions traced at {len(counts)} addresses, {irqs} interrupts")
    if frames:
        print(f"  {total / frames:.0f} per frame, {total / frames * 57.52 / 1e6:.2f} million a second")

    by_base = collections.Counter()
    by_am = collections.Counter()
    by_fmt = collections.Counter()
    cost = covered = in_rom = 0
    cost_by = collections.Counter()
    for a, n in counts.items():
        pc = int(a, 16)
        if not mem.is_rom(pc):
            continue
        i = vc.decode(mem, ops, tables, pc)
        if i.bad:
            continue
        in_rom += n
        base = i.mnem.split(".")[0]
        by_base[base] += n
        by_fmt[i.fmt] += n
        for nm, _, _ in i.ams:
            by_am[nm] += n
        c = vc.insn_cost(i)
        cost += c * n
        cost_by[base] += c * n
        if base in DONE_OPS and all(nm in DONE_AMS for nm, _, _ in i.ams):
            covered += n
    print(f"  {100 * in_rom / total:.1f} % run from the program ROM, the rest from RAM")
    print(f"  {100 * covered / in_rom:.1f} % are instructions the first v60u microprogram already has")
    print("\nformats: " + ", ".join(f"{k} {100 * v / in_rom:.1f} %" for k, v in by_fmt.most_common()))
    print("\ninstructions executed (share, and share of the estimated clocks):")
    acc = 0
    for k, v in by_base.most_common(40):
        acc += v
        print(f"  {k:8s} {100 * v / in_rom:5.1f} %  (sum {100 * acc / in_rom:5.1f} %)   clocks {100 * cost_by[k] / cost:5.1f} %")
    print(f"  {len(by_base)} different instructions in all:")
    print("  " + " ".join(k for k, _ in by_base.most_common()[40:]))
    nam = sum(by_am.values())
    print("\naddressing modes of the operands:")
    for k, v in by_am.most_common(18):
        print(f"  {k:22s} {100 * v / nam:5.1f} %")
    mean = cost / in_rom
    print(f"\nv60u estimate with this mix: {mean:.1f} clocks per instruction, "
          f"{74.25 / mean:.1f} million a second at 74.25 MHz")
    return 0


if __name__ == "__main__":
    sys.exit(main())
