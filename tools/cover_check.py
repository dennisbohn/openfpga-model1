#!/usr/bin/env python3
"""Which instructions of a coverage run (tools/mame/cover.lua: the program bytes a game's CPUs
read while MAME plays it) our small CPUs have no microprogram for.

    GAME=vf python tools/cover_check.py        reads build/mamerun_vf/cover_v60.txt, cover_m68.txt

V60: the run notes the address of every instruction fetched; each one's opcode (and the
sub-opcode of the 58/5A/5B/5C/5D/5F groups) is looked up in v60u's tables. Addressing modes
that v60u does not build are not checked.

68000: MAME's program counter runs ahead of the instruction, so the words at it and up to two
before it are classified with MAME's decode table; routine names of kinds m68u does not build
are listed with the addresses (an operand word that looks like such an opcode shows up too).
"""
import collections
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import v60_census as vc  # noqa: E402
import v60u_ucode as vu  # noqa: E402

GAME = os.environ.get("GAME", "vr")
RUN = os.path.join(ROOT, "build", "mamerun" if GAME == "vr" else "mamerun_" + GAME)
SUB = {0x58: "TAB_STR", 0x5A: "TAB_STR", 0x5B: "TAB_BS", 0x5C: "TAB_FP", 0x5D: "TAB_BF", 0x5F: "TAB_FP5F"}


def pcs(name):
    """the distinct program counters of the run's instruction fetches"""
    return sorted({int(line.split()[0], 16) for line in open(os.path.join(RUN, name)) if line.strip()})


def v60():
    a = vu.program()
    tab = vu.opcode_table(a)
    trap = a.labels["E_TRAP"]

    def built(op, sub):
        if (tab[op] & 0x7FF) == trap:
            return False
        if op in SUB:
            f, _ = a.words.get(a.labels[SUB[op]] + (sub & 0x1F), (None, None))
            return f is not None and f.get("addr") != "E_TRAP"
        return True

    ops, tables = vc.load_tables()
    mem = vc.Mem(os.path.join(LOCAL, "mame", "roms", GAME))
    t = pcs("cover_v60.txt")
    bad = collections.OrderedDict()
    n = 0
    for adr in t:
        try:
            i = vc.decode(mem, ops, tables, adr)
        except Exception:
            i = None
        n += 1
        op = mem.r8(adr)
        if not built(op, mem.r8(adr + 1)):
            bad.setdefault((op, mem.r8(adr + 1) & 0x1F if op in SUB else -1, i.mnem if i else "?"), []).append(adr)
    print(f"V60: {n} distinct instruction addresses")
    if not bad:
        print("  no instruction without microprogram (by opcode)")
    for (op, sub, mnem), adrs in bad.items():
        print(f"  {mnem:10s} opcode {op:02X}" + (f" sub {sub:02X}" if sub >= 0 else "") +
              f": {len(adrs)} places, e.g. " + " ".join(f"{x:06X}" for x in adrs[:6]))


def m68():
    import m68_census as mc
    os.environ.setdefault("GAME", GAME)
    rom = mc.sound_region(GAME)
    names = mc.decode_table()
    not_built = ("movem", "mulu", "muls", "divu", "divs", "movep", "abcd", "sbcd", "nbcd", "cmpm", "chk", "tas",
                 "trap", "illegal", "link", "unlk", "reset", "stop", "rtr", "linea", "linef", "usp")
    built_now = ("movem_l_listp_pais", "movem_l_aips_list", "mulu_w_ds_dd", "mulu_w_imm16_dd")
    hits = collections.OrderedDict()
    words = pcs("cover_m68.txt")
    for pc in words:
        for adr in (pc - 4, pc - 2, pc):          # MAME's PC runs ahead of the instruction
            if adr < 0:
                continue
            op = rom[adr] << 8 | rom[adr + 1]
            nm = names[op]
            if nm and any(k in nm for k in not_built) and nm not in built_now and adr not in hits.setdefault(nm, []):
                hits[nm].append(adr)
    hits = collections.OrderedDict((k, v) for k, v in hits.items() if v)
    print(f"68000: {len(words)} distinct program counters (the opcode is looked for up to two words before each)")
    if not hits:
        print("  no word that decodes to an instruction m68u does not build")
    for nm, adrs in hits.items():
        print(f"  {nm:24s} {len(adrs)} places, e.g. " + " ".join(f"{x:06X}" for x in adrs[:6]))


if __name__ == "__main__":
    v60()
    try:
        m68()
    except Exception as e:                          # MAME's decode table is not there, or its API differs
        print("68000: not checked:", repr(e))
