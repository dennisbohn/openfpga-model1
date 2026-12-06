#!/usr/bin/env python3
"""Which V60 instructions of MAME traces would stop v60u in its trap (E_TRAP: no microprogram)?

    python tools/v60_trapscan.py <game image> <trace> [<trace> ...]

The traces are MAME debugger traces with loops folded (build/research_vr/run6.sh: a part of a game - a test page,
say - driven by a key plan); the opcode bytes come from the game image (build/image/<game>.img: ROM code only,
code in RAM is counted and not checked).

Checked: the first byte through the opcode table; the second byte's sub-opcode for 58/5A (strings), 59 (decimal),
5B (bit strings), 5C (float), 5D (bit fields), 5F (conversions); and two forms the microprogram itself branches
to the trap for, read from MAME's text: a double-length multiply or divide into memory, and ROTC to the right by
more places than the operand has bits (with a microprogram from before 2026-12-04: any ROTC to the right).
NOT checked: addressing modes, STPR's forms, MOV.D in format II (the lockstep run finds those: tools/sim_v60sys.sh
on a reference of tools/mame/v60_ref.lua).

All test-menu pages of the five games: build/research_vr/trace_pages.py (2026-12-04: clean with ROTC built).
History: v60u stopped at MOV.D after a race (2026-11-15, build/v60_trap_check.py - this tool's first form) and at
ROTC to the right in Wing War's memory test (2026-12-04, `rotc.h #FF, R5` at 015446: the user's "hung RAM test").
"""
import collections
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import v60u_ucode as vu  # noqa: E402

a = vu.program()
tab = vu.opcode_table(a)
TRAP = a.labels["E_TRAP"]
SUB = {0x58: "TAB_STR", 0x5A: "TAB_STR", 0x59: "TAB_DC", 0x5B: "TAB_BS", 0x5C: "TAB_FP", 0x5D: "TAB_BF",
       0x5F: "TAB_FP5F"}


def sub_ok(table, k):
    base = a.labels[table]
    fl, _ = a.words.get(base + k, (None, None))
    if fl is None:
        return False
    return fl.get("addr") != "E_TRAP" and a.labels.get(fl.get("addr"), None) != TRAP


def form_trap(text):
    """a form the microprogram does not build, by MAME's text (None: fine or not known)"""
    m = text.split(None, 1)
    mn, ops = m[0], (m[1] if len(m) > 1 else "")
    last = ops.split(",")[-1].strip()
    if mn.startswith(("mulx", "mulux", "divx", "divux")) and not re.fullmatch(r"R\d+|AP|FP|SP", last):
        return "a double-length result into memory"
    if mn.startswith("rotc"):
        # to the right: built since 2026-12-04 (E_ROTC_R) for as many places as the operand has bits; a count in
        # a register cannot be judged from the text
        built = "E_ROTC_R" in a.labels
        c = re.match(r"#([0-9A-Fa-f]+),", ops)
        if not c:
            return None if built else "ROTC with a count that is not a constant (to the right is not built)"
        v = int(c.group(1), 16)
        if v & 0x80 and not built:
            return "ROTC to the right"
        if v & 0x80 and 256 - v > {"b": 8, "h": 16, "w": 32}[mn[-1]]:
            return "ROTC to the right by more places than the operand has bits"
    return None


def main():
    img = open(sys.argv[1], "rb").read()
    line_re = re.compile(r"^\s*([0-9A-Fa-f]{6,8}):\s+(\S+)\s*(.*)$")
    seen = collections.Counter()
    text = {}
    for path in sys.argv[2:]:
        with open(path, errors="replace") as f:
            for line in f:
                m = line_re.match(line)
                if m:
                    pc = int(m.group(1), 16)
                    seen[pc] += 1
                    text.setdefault(pc, (m.group(2) + " " + m.group(3)).strip())
    bad = []
    ram = 0
    for pc, n in seen.items():
        if 0x400000 <= pc < 0xFC0000:        # code in RAM: not in the image as executed
            ram += 1
            continue
        op = img[pc]
        why = None
        if (tab[op] & 0x7FF) == TRAP:
            why = "opcode %02x" % op
        elif op in SUB and not sub_ok(SUB[op], img[pc + 1] & 0x1F):
            why = "opcode %02x sub %02x" % (op, img[pc + 1] & 0x1F)
        else:
            why = form_trap(text[pc])
        if why:
            bad.append((pc, n, why, text[pc]))
    mn = collections.Counter(text[pc].split()[0] for pc in seen)
    print("%d traces: %d distinct instruction addresses, %d in RAM (not checked), %d mnemonics"
          % (len(sys.argv) - 2, len(seen), ram, len(mn)))
    if "-v" in os.environ.get("TRAPSCAN", ""):
        print("  " + " ".join(sorted(mn)))
    if bad:
        print("TRAP in v60u:")
        for pc, n, why, t in sorted(bad):
            print("  %06x (%dx in the folded trace) %s: %s" % (pc, n, why, t))
        return 1
    print("no instruction of the traces leads v60u into its trap (by opcode and form; addressing modes not checked)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
