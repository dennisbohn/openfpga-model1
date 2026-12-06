#!/usr/bin/env python3
"""Prepare MAME's V60 reference (tools/mame/v60_ref.lua) for the testbench sim/v60sys.

    tools/v60_ref_prep.py [vr.zip]      reads build/mamerun/v60ref*, writes build/v60ref/

  ref.txt      one record per line, "kind a b c" in hex:
                 0 pc checksum psw    an instruction about to execute, with the registers' checksum
                                      and the PSW before it; c's high half: how many device bytes
                                      the instruction before it read (see reads.txt)
                 1 vector 0 0         an interrupt, taken before the next instruction
  reads.txt    one line per byte read from a device, in order: "space address value"
                 (space 0 the program space, 1 the I/O space)
  text.txt     the instructions as MAME disassembles them, line k for the k-th record of ref.txt
  region.bin   the "maincpu" ROM region, 32 MB, as MAME loads it (from vr.zip)
  init.txt     the stack pointer MAME starts with (it does not initialise it)

MAME retries an instruction that reads the empty TGP FIFO ("stall"): the trace shows it once
per attempt, with unchanged registers. Only the last attempt is kept, with its reads; an
attempt that an interrupt cuts off is dropped (the program comes back to it).
"""
import os
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
GAME = os.environ.get("GAME", "vr")          # GAME=vf: build/mamerun_vf -> build/v60ref_vf
SRC = os.path.join(ROOT, "build", "mamerun" if GAME == "vr" else "mamerun_" + GAME)
OUT = os.path.join(ROOT, "build", os.environ.get("REFNAME") or ("v60ref" if GAME == "vr" else "v60ref_" + GAME))


def region_of(game, zpath):
    """the V60's ROM region of any game, from its description (games/<game>/roms.json)"""
    import json
    import zlib
    import gamefile
    desc = json.load(open(os.path.join(ROOT, "games", game, "roms.json")))
    z = romset.open_set(zpath)
    by_crc = {}
    for n in z.namelist():
        d = z.read(n)
        by_crc[zlib.crc32(d)] = d
    desc["fills"] = []
    img, missing, _ = gamefile.load(gamefile.pack(desc), by_crc, {}, 0x2c00000)
    assert not missing, missing
    return img[:0x2000000]


def region(zpath):
    z = romset.open_set(zpath)
    names = {n.lower(): n for n in z.namelist()}
    d = bytearray(b"\xff" * 0x2000000)

    def put(name, off, step=1):
        data = z.read(names[name])
        d[off:off + len(data) * step:step] = data

    put("epr-14882.14", 0x200000, 2)
    put("epr-14883.15", 0x200001, 2)
    put("epr-14878a.4", 0xfc0000)
    put("epr-14879a.5", 0xfe0000)
    for k, (even, odd) in enumerate((("mpr-14880.6", "mpr-14881.7"), ("mpr-14884.8", "mpr-14885.9"),
                                     ("mpr-14886.10", "mpr-14887.11"), ("mpr-14888.12", "mpr-14889.13"))):
        put(even, 0x1000000 + k * 0x100000, 2)
        put(odd, 0x1000001 + k * 0x100000, 2)
    return d


def main():
    os.makedirs(OUT, exist_ok=True)
    zpath = sys.argv[1] if len(sys.argv) > 1 else os.path.join(LOCAL, "mame", "roms", GAME)
    with open(os.path.join(OUT, "region.bin"), "wb") as f:
        f.write(region(zpath) if GAME == "vr" else region_of(GAME, zpath))
    init = dict(line.split() for line in open(os.path.join(SRC, "v60ref_init.txt")))
    with open(os.path.join(OUT, "init.txt"), "w") as f:
        f.write(f"{int(init['SP'], 16):x}\n")

    ref = open(os.path.join(OUT, "ref.txt"), "w")
    rd = open(os.path.join(OUT, "reads.txt"), "w")
    txt = open(os.path.join(OUT, "text.txt"), "w")
    n_ins = n_irq = n_stall = n_bytes = 0
    pending = None                      # [pc, sum, psw, text, the reads of its last attempt]
    carry = [0]                         # device bytes of the instruction emitted last

    def emit(p):
        nonlocal n_ins, n_bytes
        pc, s, psw, text, mine = p
        ref.write(f"0 {pc:x} {s:x} {psw | carry[0] << 32:x}\n")
        txt.write(text + "\n")
        nb = 0
        for sp, a, d, m in mine:
            if m & 0x00ff:
                rd.write(f"{sp} {a:x} {d & 0xff:x}\n")
                nb += 1
            if m & 0xff00:
                rd.write(f"{sp} {a + 1:x} {d >> 8:x}\n")
                nb += 1
        carry[0] = nb
        n_bytes += nb
        n_ins += 1

    with open(os.path.join(SRC, "v60ref.tr"), errors="replace") as f:
        for line in f:
            if line.startswith("R "):
                _, sp, a, d, m = line.split()
                if pending:
                    pending[4].append((1 if sp == "I" else 0, int(a, 16), int(d, 16), int(m, 16)))
            elif len(line) > 26 and line[8] == " " and line[17] == " ":
                s = int(line[0:8], 16)
                psw = int(line[9:17], 16)
                colon = line.index(":", 18)
                pc = int(line[18:colon], 16)
                text = line[18:].rstrip()
                if pending and pending[0] == pc and pending[1] == s and pending[2] == psw:
                    pending[4] = []     # the same instruction again, nothing changed: a retry
                    n_stall += 1
                    continue
                if pending:
                    emit(pending)
                pending = [pc, s, psw, text, []]
            elif "interrupted at" in line:
                at = int(line.split("interrupted at")[1].split(",")[0], 16)
                vec = int(line.split("IRQ")[1].split(")")[0])
                # an instruction that waited for the coprocessor's FIFO and was interrupted instead
                # is gone; but a loop of one instruction (dbr to itself: Star Wars' delay loops)
                # is interrupted at its own address too, after it has run
                if pending and (pending[0] & 0xffffff) == (at & 0xffffff) and                         any((r[1] & 0xfe0000) == 0xd80000 for r in pending[4]):
                    n_stall += 1        # it did not get its data: gone
                elif pending:
                    emit(pending)
                pending = None
                ref.write(f"1 {vec:x} 0 0\n")
                txt.write(f"interrupt {vec}\n")
                n_irq += 1
    if pending:
        emit(pending)
    print(f"{n_ins} instructions, {n_irq} interrupts, {n_stall} retried attempts left out, "
          f"{n_bytes} device bytes; {OUT}")


if __name__ == "__main__":
    main()
