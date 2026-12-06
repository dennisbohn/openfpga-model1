#!/usr/bin/env python3
"""Static census of the V60 code in a Model 1 ROM set: which instructions and addressing
modes the program contains, and what the v60u microprogram would spend on them.

    tools/v60_census.py vr.zip [--list]

The instruction formats are read from MAME's disassembler (ref/mame-src, v60d.cpp), so this
script carries no opcode table of its own. Code is found by following the flow from the reset
address (branches, calls, jump tables that lie in ROM, the interrupt vectors once the program
loads SBR with a constant). What is only reached through a register or runs from RAM is missed,
and a static count says how often an instruction is WRITTEN, not how often it runs: the
dynamic figures need a MAME trace.
"""
import collections
import os
import re
import struct
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
V60D = os.path.join(LOCAL, "ref", "mame-src", "src", "devices", "cpu", "v60", "v60d.cpp")


# ---------------------------------------------------------------- MAME's tables
def load_tables():
    src = open(V60D, encoding="utf-8", errors="replace").read()
    ops = {}
    for m in re.finditer(r"^DEFINE_(EASY_OPCODE|EASY_OPCODE_EX|TRIPLE_OPCODE|DOUBLE_OPCODE|FPU_OPCODE)\(([^)]*)\)",
                         src, re.M):
        kind = m.group(1)
        a = [x.strip().strip('"') for x in m.group(2).split(",")]
        if kind.startswith("EASY"):
            ops[a[0]] = (a[1], a[2], int(a[3], 0), int(a[4], 0))
        elif kind == "TRIPLE_OPCODE":
            for suf, s in (("B", 0), ("H", 1), ("W", 2)):
                ops[a[0] + suf] = (a[1] + "." + suf.lower(), a[2], s, s)
        elif kind == "DOUBLE_OPCODE":
            for suf, s in (("B", 0), ("H", 1)):
                ops[a[0] + suf] = (a[1] + "." + suf.lower(), a[2], s, s)
        else:
            for suf in ("S", "L"):
                ops[a[0] + suf] = (a[1] + "." + suf.lower(), a[2], 2, 2)
    tables = {}
    for m in re.finditer(r"dasm_optable(_\w+)?\[(\d+)\]\)[^=]*=\s*\{(.*?)\};", src, re.S):
        names = re.findall(r"&v60_disassembler::dop(\w+)", m.group(3))
        tables[(m.group(1) or "_").strip("_")] = names
    return ops, tables


# ---------------------------------------------------------------- memory
class Mem:
    def __init__(self, zpath):
        z = romset.open_set(zpath)
        self.d = bytearray(b"\xff" * 0x1000000)
        self.rom = [False] * 0x1000

        def put(name, off, step=1):
            data = z.read(name)
            self.d[off:off + len(data) * step:step] = data
            for p in range(off >> 12, (off + len(data) * step + 0xfff) >> 12):
                self.rom[p] = True

        # the program ROMs by their sockets (IC14/15 the program, IC4/5 the boot ROMs), any game
        names = {n.lower(): n for n in z.namelist()}

        def sock(k):
            return next(names[n] for n in sorted(names) if n.startswith("epr-") and n.endswith("." + str(k)))
        put(sock(14), 0x200000, 2)
        put(sock(15), 0x200001, 2)
        put(sock(4), 0xfc0000)
        put(sock(5), 0xfe0000)

    def is_rom(self, a):
        return self.rom[(a & 0xffffff) >> 12]

    def r8(self, a):
        return self.d[a & 0xffffff]

    def r16(self, a):
        return self.r8(a) | self.r8(a + 1) << 8

    def r32(self, a):
        return self.r16(a) | self.r16(a + 2) << 16


def s8(v):
    return v - 0x100 if v & 0x80 else v


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


def s32(v):
    return v - (1 << 32) if v & 0x80000000 else v


