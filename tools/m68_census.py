#!/usr/bin/env python3
"""Which 68000 instructions the sound board's program executes, from MAME's trace.

    tools/m68_census.py [trace]      default build/mamerun/m68ref.tr (tools/mame/m68_ref.lua)

Every instruction of the trace is classified by MAME's own decoder: the opcode word is read from
the sound program (epr-14870a.7 in vr.zip, as MAME loads it) and looked up in MAME's decode
table, which names the routine that executes it (e.g. move_w_ais_dd: MOVE.W (An),Dn). Prints
the routines with how often they ran and how many different addresses ran them, and writes
build/m68u/census.txt. Needs MAME 0.289's m68000-decode.cpp and m68000-head.h in
build/m68u/mame/ (from github.com/mamedev/mame, tag mame0289, src/devices/cpu/m68000/).
"""
import collections
import os
import re
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
MAMEDIR = os.path.join(ROOT, "build", "m68u", "mame")


def sound_rom():
    """the sound CPU's region as MAME has it: epr-14870a.7 word-swapped from 0, zero above"""
    return sound_region(os.environ.get("GAME", "vr"))


def sound_region(game):
    """the sound CPU's region as MAME loads it for a game (vr, vf, swa)"""
    z = romset.open_set(os.path.join(LOCAL, "mame", "roms", game))
    # (file, the places MAME loads it to): VF's second ROM sits at 20000 and again at 80000
    # (ROM_RELOAD); Star Wars has one ROM, again at 80000
    names = {"vr": (("epr-14870a.7", (0,)),),
             "vf": (("epr-16120.7", (0,)), ("epr-16121.8", (0x20000, 0x80000))),
             "swa": (("epr-16470.7", (0, 0x80000)),)}[game]
    rom = bytearray(0xc0000)
    for n, bases in names:
        d = z.read(n)
        for base in bases:
            rom[base:base + len(d):2] = d[1::2]
            rom[base + 1:base + len(d):2] = d[0::2]
    return rom


def decode_table():
    """opcode -> MAME's handler name"""
    names = re.findall(r"void (\w+)_df\(\);", open(os.path.join(MAMEDIR, "m68000-head.h")).read())
    entries = re.findall(r"\{ 0x([0-9a-f]+), 0x([0-9a-f]+),\s+(\d+) \}",
                         open(os.path.join(MAMEDIR, "m68000-decode.cpp")).read())
    table = [None] * 0x10000
    for v, m, s in entries:
        v, m, s = int(v, 16), int(m, 16), int(s)
        c = 0
        while True:
            if table[v | c] is None:
                table[v | c] = names[s]
            c = ((c | m) + 1) & ~m & 0xffff
            if c == 0:
                break
    return table


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build", "mamerun" if os.environ.get("GAME", "vr") == "vr" else "mamerun_" + os.environ["GAME"], "m68ref.tr")
    rom = sound_rom()
    table = decode_table()
    dyn = collections.Counter()
    pcs = collections.defaultdict(set)
    n = 0
    irq = 0
    with open(path, errors="replace") as f:
        for line in f:
            if line[0] in "RW":
                continue
            if "interrupted" in line:
                irq += 1
                continue
            parts = line.split(None, 5)
            if len(parts) < 5 or not parts[4].endswith(":"):
                continue
            pc = int(parts[4][:-1], 16)
            op = (rom[pc] << 8) | rom[pc + 1] if pc + 1 < len(rom) else 0
            h = table[op] or "illegal"
            dyn[h] += 1
            pcs[h].add(pc)
            n += 1
    out = os.path.join(ROOT, "build", "m68u", "census.txt")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        f.write(f"{n} instructions, {irq} interrupts, {len(dyn)} routines\n")
        for h, c in sorted(dyn.items(), key=lambda x: -x[1]):
            f.write(f"{c:12d} {100.0 * c / n:7.3f}% {len(pcs[h]):5d}  {h}\n")
    print(open(out).read())


if __name__ == "__main__":
    main()
