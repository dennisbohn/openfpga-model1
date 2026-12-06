#!/usr/bin/env python3
"""Random 68000 programs for sim/m68u/tb_cpu2.sv, which runs them on fx68k and on m68u side by
side and compares the two on every clock.

    tools/m68u_stress.py [count] [seed] [file]    default 6000 instructions, seed 1,
                                                   build/m68u/stress.bin (64 KB, from address 0)
    CHECK=1 tools/m68u_stress.py ...               after every instruction the data registers
                                                   are stored (a wrong result shows at once)

The program uses every instruction form m68u builds (tools/m68u_ucode.py), with every
addressing mode it takes, random data and random sizes - not only what the sound program uses.
It is made so that it cannot fault: word and long accesses are at even addresses, every
pointer into the RAM (F00000-F0FFFF) stays in it, branches go forward or round counted loops,
subroutines return, the stack stays balanced, the CPU stays in supervisor mode. Registers: D0-D3,
D6, D7 data; D4 an index (set small and even before it is used as one), D5 a shift count or
bit number; A0-A5 pointers (set again when they could have left the RAM or become odd); A6 a
scratch destination; A7 the stack. The interrupt (level 2, autovector) counts in D7's high word
and returns. The program ends with a jump to its start.
"""
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Gen:
    def __init__(self, seed, check=False):
        self.check = check
        self.r = random.Random(seed)
        self.code = []                         # words
        self.ptr = {k: None for k in range(6)}   # A0-A5: the address they hold, None if unknown

    def emit(self, *words):
        for w in words:
            self.code.append(w & 0xffff)

    def pc(self):
        return 0x400 + 2 * len(self.code)

    # ------------------------------------------------------------ helpers
    def imm(self, sz):
        r = self.r
        v = r.choice((0, 1, 0x7f, 0x80, 0xff, 0x7fff, 0x8000, 0xffff, 0x7fffffff, 0x80000000,
                      0xffffffff, r.getrandbits(32), r.getrandbits(32), r.getrandbits(8)))
        if sz == 0:
            return [v & 0xff]
        if sz == 1:
            return [v & 0xffff]
        return [(v >> 16) & 0xffff, v & 0xffff]

    def set_ptr(self, k):
        a = 0xf01000 + 2 * self.r.randrange(0x6800)
        self.emit(0x207c | (k << 9), a >> 16, a & 0xffff)      # MOVEA.L #a,Ak
        self.ptr[k] = a

    def need_ptr(self, k, even=True):
        a = self.ptr[k]
        if a is None or not (0xf00400 <= a <= 0xf0f000) or (even and a & 1):
            self.set_ptr(k)

    def set_index(self):
        v = 2 * self.r.randrange(-30, 30)
        self.emit(0x7800 | (v & 0xff))                          # MOVEQ #v,D4

    def ea(self, sz, src=True, mem_only=False, ctl=False):
        """an addressing mode for an operand of size sz (0 b, 1 w, 2 l): (mode, reg, extension
        words, a note how the pointer changes)"""
        r = self.r
        even = sz != 0
        modes = ["ai", "pi", "pd", "d16", "d8", "al"]
        if src:
            modes += ["pcd", "pcx", "aw"]
            if not mem_only:
                modes += ["dn", "imm"] + (["an"] if sz != 0 else [])
        elif not mem_only:
            modes += ["dn"]
        if ctl:
            modes = ["ai", "d16", "d8", "al", "pcd", "pcx", "aw"]
        m = r.choice(modes)
        k = r.randrange(6)
        if m == "dn":
            return 0, r.choice((0, 1, 2, 3, 6, 7)), []
        if m == "an":
            return 1, r.randrange(7), []
        if m == "imm":
            return 7, 4, self.imm(sz)
        if m == "aw":                       # in the program's ROM, low addresses
            return 7, 0, [2 * r.randrange(0x200)]
        if m == "pcd":
            return 7, 2, [(2 * r.randrange(-40, 0)) & 0xffff]
        if m == "pcx":
            self.set_index()
            return 7, 3, [(4 << 12) | (r.randrange(2) << 11) | ((2 * r.randrange(-20, 0)) & 0xff)]
        self.need_ptr(k, even or m in ("pi", "pd"))
        step = (1 if sz == 0 else 2 if sz == 1 else 4)
        if m == "ai":
            return 2, k, []
        if m == "pi":
            if self.ptr[k] is not None:
                self.ptr[k] += step if not (sz == 0 and k == 7) else 2
            return 3, k, []
        if m == "pd":
            if self.ptr[k] is not None:
                self.ptr[k] -= step
            return 4, k, []
        if m == "d16":
            return 5, k, [(2 * r.randrange(-100, 100)) & 0xffff]
        if m == "d8":
            self.set_index()
            return 6, k, [(4 << 12) | (r.randrange(2) << 11) | ((2 * r.randrange(-50, 50)) & 0xff)]
        a = 0xf01000 + 2 * r.randrange(0x7000)
        return 7, 1, [a >> 16, a & 0xffff]

    # ------------------------------------------------------------ instruction forms
    def one(self):
        r = self.r
        sz = r.randrange(3)
        szb = (0, 1, 2)[sz]
        kind = r.choice(("move", "move", "move", "movea", "alu", "alu", "alum", "addx", "imm", "quick",
                         "unary", "tst", "bit", "shift", "shiftm", "misc", "branch", "dbcc", "scc",
                         "jsr", "lea", "pea", "sr", "cmpa"))
        if kind == "move":
            ms, rs, es = self.ea(sz)
            md, rd, ed = self.ea(sz, src=False)
            code = {0: 1, 1: 3, 2: 2}[sz]
            self.emit((code << 12) | (rd << 9) | (md << 6) | (ms << 3) | rs, *(es + ed))
        elif kind == "movea":
            sz = r.randrange(1, 3)
            ms, rs, es = self.ea(sz)
            code = {1: 3, 2: 2}[sz]
            self.emit((code << 12) | (6 << 9) | (1 << 6) | (ms << 3) | rs, *es)
        elif kind == "cmpa":
            sz = r.randrange(1, 3)
            ms, rs, es = self.ea(sz)
            line = r.choice((0x9, 0xb, 0xd))                   # SUBA CMPA ADDA into A6
            reg = 6
            self.emit((line << 12) | (reg << 9) | ((sz == 2) << 8) | (3 << 6) | (ms << 3) | rs, *es)
        elif kind == "alu":
            ms, rs, es = self.ea(sz)
            line = r.choice((0x8, 0x9, 0xb, 0xc, 0xd))
            if ms == 1 and (sz == 0 or line in (0x8, 0xc)):
                ms, rs = 0, 1                                   # no An source for OR AND or bytes
            dn = r.choice((0, 1, 2, 3, 6, 7))
            self.emit((line << 12) | (dn << 9) | (sz << 6) | (ms << 3) | rs, *es)
        elif kind == "alum":
            md, rd, ed = self.ea(sz, src=False, mem_only=True)
            line = r.choice((0x8, 0x9, 0xb, 0xc, 0xd))
            dn = r.choice((0, 1, 2, 3, 6, 7))
            self.emit((line << 12) | (dn << 9) | (1 << 8) | (sz << 6) | (md << 3) | rd, *ed)
        elif kind == "addx":
            line = r.choice((0x9, 0xd))
            self.emit((line << 12) | (r.randrange(4) << 9) | (1 << 8) | (sz << 6) | r.randrange(4))
        elif kind == "imm":
            op = r.choice((0, 1, 2, 3, 5, 6))
            md, rd, ed = self.ea(sz, src=False)
            self.emit((op << 9) | (sz << 6) | (md << 3) | rd, *(self.imm(sz) + ed))
        elif kind == "quick":
            md, rd, ed = self.ea(sz, src=False)
            if r.random() < 0.15:
                md, rd, ed = 1, 6, []                           # An
                sz = r.randrange(1, 3)
            self.emit(0x5000 | (r.randrange(8) << 9) | (r.randrange(2) << 8) | (sz << 6) | (md << 3) | rd, *ed)
        elif kind == "unary":
            md, rd, ed = self.ea(sz, src=False)
            op = r.choice((0x40, 0x42, 0x44, 0x46))
            self.emit((op << 8) | (sz << 6) | (md << 3) | rd, *ed)
        elif kind == "tst":
            md, rd, ed = self.ea(sz, src=False)
            self.emit(0x4a00 | (sz << 6) | (md << 3) | rd, *ed)
        elif kind == "bit":
            op = r.randrange(4)
            if r.random() < 0.5:                                # Dn, any bit number
                n = r.getrandbits(8)
                if r.random() < 0.5:
                    self.emit(0x0800 | (op << 6) | r.choice((0, 1, 2, 3, 6, 7)), n)
                else:
                    self.emit(0x0100 | (5 << 9) | (op << 6) | r.choice((0, 1, 2, 3, 6, 7)))
            else:
                md, rd, ed = self.ea(0, src=False, mem_only=True)
                if r.random() < 0.5:
                    self.emit(0x0800 | (op << 6) | (md << 3) | rd, r.getrandbits(8), *ed)
                else:
                    self.emit(0x0100 | (5 << 9) | (op << 6) | (md << 3) | rd, *ed)
        elif kind == "shift":
            typ = r.randrange(4)
            if r.random() < 0.5:
                cnt = r.randrange(8)
                ir = 0
            else:
                cnt = 5
                ir = 1
                if r.random() < 0.5:
                    self.emit(0x7a00 | r.choice((0, 1, 2, 3, 8, 15, 16, 17, 31, 32, 33, 63, 64)))
            self.emit(0xe000 | (cnt << 9) | (r.randrange(2) << 8) | (sz << 6) | (ir << 5) | (typ << 3)
                      | r.choice((0, 1, 2, 3, 6, 7)))
        elif kind == "shiftm":
            md, rd, ed = self.ea(1, src=False, mem_only=True)
            self.emit(0xe0c0 | (r.randrange(4) << 9) | (r.randrange(2) << 8) | (md << 3) | rd, *ed)
        elif kind == "misc":
            k = r.randrange(6)
            dn = r.choice((0, 1, 2, 3, 6, 7))
            if k == 0:
                self.emit(0x7000 | (dn << 9) | r.getrandbits(8))          # MOVEQ
            elif k == 1:
                self.emit(0x4840 | dn)                                     # SWAP
            elif k == 2:
                self.emit(0x4880 | (r.randrange(2) << 6) | dn)             # EXT
            elif k == 3:
                self.emit(r.choice((0xc140 | (dn << 9) | r.choice((0, 1, 2, 3, 6, 7)),   # EXG Dx,Dy
                                    0xc188 | (dn << 9) | 6)))                          # EXG Dx,A6
            elif k == 4:
                self.emit(0x4e71)                                          # NOP
            else:
                self.emit(0x40c0 | dn)                                     # MOVE SR,Dn
        elif kind == "branch":
            cc = r.randrange(16)
            if cc == 1:
                cc = 0                                                     # BSR is "jsr"
            if r.random() < 0.5:
                d = 2 * r.randrange(0, 5)
                self.emit(0x6000 | (cc << 8) | (d if d else 2))
                for _ in range((d if d else 2) // 2):
                    self.emit(0x4e71)
            else:
                d = 2 + 2 * r.randrange(0, 4)
                self.emit(0x6000 | (cc << 8), d)
                for _ in range((d - 2) // 2):
                    self.emit(0x4e71)
        elif kind == "dbcc":
            n = r.randrange(5)
            self.emit(0x7800 | n)                                          # MOVEQ #n,D4
            top = self.pc()
            self.emit(0x5281 | (r.randrange(4) << 9) & 0)                  # ADDQ.L #1,D1
            cc = r.randrange(16)
            self.emit(0x50c8 | (cc << 8) | 4, (top - (self.pc() + 2)) & 0xffff)
        elif kind == "scc":
            cc = r.randrange(16)
            if r.random() < 0.5:
                self.emit(0x50c0 | (cc << 8) | r.choice((0, 1, 2, 3, 6, 7)))
            else:
                md, rd, ed = self.ea(0, src=False, mem_only=True)
                self.emit(0x50c0 | (cc << 8) | (md << 3) | rd, *ed)
        elif kind == "jsr":
            # BSR or JSR to a small routine right behind, which returns; jumped over after
            how = r.randrange(3)
            if how == 0:
                self.emit(0x6100 | 4)                                      # BSR.B +4
                self.emit(0x6000 | 4)                                      # BRA.B over the routine
                self.emit(0x5283, 0x4e75)                                  # ADDQ.L #1,D3; RTS
            elif how == 1:
                self.emit(0x6100, 6)                                       # BSR.W +6
                self.emit(0x6000 | 4)
                self.emit(0x5283, 0x4e75)
            else:
                tgt = self.pc() + 10
                self.emit(0x4eb9, tgt >> 16, tgt & 0xffff)                 # JSR abs.L
                self.emit(0x6000 | 4)
                self.emit(0x5283, 0x4e75)
            if r.random() < 0.3:                                           # JMP over two NOPs
                tgt = self.pc() + 10
                self.emit(0x4ef9, tgt >> 16, tgt & 0xffff, 0x4e71, 0x4e71)
            if r.random() < 0.6:
                # through A6: LEA the routine's address (PC relative), then JSR or JMP by every
                # control mode that can name it
                how = r.randrange(7)
                base = self.pc()
                self.emit(0x4dfa, 0)                                       # LEA d16(PC),A6 (patched)
                lea_at = len(self.code) - 1
                if how == 0:
                    self.emit(0x4e96)                                      # JSR (A6)
                elif how == 1:
                    self.emit(0x4eae, 0xfffe)                              # JSR -2(A6)
                elif how == 2:
                    self.emit(0x7800, 0x4eb6, 0x4000 | 0x00fe)             # MOVEQ #0,D4; JSR -2(A6,D4.W)
                elif how == 3:
                    self.emit(0x4eba, 0x0004)                              # JSR 4(PC): the routine
                elif how == 4:
                    self.emit(0x4ed6)                                      # JMP (A6): to the next one
                elif how == 5:
                    self.emit(0x4eee, 0x0000)                              # JMP 0(A6)
                else:
                    self.emit(0x7800, 0x4ef6, 0x4000)                      # MOVEQ #0,D4; JMP 0(A6,D4.W)
                if how in (0, 1, 2, 3):
                    self.emit(0x6000 | 4)                                  # BRA over the routine
                    rt = self.pc() + (2 if how in (1, 2) else 0)           # -2(A6) names the routine
                    self.emit(0x5283, 0x4e75)
                    tgt = rt
                else:
                    tgt = self.pc()
                self.code[lea_at] = (tgt - (base + 2)) & 0xffff
        elif kind == "lea":
            ms, rs, es = self.ea(2, ctl=True)
            self.emit(0x41c0 | (6 << 9) | (ms << 3) | rs, *es)            # LEA <ea>,A6
        elif kind == "pea":
            ms, rs, es = self.ea(2, ctl=True)
            if ms in (2, 5, 7) and not (ms == 7 and rs == 3):
                self.emit(0x4840 | (ms << 3) | rs, *es)                    # PEA
                self.emit(0x2c1f)                                          # MOVE.L (A7)+,D6
        elif kind == "sr":
            k = r.randrange(5)
            if k == 0:
                self.emit(0x44fc, r.getrandbits(5))                        # MOVE #,CCR
            elif k == 1:
                self.emit(0x46fc, 0x2000 | (r.randrange(2) << 8) | r.getrandbits(5))   # MOVE #,SR
            elif k == 2:
                self.emit(r.choice((0x003c, 0x023c, 0x0a3c)), r.getrandbits(5))      # ORI/ANDI/EORI CCR
            elif k == 3:                                                   # S stays set
                op = r.choice((0x007c, 0x027c, 0x0a7c))
                v = {0x007c: r.choice((0x00ff, 0x0100, 0x001f)), 0x027c: 0x2000 | r.getrandbits(5) | 0x0100,
                     0x0a7c: r.choice((0x001f, 0x0100, 0x0015))}[op]
                self.emit(op, v)
                self.emit(0x027c, 0xf9ff)                                  # keep I at 0 or 1
            else:
                self.emit(0x44c0 | r.choice((0, 1, 2, 3)))                 # MOVE Dn,CCR
        # pointers may have become anything
        for k in range(6):
            pass

    def program(self, count):
        r = self.r
        # data registers and pointers
        for d in range(8):
            v = r.getrandbits(32)
            self.emit(0x203c | (d << 9), v >> 16, v & 0xffff)
        for k in range(6):
            self.set_ptr(k)
        self.emit(0x4dfa, 0)                                               # LEA (PC),A6
        self.emit(0x46fc, 0x2000)                                          # MOVE #$2000,SR
        n = 0
        self.listing = []
        while n < count:
            a = self.pc()
            self.one()
            self.listing.append((a, self.pc()))
            n += 1
            if self.check:                  # the data registers to memory: a difference shows at once
                for d in (0, 1, 2, 3, 6, 7):
                    self.emit(0x23c0 | d, 0x00f0, 0xfe00 + 4 * d)          # MOVE.L Dd,$F0FE00+4d
            if n % 16 == 0:
                k = r.randrange(6)
                self.set_ptr(k)
        top = 0x400
        self.emit(0x4ef9, 0, top)                                          # JMP the start

    def image(self):
        img = bytearray(0x10000)
        struct.pack_into(">II", img, 0, 0xf0fff0, 0x400)                   # SSP, PC
        struct.pack_into(">I", img, 0x68, 0x300)                           # autovector 2
        handler = [0x4847, 0x5247, 0x4847, 0x4e73]                         # SWAP D7 ADDQ.W #1 SWAP RTE
        for i, w in enumerate(handler):
            struct.pack_into(">H", img, 0x300 + 2 * i, w)
        assert 0x400 + 2 * len(self.code) <= len(img), "program too long"
        for i, w in enumerate(self.code):
            struct.pack_into(">H", img, 0x400 + 2 * i, w)
        return img


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 6000
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    out = sys.argv[3] if len(sys.argv) > 3 else os.path.join(ROOT, "build", "m68u", "stress.bin")
    g = Gen(seed, check=bool(os.environ.get("CHECK")))
    g.program(count)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as f:
        f.write(g.image())
    with open(os.path.splitext(out)[0] + ".lst", "w") as f:
        for a, b in g.listing:
            f.write(f"{a:06x} " + " ".join(f"{w:04x}" for w in g.code[(a - 0x400) // 2:(b - 0x400) // 2]) + "\n")
    print(out, len(g.code), "words")


if __name__ == "__main__":
    main()