# ---------------------------------------------------------------- addressing modes
# returns (length, name, kind, value): kind 'ea' = the address is known, 'ptr' = the address
# is read from a known place, 'imm' = constant operand
def decode_am(mem, ipc, pc, m, opsize):
    mod = mem.r8(pc)
    g, r = mod >> 5, mod & 0x1f
    if m:
        if g == 0:
            return 3, "disp8[disp8[Rn]]", None, None
        if g == 1:
            return 5, "disp16[disp16[Rn]]", None, None
        if g == 2:
            return 9, "disp32[disp32[Rn]]", None, None
        if g == 3:
            return 1, "Rn", None, None
        if g == 4:
            return 1, "[Rn+]", None, None
        if g == 5:
            return 1, "[-Rn]", None, None
        if g == 6:
            b2 = mem.r8(pc + 1)
            g2, r2 = b2 >> 5, b2 & 0x1f
            if g2 == 0:
                return 3, "disp8[Rn](Rx)", None, None
            if g2 == 1:
                return 4, "disp16[Rn](Rx)", None, None
            if g2 == 2:
                return 6, "disp32[Rn](Rx)", None, None
            if g2 == 3:
                return 2, "[Rn](Rx)", None, None
            if g2 == 4:
                return 3, "[disp8[Rn]](Rx)", None, None
            if g2 == 5:
                return 4, "[disp16[Rn]](Rx)", None, None
            if g2 == 6:
                return 6, "[disp32[Rn]](Rx)", None, None
            if r2 == 16:
                return 3, "disp8[PC](Rx)", "tab", (ipc + s8(mem.r8(pc + 2))) & 0xffffffff
            if r2 == 17:
                return 4, "disp16[PC](Rx)", "tab", (ipc + s16(mem.r16(pc + 2))) & 0xffffffff
            if r2 == 18:
                return 6, "disp32[PC](Rx)", "tab", (ipc + s32(mem.r32(pc + 2))) & 0xffffffff
            if r2 == 19:
                return 6, "addr(Rx)", "tab", mem.r32(pc + 2)
            if r2 == 24:
                return 3, "[disp8[PC]](Rx)", None, None
            if r2 == 25:
                return 4, "[disp16[PC]](Rx)", None, None
            if r2 == 26:
                return 6, "[disp32[PC]](Rx)", None, None
            if r2 == 27:
                return 6, "[addr](Rx)", None, None
            return 1, "!ERR", "err", None
        return 1, "!ERR", "err", None
    if g == 0:
        return 2, "disp8[Rn]", None, None
    if g == 1:
        return 3, "disp16[Rn]", None, None
    if g == 2:
        return 5, "disp32[Rn]", None, None
    if g == 3:
        return 1, "[Rn]", None, None
    if g == 4:
        return 2, "[disp8[Rn]]", None, None
    if g == 5:
        return 3, "[disp16[Rn]]", None, None
    if g == 6:
        return 5, "[disp32[Rn]]", None, None
    if r < 16:
        return 1, "#quick", "imm", r
    if r == 16:
        return 2, "disp8[PC]", "ea", (ipc + s8(mem.r8(pc + 1))) & 0xffffffff
    if r == 17:
        return 3, "disp16[PC]", "ea", (ipc + s16(mem.r16(pc + 1))) & 0xffffffff
    if r == 18:
        return 5, "disp32[PC]", "ea", (ipc + s32(mem.r32(pc + 1))) & 0xffffffff
    if r == 19:
        return 5, "addr", "ea", mem.r32(pc + 1)
    if r == 20:
        s = opsize & 0x7f
        if s == 0:
            return 2, "#imm8", "imm", mem.r8(pc + 1)
        if s == 1:
            return 3, "#imm16", "imm", mem.r16(pc + 1)
        if s == 2:
            return 5, "#imm32", "imm", mem.r32(pc + 1)
        return 1, "!ERR", "err", None
    if r == 24:
        return 2, "[disp8[PC]]", "ptr", (ipc + s8(mem.r8(pc + 1))) & 0xffffffff
    if r == 25:
        return 3, "[disp16[PC]]", "ptr", (ipc + s16(mem.r16(pc + 1))) & 0xffffffff
    if r == 26:
        return 5, "[disp32[PC]]", "ptr", (ipc + s32(mem.r32(pc + 1))) & 0xffffffff
    if r == 27:
        return 5, "[addr]", "ptr", mem.r32(pc + 1)
    if r == 28:
        return 3, "disp8[disp8[PC]]", None, None
    if r == 29:
        return 5, "disp16[disp16[PC]]", None, None
    if r == 30:
        return 9, "disp32[disp32[PC]]", None, None
    return 1, "!ERR", "err", None


