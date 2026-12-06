#!/usr/bin/env python3
"""Prepare MAME's reference of the sound CPU (tools/mame/m68_ref.lua) for sim/m68u/tb_m68u.sv.

    tools/m68_ref_prep.py      reads build/mamerun/m68ref.tr, writes build/m68ref/

  ref.bin    24 bytes per instruction, big-endian:
               byte 0       1 if MAME takes an interrupt after this instruction
               byte 1       the number of device accesses the instruction makes (dev.txt)
               bytes 2-3    the status register before it
               bytes 4-5    MAME's cycles from its start to the start of the next instruction
                            (with the interrupt's, if one follows)
               byte 6       the interrupt's level (if one follows)
               byte 7       0
               bytes 8-11   MAME's cycle count at its start
               bytes 12-15  its address
               bytes 16-19  sumD: the sum of Dk * (2k + 3) over k = 0..7, 32 bits
               bytes 20-23  sumA: the same over A0..A7 (A7 the active stack pointer)
             The registers and the status register are those before the instruction.
  dev.txt    one line per device access, in order: "R|W address data mask" (the 16-bit bus:
             the address is even, the mask tells the bytes; a byte write has its byte in both
             halves, as the 68000 drives it)
  text.txt   MAME's disassembly, line k for instruction k
  rom.bin    the sound CPU's region as MAME loads it (epr-14870a.7 from vr.zip, 0xC0000 bytes)
"""
import os
import struct
import zipfile
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAME = os.environ.get("GAME", "vr")          # GAME=vf: build/mamerun_vf -> build/m68ref_vf
SRC = os.path.join(ROOT, "build", "mamerun" if GAME == "vr" else "mamerun_" + GAME, "m68ref.tr")
OUT = os.path.join(ROOT, "build", "m68ref" if GAME == "vr" else "m68ref_" + GAME)


def rom():
    from m68_census import sound_region
    return sound_region(GAME)


def main():
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "rom.bin"), "wb") as f:
        f.write(rom())
    fref = open(os.path.join(OUT, "ref.bin"), "wb")
    fdev = open(os.path.join(OUT, "dev.txt"), "w")
    ftxt = open(os.path.join(OUT, "text.txt"), "w")
    n_ins = n_irq = n_dev = 0
    pend = None        # [nacc, sr, cycles, pc, sumd, suma]: the instruction whose end is not known
    irq = 0            # the level of an interrupt taken after it

    def flush(next_cycles):
        nonlocal pend, irq
        nacc, sr, cyc, pc, sd, sa = pend
        length = next_cycles - cyc
        assert 0 < length < 65536, (pend, next_cycles)
        fref.write(struct.pack(">BBHHBBIIII", 1 if irq else 0, nacc, sr, length, irq, 0,
                               cyc & 0xffffffff, pc, sd, sa))
        pend = None
        irq = 0

    with open(SRC, errors="replace") as f:
        for line in f:
            c = line[0]
            if c == "R" or c == "W":
                _, a, d, m, _ = line.split()
                fdev.write(f"{c} {a} {d} {m}\n")
                pend[0] += 1
                n_dev += 1
            elif "interrupted at" in line:
                irq = int(line.split("IRQ")[1].split(")")[0])
                n_irq += 1
            elif len(line) > 30 and line[8] == " " and line[17] == " ":
                p = line.split(None, 5)
                sd, sa, sr, cyc = int(p[0], 16), int(p[1], 16), int(p[2], 16), int(p[3], 16)
                pc = int(p[4].rstrip(":"), 16)
                if pend is not None:
                    flush(cyc)
                pend = [0, sr, cyc, pc, sd, sa]
                ftxt.write(line[18:].rstrip() + "\n")
                n_ins += 1
    # the last instruction's length is not known: it is left out
    print(f"{n_ins - 1} instructions, {n_irq} interrupts, {n_dev} device accesses; {OUT}")


if __name__ == "__main__":
    main()