# ---------------------------------------------------------------- instructions
class Insn:
    __slots__ = ("pc", "length", "mnem", "fmt", "ams", "target", "bad")


def decode(mem, ops, tables, ipc):
    i = Insn()
    i.pc, i.ams, i.target, i.bad = ipc, [], None, False
    op = mem.r8(ipc)
    name = tables[""][op]
    pc = ipc + 1
    sub = {"58": "58", "59": "59", "5A": "5A", "5B": "5B", "5C": "5C", "5D": "5D", "5E": "5E", "5F": "5F"}
    if name in sub:
        name = tables[name][mem.r8(pc) & 0x1f]
    elif name in ("C6", "C7"):
        name = tables[name][mem.r8(pc) >> 5]
    if name not in ops:
        i.length, i.mnem, i.fmt, i.bad = 1, "?" + name, "?", True
        return i
    mnem, fmt, s1, s2 = ops[name]
    i.mnem = mnem
    code = mem.r8(pc)
    if fmt == "F1F2":
        fmt = "F2" if code & 0x80 else "F1"
    i.fmt = fmt
    if fmt == "F1":
        ln, nm, kind, val = decode_am(mem, ipc, pc + 1, code & 0x40, s1)
        i.ams = [(nm, kind, val), ("Rn(flag byte)", None, None)] if code & 0x20 else \
                [("Rn(flag byte)", None, None), (nm, kind, val)]
        i.length = ln + 2
    elif fmt == "F2":
        l1, n1, k1, v1 = decode_am(mem, ipc, pc + 1, code & 0x40, s1)
        l2, n2, k2, v2 = decode_am(mem, ipc, pc + 1 + l1, code & 0x20, s2)
        i.ams = [(n1, k1, v1), (n2, k2, v2)]
        i.length = l1 + l2 + 2
    elif fmt == "F3":
        ln, nm, kind, val = decode_am(mem, ipc, pc, op & 1, s1)
        i.ams = [(nm, kind, val)]
        i.length = ln + 1
    elif fmt == "F4a":
        i.target = (ipc + s8(mem.r8(pc))) & 0xffffffff
        i.length = 2
    elif fmt == "F4b":
        i.target = (ipc + s16(mem.r16(pc))) & 0xffffffff
        i.length = 3
    elif fmt == "F5":
        i.length = 1
    elif fmt == "F6":
        i.target = (ipc + s16(mem.r16(pc + 1))) & 0xffffffff
        i.length = 4
    elif fmt in ("F7a", "F7b", "F7c"):
        l1, n1, k1, v1 = decode_am(mem, ipc, pc + 1, code & 0x40, s1)
        skip = 0 if fmt == "F7c" else 1
        l2, n2, k2, v2 = decode_am(mem, ipc, pc + 1 + l1 + skip, code & 0x20, s2)
        i.ams = [(n1, k1, v1), (n2, k2, v2)]
        i.length = l1 + l2 + (4 if fmt == "F7a" else 3)
    else:
        i.length, i.bad = 1, True
    if any(k == "err" for _, k, _ in i.ams):
        i.bad = True
    return i


STOP = ("br", "jmp", "ret", "rsr", "retis", "retiu", "halt", "brk")


def walk(mem, ops, tables, start, known, stats):
    """Follow the flow from start. Returns the instructions found that are not in known, or
    None if the flow runs into bytes that are no instruction (then start was not code)."""
    seen = {}
    todo = [start]
    sbr_done = False

    def add(a, why):
        a &= 0xffffff
        if not mem.is_rom(a):
            stats["targets outside ROM (" + why + ")"] += 1
            return
        todo.append(a)

    while todo:
        pc = todo.pop()
        while pc not in seen and pc not in known and mem.is_rom(pc):
            i = decode(mem, ops, tables, pc)
            if i.bad:
                return None
            seen[pc] = i
            base = i.mnem.split(".")[0]
            if i.target is not None:
                add(i.target, "branch")
            if base in ("jmp", "jsr", "call"):
                nm, kind, val = i.ams[0]
                if kind == "ea":
                    add(val, base)
                elif kind == "ptr" and mem.is_rom(val & 0xffffff):
                    add(mem.r32(val), base + " pointer")
                elif kind == "tab" and mem.is_rom(val & 0xffffff):
                    for k in range(256):                 # a jump table: entries while they point at ROM
                        t = mem.r32(val + 4 * k)
                        if t >> 24 not in (0, 0xff) or not mem.is_rom(t & 0xffffff):
                            break
                        add(t, base + " table")
                        stats["jump table entries"] += 1
                else:
                    stats[base + " through a register or RAM"] += 1
            if base == "ldpr" and not sbr_done and i.ams[0][1] == "imm" and i.ams[1][1] == "imm" \
                    and i.ams[1][2] == 5:
                sbr_done = True                          # the interrupt vector table
                vt = i.ams[0][2] & 0xfffff000
                for k in range(256):
                    t = mem.r32(vt + 4 * k)
                    if mem.is_rom(vt & 0xffffff) and mem.is_rom(t & 0xffffff) and t >> 24 in (0, 0xff):
                        add(t, "vector")
                        stats["interrupt vectors"] += 1
            if base in STOP:
                break
            pc = (pc + i.length) & 0xffffff
    return seen


def find_code(mem, ops, tables):
    """The flow from the reset address, then from every constant in found code that points
    into the program ROM and from which the flow decodes cleanly to its ends (the handlers
    that the program reaches through pointers in RAM). The second part is a heuristic: a
    table of data can decode cleanly by accident."""
    stats = collections.Counter()
    seen = walk(mem, ops, tables, 0xfffff0, {}, stats) or {}
    direct = len(seen)
    tried = set()
    grew = True
    while grew:
        grew = False
        cands = set()
        for i in seen.values():
            for nm, kind, val in i.ams:
                if kind in ("imm", "ea") and nm in ("#imm32", "addr", "disp32[PC]", "disp16[PC]"):
                    a = val & 0xffffff
                    if (val >> 24) in (0, 0xff) and 0xfc0000 <= a <= 0xffffff and a not in seen:
                        cands.add(a)
        for a in sorted(cands - tried):
            tried.add(a)
            trial = collections.Counter()
            new = walk(mem, ops, tables, a, seen, trial)
            if new and len(new) >= 4:
                seen.update(new)
                stats.update(trial)
                stats["entry points taken from constants"] += 1
                grew = True
    stats["instructions reached directly from reset"] = direct
    return seen, stats


# ---------------------------------------------------------------- what the microprogram spends
# Clocks of v60u per part of an instruction, from the sequencer's timing in rtl/v60u/v60u.sv.
# An ESTIMATE made before any microprogram exists; a memory access is taken as 4 clocks
# (word in the cache, no wait).
MEM = 4
AM_COST = {  # (clocks to get the address or value, memory accesses on the way)
    "Rn(flag byte)": (0, 0), "Rn": (2, 0), "#quick": (2, 0),
    "#imm8": (3, 0), "#imm16": (3, 0), "#imm32": (3, 0),
    "[Rn]": (3, 0), "[Rn+]": (4, 0), "[-Rn]": (4, 0),
    "disp8[Rn]": (4, 0), "disp16[Rn]": (4, 0), "disp32[Rn]": (4, 0),
    "disp8[PC]": (4, 0), "disp16[PC]": (4, 0), "disp32[PC]": (4, 0), "addr": (4, 0),
}


def am_cost(name):
    if name in AM_COST:
        return AM_COST[name]
    c, mems = 5, 0
    if name.startswith("[") or "[disp" in name[1:] or name.count("[") > 1:
        mems = 1                                         # a pointer is read first
        c += 2
    if name.endswith("(Rx)"):
        c += 2
    return c, mems


def insn_cost(i):
    base = i.mnem.split(".")[0]
    c = 3                                                # opcode fetch, look-ahead byte, dispatch
    if i.fmt in ("F4a", "F4b"):
        return c + 3 + 6                                 # displacement, test, jump and window refill
    if i.fmt == "F6":
        return c + 5 + 6
    if i.fmt == "F5":
        return c + (8 if base in ("rsr", "ret") else 2)
    reads = writes = 0
    for k, (nm, kind, val) in enumerate(i.ams):
        ac, mm = am_cost(nm)
        c += ac
        reads += mm
        is_mem = nm not in ("Rn", "Rn(flag byte)") and not nm.startswith("#")
        if is_mem:
            last = k == len(i.ams) - 1
            if base in ("movea", "jmp", "jsr", "call") and k == 0:
                pass                                     # only the address is used
            elif last and len(i.ams) == 2 and base.startswith(("mov", "cvt", "set", "getpsw")):
                writes += 1
            elif last and len(i.ams) == 2 and base in ("cmp", "test1", "test"):
                reads += 1
            elif last and len(i.ams) == 2:
                reads += 1
                writes += 1
            else:
                reads += 1
                if len(i.ams) == 1 and base in ("inc", "dec", "pop", "neg", "not"):
                    writes += 1
    c += 2                                               # operate, store
    if base in ("mul", "mulu", "mulx", "mulux"):
        c += 4
    if base in ("div", "divu", "rem", "remu", "divx", "divux"):
        c += 36
    if base in ("shl", "sha", "rot", "rotc"):
        c += 8                                           # one bit a clock, 8 on average assumed
    if base in ("jmp", "jsr", "call", "bsr"):
        c += 6
    if base in ("jsr", "call", "push", "pushm", "bsr"):
        writes += 1
    if base in ("pop", "popm"):
        reads += 1
    if i.fmt.startswith("F7") or base.endswith("f") or base.startswith("cvt"):
        c += 40                                          # strings, bit fields, floating point: loops
    return c + MEM * (reads + writes)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    ops, tables = load_tables()
    mem = Mem(sys.argv[1])
    seen, stats = find_code(mem, ops, tables)
    n = len(seen)
    nbytes = sum(i.length for i in seen.values())
    print(f"{n} instructions, {nbytes} bytes of code found")
    for k, v in sorted(stats.items()):
        print(f"  {k}: {v}")

    by_mnem = collections.Counter(i.mnem for i in seen.values())
    by_base = collections.Counter(i.mnem.split(".")[0] for i in seen.values())
    by_fmt = collections.Counter(i.fmt for i in seen.values())
    by_am = collections.Counter(nm for i in seen.values() for nm, _, _ in i.ams)
    print(f"\n{len(by_base)} different instructions ({len(by_mnem)} with their sizes); formats:")
    print("  " + ", ".join(f"{k} {v} ({100 * v / n:.1f} %)" for k, v in by_fmt.most_common()))
    print("\ninstructions, by how often they are written:")
    acc = 0
    for k, v in by_base.most_common():
        acc += v
        print(f"  {k:10s} {v:6d}  {100 * v / n:5.1f} %  (sum {100 * acc / n:5.1f} %)")
    nam = sum(by_am.values())
    print("\naddressing modes of the operands:")
    for k, v in by_am.most_common():
        print(f"  {k:22s} {v:6d}  {100 * v / nam:5.1f} %")

    costs = [insn_cost(i) for i in seen.values()]
    mean = sum(costs) / n
    print(f"\nv60u estimate, every written instruction counted once: {mean:.1f} clocks on average,")
    print(f"  {74.25 / mean:.1f} million instructions a second at 74.25 MHz (the real V60: 2.0)")
    hist = collections.Counter(min(c // 5 * 5, 60) for c in costs)
    for k in sorted(hist):
        print(f"  {k:2d}-{k + 4:2d} clocks: {100 * hist[k] / n:5.1f} %")
    if "--list" in sys.argv:
        for pc in sorted(seen):
            i = seen[pc]
            print(f"{pc:06X}: {i.mnem:10s} {', '.join(nm for nm, _, _ in i.ams)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
