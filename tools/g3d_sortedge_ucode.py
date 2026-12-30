#!/usr/bin/env python3
"""The microprogram of g3d_sortedge (rtl/g3d/g3d_sortedge.sv), stages B and C of the 3D layer
on one engine: the sort (sort_group of tools/hw3d_model.py, from address 512 on) and the edge
walk (EdgeWalker.quad, MAME's fill_quad, from address 0 on).

    python tools/g3d_sortedge_ucode.py   writes rtl/g3d/g3d_sortedge_ucode.mem and build/g3d/ucode.lst

The engine (see the header of g3d_sortedge.sv): 32 registers of 33 bits (R0 is not written; a
word with rd = 0 writes nothing), one ALU, operand B from a register, a 10-bit constant, a
point of the record (edge walk) or the head of the read queue (sort), or a special value; B
can be cut to its upper or lower half (sign-extended) or the lower half moved up by 16.
The two edge slopes are not registers: DIV1/DIV2 start a division whose quotient lands in
the special values sl1/sl2; reading those (or q, r) waits while the divider works.

TIMING RULES the assembler keeps:
  - a branch is decided while the word before it executes, so it sees the flags of the word
    two before it or earlier (the same for YLT and the dispatch keys); a word that sets them
    directly before a branch that tests them gets a no-operation inserted between them;
  - a conditional write (a word with a condition and no branch) sees the flags of the word
    directly before it.
  - Z of a comparison (SUB, RSUB) is a == b; of B and |B|: B == 0; of AND and >>: result 0.
    An addition does not give a usable Z.
  - (sort) a table entry is there three words after GTA/STA (the specials other than sl1,
    sl2, hq and ymaxc are selected a clock early); a histogram count (hq) one word
    after HRD/HWRD/HRDS (and stays until the next of them); HWA clears hist[A] (its ALU
    result goes to the register as usual).
Microword, 45 bits:
  [9:0] addr/const  [11:10] seq (0 next, 1 jump, 2 branch, 3 return)  [14:12] cond
  [19:15] rd  [24:20] ra  [29:25] rb  [32:30] aop  [34:33] bsrc  [36:35] bmod
  [37] wrap to 32 bits  [38] set flags  [44:39] special
cond: 0 always, 1 N, 2 not N, 3 Z, 4 not Z, 5 N or Z, 6 neither, 7 YLT (branch: row YR before
the end row) / dispatch (jump: to addr + key, addr[0] selects the key: 0 the last QD or EPD,
1 the kind of the last KIND).
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_MEM = os.path.join(ROOT, "rtl", "g3d", "g3d_sortedge_ucode.mem")
OUT_LST = os.path.join(ROOT, "build", "g3d", "ucode.lst")
DEPTH = 1024
SORT_ENTRY = 512

SEQ = {"next": 0, "jump": 1, "br": 2, "ret": 3}
COND = {None: 0, "N": 1, "NN": 2, "Z": 3, "NZ": 4, "LE": 5, "GT": 6, "YLT": 7, "DISP": 7}
INVERSE = {"N": "NN", "Z": "NZ", "LE": "GT", "NN": "N", "NZ": "Z", "GT": "LE"}
AOP = {"B": 0, "ADD": 1, "SUB": 2, "RSUB": 3, "SAR": 4, "AND": 5, "ABS": 6, "TKEY": 7}
BMOD = {None: 0, "hi": 1, "lo": 2, "x16": 3}
SPEC = {None: 0, "WAITREC": 1, "QEND": 2, "DIV": 3, "SPAN": 4, "YR": 6, "CALL": 7,
        "SCAN": 8, "PS1DEC": 10, "PS2INC": 11, "DIV1": 12, "DIV2": 13, "EPD": 14, "QD": 15,
        "KIND": 16,
        # the sort
        "POP": 17, "HKSET": 18, "HRD": 19, "HWR": 20, "HWRD": 21, "HRDS": 22, "HWA": 23,
        "PKSET": 24, "RDLA": 25, "RDNR": 26, "RDNL": 27, "MWR": 28, "STA": 29, "GTA": 30,
        "BDONE": 31, "QDRAIN": 32, "POPK": 33,
        # the line walk (g3d_sortedge's ln_*): its values, its start, the wait for its end
        "LDX": 34, "LDY": 35, "LER": 36, "LNA": 37, "LNB": 38, "LNW": 39}
# record points as operand B (bsrc 2): rb selects; in the sort, bsrc 2 is the queue's head
PT = {"p0": 0, "p1": 1, "p2": 2, "p3": 3, "ps1": 4, "ps1m": 5, "ps2": 6, "ps2p": 7, "w1": 8,
      "qh": 31}
# special values (bsrc 3): rb selects
SP = {"cx1": 0, "cx2": 1, "cy1": 2, "cy2": 3, "q": 4, "r": 5, "ymin": 6, "ymaxc": 7, "pa": 8,
      "pb": 9, "sl1": 10, "sl2": 11,
      "hq": 12, "sline": 13, "scl": 14, "slk": 15, "gfs": 16, "gns": 17, "w0b": 18, "w1b": 19,
      "ordb": 20, "recl": 21, "ngr": 22, "m30": 23, "m16": 24, "m14": 25}

# registers of the edge walk
REG = {"X1": 1, "X2": 2, "CDX": 3, "CDY": 4, "CURY": 5, "LIMY": 6, "YEND": 7, "TGT": 8,
       "KIND": 9, "ONE": 10, "T0": 11, "T1": 12, "T2": 13, "T3": 14, "T4": 15}
# the line walk uses the same registers under other names
ALIAS = {"LX": "X1", "LX2": "X2", "LY": "CURY", "LY2": "LIMY", "DX": "CDX", "NDY": "CDY",
         "ERR": "T0"}
# registers of the sort (the two programs never run at the same time)
SREG = {"ONE": 1, "M30": 2, "M16": 3, "M14": 4, "G": 5, "OP": 6, "PA": 7, "RK": 8, "T": 9,
        "T2": 10, "N": 11, "SI": 12, "CL": 13, "RI": 14, "KLA": 15, "W0": 16, "TK": 17,
        "ID": 18, "NC": 19, "TODO": 20, "K": 21, "BIT": 22, "SRCK": 23, "DSTK": 24,
        "SRCB": 25, "DSTB": 26, "SUM": 27, "CNT": 28, "POS": 29, "ECNT": 30, "DB": 31}
REGS = REG


def reg(name):
    if REGS is SREG:
        return SREG[name]
    name = ALIAS.get(name, name)
    return REG[name]


class Word:
    def __init__(self, rd=None, a=None, b=None, op="B", bmod=None, wrap=False, setf=False,
                 spec=None, seq="next", cond=None, inv=False, target=None, key=0, kk=None, note=""):
        if inv:
            cond = INVERSE[cond]
        self.rd, self.a, self.b, self.op, self.bmod = rd, a, b, op, bmod
        self.wrap, self.setf, self.spec, self.seq = wrap, setf, spec, seq
        self.cond, self.target, self.key, self.note = cond, target, key, note
        self.kk = kk                     # histogram digit: 0..3, or "PK" for the pass's digit
        # register names are resolved now (the sort and the edge walk name them differently)
        self.rdn = reg(rd) if rd else 0
        self.ran = reg(a) if a else 0
        self.rbn = reg(b) if (b is not None and not isinstance(b, int) and b not in PT and b not in SP) else None
        assert not (setf and op == "ADD"), "an addition gives no usable Z"

    def tests_flags(self):
        return self.seq == "br" or (self.seq == "jump" and self.cond == "DISP")

    def encode(self, labels):
        rd, ra = self.rdn, self.ran
        rb, bsrc = 0, 0
        addr = 0
        b = self.b
        if isinstance(b, int):
            bsrc, addr = 1, b & 0x3ff
            assert -512 <= b <= 511, b
        elif b in PT:
            bsrc, rb = 2, PT[b]
        elif b in SP:
            bsrc, rb = 3, SP[b]
        elif b is not None:
            rb = self.rbn
        if self.seq in ("jump", "br"):
            assert bsrc != 1, "a branch cannot carry a constant"
            addr = labels[self.target]
            if self.cond == "DISP":
                assert addr % 4 == 0
                addr |= self.key
        if self.kk is not None:
            assert bsrc != 1 and self.seq not in ("jump", "br")
            addr = 4 if self.kk == "PK" else self.kk
        if self.spec == "SCAN":
            assert bsrc == 2
        assert self.bmod is None or bsrc in (2, 3), "half-word modifiers only on points and specials"
        # g3d_sortedge selects pm (the specials but ymaxc, sl1, sl2, hq) again for a waiting word only if the
        # word waits for something else than the memory or a record
        assert not (self.spec in ("MWR", "WAITREC") and bsrc == 3 and rb not in (7, 10, 11, 12)), \
            "a word that waits for the memory or a record cannot take its B from a pre-selected special"
        # g3d_sortedge loads the read counter (RDNR, RDNL), the group table's address (GTA) and the pass's digit
        # (PKSET) from B itself, not from the ALU's result: such a word passes B, and its B is a register - or,
        # for the counter, a pre-selected special, whole or its low half
        if self.spec in ("RDNR", "RDNL", "GTA", "PKSET"):
            assert self.op == "B", "a word that sets rd_n, gta or pk passes B"
            assert bsrc == 0 or (self.spec in ("RDNR", "RDNL") and bsrc == 3 and rb not in (7, 10, 11, 12)
                                 and self.bmod in (None, "lo")), \
                "rd_n takes a register or a pre-selected special (whole or lo), gta and pk a register"
        # g3d_sortedge takes TKEY's operand from the register file itself, not from B's multiplexer
        assert self.op != "TKEY" or bsrc == 0, "TKEY takes a register"
        # its condition only gates the register write: a word with one does nothing else. It may read a quotient, and
        # then waits for it whether its condition holds or not (eround: two such words, one of which always holds)
        waits = (bsrc == 3 and rb in (4, 5, 10, 11)) or b == "qh"       # a quotient; the sort's queue
        if self.cond is not None and self.seq != "br" and not (self.seq == "jump" and self.cond == "DISP"):
            assert self.spec is None and not self.setf and b != "qh", "a conditional word only writes a register"
        # and these special functions do not look at the stall
        if self.spec in ("SCAN", "QD", "PS1DEC", "PS2INC", "HRD", "HRDS", "HWR", "HWRD", "HWA"):
            assert not waits, "a word with this special function cannot wait for its B"
        # ... and makes the histogram's word beside the ALU: a register, or the count plus one
        if self.spec in ("HWR", "HWRD"):
            assert (self.op == "B" and bsrc == 0) or \
                (self.op == "ADD" and ra == SREG["ONE"] and b == "hq" and self.bmod is None and not self.wrap), \
                "a histogram word is a register (op B) or ONE + hq"
        v = (addr | SEQ[self.seq] << 10 | COND[self.cond] << 12 | rd << 15 | ra << 20 | rb << 25
             | AOP[self.op] << 30 | bsrc << 33 | BMOD[self.bmod] << 35 | int(self.wrap) << 37
             | int(self.setf) << 38 | SPEC[self.spec] << 39)
        return v


class Prog:
    def __init__(self):
        self.words = []
        self.labels = {}

    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = len(self.words)

    def align4(self):
        while len(self.words) % 4:
            self.words.append(Word(note="(align)"))

    def org(self, at):
        assert len(self.words) <= at, (len(self.words), at)
        while len(self.words) < at:
            self.words.append(Word(note="(free)"))

    def w(self, **kw):
        word = Word(**kw)
        prev = self.words[-1] if self.words else None
        hazard = False
        if prev is not None and prev.seq == "next":
            if word.seq == "br" and word.cond == "YLT":
                hazard = prev.spec in ("YR", "SPAN")
            elif word.seq == "br":
                hazard = prev.setf
            elif word.seq == "jump" and word.cond == "DISP":
                hazard = prev.spec == "KIND" if word.key else prev.spec in ("EPD", "QD")
        if hazard:
            here = [k for k, v in self.labels.items() if v == len(self.words)]
            self.words.append(Word(note="(flags settle)"))
            for k in here:
                self.labels[k] += 1                  # jumps to the label skip the pause
        self.words.append(word)

    # shorthands
    def mov(self, rd, b, **kw):
        self.w(rd=rd, b=b, op="B", **kw)

    def cmp(self, a, b, **kw):            # flags of a - b
        self.w(a=a, b=b, op="SUB", setf=True, **kw)

    def br(self, cond, target, inv=False, **kw):
        self.w(seq="br", cond=cond, inv=inv, target=target, **kw)

    def jmp(self, target, **kw):
        self.w(seq="jump", target=target, **kw)

    def disp(self, table, key=0):
        self.w(seq="jump", cond="DISP", target=table, key=key)

    def call(self, target):
        self.w(seq="jump", target=target, spec="CALL")

    def ret(self, **kw):
        self.w(seq="ret", **kw)

    def assemble(self):
        out = [word.encode(self.labels) for word in self.words]
        assert len(out) <= DEPTH, len(out)
        return out


# conditions in terms of the flags of "cmp a, b" (a - b): N = a < b, Z = a == b
# LT: N; GE: NN; EQ: Z; NE: NZ; LE: LE; GT: GT


def slope(P, side):
    """x of vertex ps<side> as 16.16 into X<side>, and the slope of the edge to the next vertex
    on that side (dx << 16, wrapped to 32 bits, over dy) started on the divider."""
    xr, p, q = ("X1", "ps1", "ps1m") if side == 1 else ("X2", "ps2", "ps2p")
    P.mov(xr, p, bmod="x16")
    P.w(rd="T3", a=xr, b=q, bmod="x16", op="SUB", wrap=True)
    P.w(rd="T4", a="CURY", b=q, bmod="hi", op="SUB")
    P.w(a="T3", b="T4", spec=f"DIV{side}")


def program():
    P = Prog()
    P.mov("ONE", 1, note="constant")
    # ------------------------------------------------------------------ a quad
    P.label("quad")
    P.w(b="w1", spec="WAITREC", note="wait for a record; colour from w1")
    P.w(b="p0", spec="SCAN")
    P.w(b="p1", spec="SCAN")
    P.w(b="p2", spec="SCAN")
    P.w(b="p3", spec="SCAN")
    P.mov("LIMY", "ymaxc", spec="QD", note="class: line, one row, outside, outline")
    P.mov("CURY", "ymin")
    P.mov("X1", "p0", bmod="x16")
    P.disp("qtab")
    P.align4()
    P.label("qtab")
    P.jmp("line")
    P.jmp("flat")
    P.jmp("qend")
    P.jmp("both")
    # ---- both sides start: past the vertices on the current row, both slopes
    P.label("both")
    P.cmp("CURY", "ps1m", bmod="hi")
    P.br("Z", "sk1_more")
    P.label("sk2")
    P.cmp("CURY", "ps2p", bmod="hi")
    P.br("Z", "sk2_more")
    slope(P, 1)
    slope(P, 2)
    # ---- the next vertex on either side decides the edge pair
    P.label("loop")
    P.mov("TGT", "ps1m", bmod="hi")           # ya
    P.cmp("TGT", "ps2p", bmod="hi")           # ya - yb: equal both, less left, else right
    P.w(spec="KIND")
    P.mov("TGT", "ps2p", bmod="hi", cond="GT")
    P.w(a="CURY", b="TGT", spec="EPD", note="edge pair: rows CURY .. TGT-1")
    P.w(rd="T1", b="CURY", spec="YR")
    P.disp("eptab")
    P.label("sk1_more")
    P.w(spec="PS1DEC")
    P.jmp("both")
    P.align4()
    P.label("eptab")
    P.jmp("after")                            # starts below the view
    P.jmp("ep_above")                         # ends above the view: advance only
    P.jmp("ep_pre")                           # starts above the view
    P.jmp("rows")
    P.label("sk2_more")
    P.w(spec="PS2INC")
    P.jmp("sk2")
    P.label("ep_pre")
    P.w(rd="T0", a="CURY", b="cy1", op="RSUB", note="rows above the view")
    P.call("advance")
    P.mov("CURY", "cy1")
    P.w(rd="T1", b="CURY", spec="YR")
    P.label("rows")
    P.cmp("X2", "X1")                         # swapped: x1 > x2, or equal and sl1 > sl2
    P.mov("T1", "sl2")
    P.br("N", "rows_sw")
    P.br("NZ", "rows_ns")
    P.cmp("T1", "sl1")
    P.br("N", "rows_sw")
    P.label("rows_ns")
    P.br("YLT", "rl_ns")
    P.jmp("after")
    P.label("rl_ns")
    P.w(a="X1", b="X2", spec="SPAN")
    P.w(rd="X1", a="X1", b="sl1", op="ADD", wrap=True)
    P.w(rd="X2", a="X2", b="sl2", op="ADD", wrap=True, seq="br", cond="YLT", target="rl_ns")
    P.jmp("after")
    P.label("rows_sw")
    P.br("YLT", "rl_sw")
    P.jmp("after")
    P.label("rl_sw")
    P.w(a="X2", b="X1", spec="SPAN")
    P.w(rd="X1", a="X1", b="sl1", op="ADD", wrap=True)
    P.w(rd="X2", a="X2", b="sl2", op="ADD", wrap=True, seq="br", cond="YLT", target="rl_sw")
    # ---- the edge pair is done: CURY = TGT; the side(s) whose vertex was reached move on
    P.label("after")
    P.mov("CURY", "TGT")
    P.cmp("TGT", "LIMY")
    P.br("NN", "end")
    P.disp("ktab", key=1)
    P.align4()
    P.label("ktab")
    P.jmp("bothk")
    P.jmp("left")
    P.w(spec="PS2INC", note="right", seq="jump", target="sk2r")
    P.label("ep_above")
    P.w(rd="T0", a="TGT", b="CURY", op="SUB", note="advance by TGT - CURY rows")
    P.call("advance")
    P.jmp("after")
    P.label("sk2r")
    P.cmp("CURY", "ps2p", bmod="hi")
    P.br("Z", "sk2r_more")
    slope(P, 2)
    P.jmp("loop")
    P.label("sk2r_more")
    P.w(spec="PS2INC", seq="jump", target="sk2r")
    P.label("left")
    P.w(spec="PS1DEC")
    P.label("sk1l")
    P.cmp("CURY", "ps1m", bmod="hi")
    P.br("Z", "sk1l_more")
    slope(P, 1)
    P.jmp("loop")
    P.label("sk1l_more")
    P.w(spec="PS1DEC", seq="jump", target="sk1l")
    P.label("bothk")
    P.w(spec="PS1DEC")
    P.w(spec="PS2INC", seq="jump", target="both")
    # ---- the last row: one span from the two edge positions, as they are
    P.label("end")
    P.cmp("CURY", "LIMY")
    P.br("NZ", "qend")
    P.label("last")
    P.cmp("CURY", "cy1")
    P.w(rd="T1", b="CURY", spec="YR")
    P.br("N", "qend")
    P.cmp("CURY", "cy2")
    P.br("GT", "qend")
    P.w(a="X1", b="X2", spec="SPAN")
    P.label("qend")
    P.w(spec="QEND", seq="jump", target="quad")
    # ---- one row: the smallest and the largest x
    P.label("flat")
    P.mov("X2", "p0", bmod="x16")
    for p in ("p1", "p2", "p3"):
        P.cmp("X1", p, bmod="x16")
        P.mov("X1", p, bmod="x16", cond="GT")
        P.cmp("X2", p, bmod="x16")
        P.mov("X2", p, bmod="x16", cond="N")
    P.jmp("last")
    # ------------------------------------------------------------------ subroutines
    # X1 += T0 * sl1, X2 += T0 * sl2 (32 bits, T0 signed): shift and add
    P.label("advance")
    for xr, sr in (("X1", "sl1"), ("X2", "sl2")):
        lp, dn = f"adv_{xr}", f"adv_{xr}_done"
        P.w(rd="T1", b="T0", op="ABS", setf=True)  # multiplier
        P.mov("T2", 0)                             # product
        P.mov("T3", sr)                            # multiplicand, doubled each step
        P.br("Z", dn)
        P.label(lp)
        P.w(a="T1", b=1, op="AND", setf=True)
        P.w(rd="T2", a="T2", b="T3", op="ADD", wrap=True, cond="NZ")
        P.w(rd="T1", a="T1", op="SAR", setf=True)
        P.w(rd="T3", a="T3", b="T3", op="ADD", wrap=True)
        P.br("NZ", lp)
        P.label(dn)
        P.cmp("T0", 0)
        P.w(rd=xr, a=xr, b="T2", op="SUB", wrap=True, cond="N")
        P.w(rd=xr, a=xr, b="T2", op="ADD", wrap=True, cond="NN")
    P.ret()
    # ------------------------------------------------------------------ lines
    line(P)
    return P


def line(P):
    """Two distinct points: MAME's draw_wireframe_line, cut to the scissor rectangle first
    (cut()), then Bresenham; each row's dots leave as one span (they are always next to each
    other and inside the rectangle, which lies on the screen).
    The walk itself is the engine's (g3d_sortedge's ln_*, a dot a clock; 2026-12-01): here it took 10 to 14
    words a dot, and Star Wars' jump to light speed has 45,000 dots of lines a picture. The program gives it
    the two ends, dx and dy with the directions (the flags of the differences) and the first error term dx - dy,
    starts it and waits."""
    P.label("line")
    P.mov("LX", "pa", bmod="lo")
    P.mov("LY", "pa", bmod="hi")
    P.mov("LX2", "pb", bmod="lo")
    P.mov("LY2", "pb", bmod="hi", seq="jump", target="cut")   # returns to line_go
    P.label("line_go")
    P.w(rd="T0", a="LX2", b="LX", op="SUB", setf=True)
    P.w(rd="DX", b="T0", op="ABS", spec="LDX")              # dx; x1 < x2: the walk goes right
    P.w(rd="T0", a="LY2", b="LY", op="SUB", setf=True)
    P.w(rd="NDY", b="T0", op="ABS", spec="LDY")             # dy; y1 < y2: down
    P.w(rd="ERR", a="DX", b="NDY", op="SUB", spec="LER")    # dx - dy
    P.w(a="LX", b="LY", spec="LNA")
    P.w(a="LX2", b="LY2", spec="LNB")                       # ... and go
    P.w(spec="LNW", seq="jump", target="qend")
    cut(P)


def cut(P):
    """The line X1,CURY - X2,LIMY cut to the scissor rectangle as model1_v.cpp's
    draw_wireframe_line does (Liang-Barsky): t0 = the largest entering t (or 0), t1 = the
    smallest leaving t (or 1), the line dropped when t0 > t1, a moved end on the plane of its
    axis and its other coordinate c + t*cd rounded half away from zero. Done here in exact
    rational arithmetic, each t a numerator over |cd| of its axis. MAME computes t and the
    end in double precision; the two can differ only where the exact coordinate is a
    half-integer and the double rounding of t*cd lands just beside it.
    Registers: CDX = cdx, CDY = cdy; t0: YEND = numerator, TGT = axis (0 none, 1 x, 2 y);
    t1: KIND = numerator, T0 = axis; T1..T4 scratch (mul: T4 = T2 * T3)."""
    P.label("cut")
    P.w(rd="CDX", a="X2", b="X1", op="SUB")
    P.w(rd="CDY", a="LIMY", b="CURY", op="SUB")
    P.mov("YEND", 0)
    P.mov("TGT", 0)
    P.mov("KIND", 0)
    P.mov("T0", 0)
    axes = (("x", "X1", "cx1", "cx2", "CDX", 1), ("y", "CURY", "cy1", "cy2", "CDY", 2))
    # ---- entering: t0
    for ax, c1, lo, hi, cd, code in axes:
        L = lambda s: f"c0{ax}_{s}"
        P.cmp(cd, 0)
        P.br("Z", L("nz"), inv=True)
        P.cmp(c1, lo)                        # parallel to the planes: inside or dropped
        P.br("N", "qend")
        P.cmp(c1, hi)
        P.br("LE", "qend", inv=True)
        P.jmp(L("done"))
        P.label(L("nz"))
        P.w(rd="T1", a=c1, b=lo, op="RSUB")  # cd > 0: n = lo - c1
        P.w(rd="T1", a=c1, b=hi, op="SUB", cond="N")   # cd < 0: n = c1 - hi
        P.cmp("T1", 0)
        P.br("LE", L("done"))                # t <= 0
        P.cmp("TGT", 0)
        P.br("Z", L("take"))
        # n/|cd| > YEND/D0  <=>  n*D0 > YEND*|cd|
        P.mov("T2", "T1")
        P.call("d0")                         # T3 = D0
        P.call("mul")
        P.mov("KIND", "T4")                  # (KIND is free until t1)
        P.mov("T2", "YEND")
        P.w(rd="T3", b=cd, op="ABS")
        P.call("mul")
        P.cmp("KIND", "T4")
        P.br("LE", L("done"))
        P.label(L("take"))
        P.mov("YEND", "T1")
        P.mov("TGT", code)
        P.label(L("done"))
    P.mov("KIND", 0)
    # ---- leaving: t1
    for ax, c1, lo, hi, cd, code in axes:
        L = lambda s: f"c1{ax}_{s}"
        P.cmp(cd, 0)
        P.br("Z", L("done"))
        P.w(rd="T1", a=c1, b=hi, op="RSUB")  # cd > 0: n = hi - c1
        P.w(rd="T1", a=c1, b=lo, op="SUB", cond="N")   # cd < 0: n = c1 - lo
        P.cmp("T1", 0)
        P.br("N", "qend")                    # t < 0: nothing left
        P.w(rd="T2", b=cd, op="ABS")
        P.cmp("T1", "T2")
        P.br("N", L("done"), inv=True)       # t >= 1
        P.cmp("T0", 0)
        P.br("Z", L("take"))
        # n/|cd| < KIND/D1  <=>  n*D1 < KIND*|cd|
        P.mov("T2", "T1")
        P.call("d1")                         # T3 = D1
        P.call("mul")
        P.mov("T1", "T4")
        P.mov("T2", "KIND")
        P.w(rd="T3", b=cd, op="ABS")
        P.call("mul")
        P.cmp("T1", "T4")
        P.br("N", L("done"), inv=True)
        P.w(rd="T1", a=c1, b=hi, op="RSUB")  # n again
        P.cmp(cd, 0)
        P.w(rd="T1", a=c1, b=lo, op="SUB", cond="N")
        P.label(L("take"))
        P.mov("KIND", "T1")
        P.mov("T0", code)
        P.label(L("done"))
    # ---- t0 > t1 drops the line
    P.cmp("TGT", 0)
    P.br("Z", "c_ends")                      # t0 = 0 <= t1
    P.cmp("T0", 0)
    P.br("Z", "c_t1one", inv=True)
    P.call("d0")                             # t1 = 1: dropped when YEND > D0
    P.cmp("YEND", "T3")
    P.br("LE", "qend", inv=True)
    P.jmp("c_ends")
    P.label("c_t1one")                       # both fractions: YEND/D0 > KIND/D1 <=> YEND*D1 > KIND*D0
    P.mov("T2", "YEND")
    P.call("d1")
    P.call("mul")
    P.mov("T1", "T4")
    P.mov("T2", "KIND")
    P.call("d0")
    P.call("mul")
    P.cmp("T1", "T4")
    P.br("LE", "qend", inv=True)
    # ---- the ends: the far one first (both are computed from the near end's coordinates)
    P.label("c_ends")
    P.cmp("T0", 1)
    P.br("Z", "c_far_x")
    P.cmp("T0", 2)
    P.br("Z", "c_far_y")
    P.jmp("c_near")
    endpoint(P, "c_far_x", "KIND", "X2", "LIMY", "X1", "CURY", "CDX", "CDY", "c_near")
    endpoint(P, "c_far_y", "KIND", "LIMY", "X2", "CURY", "X1", "CDY", "CDX", "c_near")
    P.label("c_near")
    P.cmp("TGT", 1)
    P.br("Z", "c_near_x")
    P.cmp("TGT", 2)
    P.br("Z", "c_near_y")
    P.jmp("line_go")
    endpoint(P, "c_near_x", "YEND", "X1", "CURY", "X1", "CURY", "CDX", "CDY", None)
    endpoint(P, "c_near_y", "YEND", "CURY", "X1", "CURY", "X1", "CDY", "CDX", None)
    # ---- helpers
    P.label("d0")                            # T3 = |cd| of t0's axis
    P.cmp("TGT", 1)
    P.w(rd="T3", b="CDX", op="ABS")
    P.w(rd="T3", b="CDY", op="ABS", cond="Z", inv=True, seq="ret")
    P.label("d1")                            # T3 = |cd| of t1's axis
    P.cmp("T0", 1)
    P.w(rd="T3", b="CDX", op="ABS")
    P.w(rd="T3", b="CDY", op="ABS", cond="Z", inv=True, seq="ret")
    eround(P)
    P.label("mul")                           # T4 = T2 * T3 (both >= 0, product < 2^32)
    P.mov("T4", 0)
    P.label("mul_loop")
    P.w(a="T2", b=1, op="AND", setf=True)
    P.w(rd="T4", a="T4", b="T3", op="ADD", cond="Z", inv=True)
    P.w(rd="T2", a="T2", op="SAR", setf=True)
    P.w(rd="T3", a="T3", b="T3", op="ADD")
    P.br("Z", "mul_loop", inv=True)
    P.ret()


def endpoint(P, name, nreg, dst_a, dst_o, c1_a, c1_o, cd_a, cd_o, then):
    """The end at t = nreg/|cd_a|: dst_a = c1_a + sign(cd_a)*n (on the plane), dst_o =
    c1_o + t*cd_o rounded half away from zero (subroutine eround)."""
    P.label(name)
    P.mov("T2", nreg)
    P.w(rd="T3", b=cd_o, op="ABS")
    P.call("mul")                            # T4 = n * |cd_o|
    P.w(rd="T3", b=cd_a, op="ABS")
    P.mov("T1", c1_o)
    P.mov("T0", cd_o)
    P.call("eround")
    P.cmp(cd_a, 0)
    P.mov(dst_o, "T1")
    P.w(rd=dst_a, a=c1_a, b=nreg, op="ADD", cond="N", inv=True)
    P.w(rd=dst_a, a=c1_a, b=nreg, op="SUB", cond="N")
    P.jmp(then or "line_go")


def eround(P):
    """T1 = T1 + sign(T0) * T4/T3, rounded half away from zero (T4 >= 0, T3 > 0)."""
    P.label("eround")
    P.w(a="T4", b="T3", spec="DIV")          # q, r
    P.cmp("T0", 0)
    P.w(rd="T1", a="T1", b="q", op="ADD", cond="N", inv=True)
    P.w(rd="T1", a="T1", b="q", op="SUB", cond="N")     # w = c1 + s*q
    P.w(rd="T4", b="r", op="B", setf=True)
    P.br("Z", "er_ret")                      # exact
    P.w(rd="T4", a="T4", b="T4", op="ADD")
    P.cmp("T4", "T3")                        # 2r - D
    P.br("N", "er_ret")                      # below the half: w
    P.br("Z", "er_half")
    P.cmp("T0", 0)                           # above the half: w + s
    P.w(rd="T1", a="T1", b="ONE", op="ADD", cond="N", inv=True)
    P.w(rd="T1", a="T1", b="ONE", op="SUB", cond="N", seq="ret")
    P.label("er_half")                       # exactly half: away from zero
    P.cmp("T0", 0)
    P.br("N", "er_hneg")
    P.cmp("T1", 0)                           # w + 1/2: up when w >= 0
    P.w(rd="T1", a="T1", b="ONE", op="ADD", cond="N", inv=True, seq="ret")
    P.label("er_hneg")
    P.cmp("T1", 1)                           # w - 1/2: down when w < 1
    P.w(rd="T1", a="T1", b="ONE", op="SUB", cond="N", seq="ret")
    P.label("er_ret")
    P.ret()


def sort_program(P):
    """Stage B: for every group, a stable sort of its records, larger key first, equal keys in
    list order; the order stream (per group a count word, then the records' line addresses in
    drawing order). sort_group of tools/hw3d_model.py: counting passes of 8 bits on the
    transformed key, least significant first, a digit that is the same in every key skipped.

    Per group: H reads the records in list order (two single reads each: w0 the key, w1 for
    `inherit`), resolves the running key, counts the four histograms of the transformed key
    and writes the transformed keys to work area 1 (the key list). Then for each digit that
    differs (or digit 0 when none does): start positions from the counts, then every entry
    to its place. Entries: the key list (one word, the record number from a second walk over
    the segments), two words {key, record} while digit 1 is still to come after digit 0,
    else one word {key bits 31:16, record [13:0]} (the digits still to come, 2 and 3, sit in
    their own places), and the last pass writes line addresses into the order stream.
    Registers: SREG of this file."""
    P.label("sort")
    P.mov("ONE", 1)
    P.mov("M30", "m30")
    P.mov("M16", "m16")
    P.mov("M14", "m14")
    P.mov("G", 0)
    P.mov("OP", 0)
    P.mov("PA", 0)
    P.mov("RK", 0)
    # ------------------------------------------------------------------ a group
    P.label("grp")
    P.w(rd="T", b="G", spec="GTA", note="the group's entry is read")
    P.cmp("G", "ngr")
    P.br("Z", "bend")
    P.w(rd="T", b="gfs", bmod="hi")           # above
    P.cmp("G", 0)
    P.mov("RK", 0, cond="Z")                  # a layer pass starts: running key 0.0
    P.cmp("T", "PA")
    P.mov("RK", 0, cond="GT")
    P.mov("PA", "T")
    # ---- the histograms to zero: HWA clears hist[A] and writes A - 1 back; four a loop,
    # addresses 1021 down to -2 (the low ten bits cover 0..1023)
    P.mov("CNT", 511)
    P.w(rd="CNT", a="CNT", b=510, op="ADD")
    P.label("hclr")
    P.w(rd="CNT", a="CNT", b="ONE", op="SUB", setf=True, spec="HWA")
    P.w(rd="CNT", a="CNT", b="ONE", op="SUB", spec="HWA")
    P.w(rd="CNT", a="CNT", b="ONE", op="SUB", spec="HWA")
    P.w(rd="CNT", a="CNT", b="ONE", op="SUB", spec="HWA", seq="br", cond="NZ", target="hclr")
    # ---- H: the records in list order
    P.mov("SI", 0)
    P.mov("KLA", "w1b")
    P.label("hseg")
    P.cmp("SI", "gns")
    P.w(rd="T", b="gfs", bmod="lo")           # first segment
    P.br("Z", "hdone")
    P.w(rd="T", a="T", b="SI", op="ADD", spec="STA", note="the segment's entry is read")
    P.w(rd="SI", a="SI", b="ONE", op="ADD")
    P.w(note="(the entry settles)")
    P.w(rd="CL", b="sline", spec="RDLA")
    P.w(rd="RI", b="scl", bmod="lo", setf=True, spec="RDNR", note="its records: two reads each")
    P.br("Z", "hsegend")
    P.label("hrec")
    P.w(rd="W0", b="qh", spec="POP", note="w0: the key")
    P.w(a="M30", b="qh", op="AND", setf=True, spec="POP", note="w1: inherit")
    P.mov("W0", "RK", cond="NZ")
    P.w(rd="TK", b="W0", op="TKEY", spec="HKSET")
    P.w(rd="RI", a="RI", b="ONE", op="SUB", setf=True, spec="HRD", kk=0)
    P.w(rd="T", a="ONE", b="hq", op="ADD", spec="HWRD", kk=1)
    P.w(rd="T", a="ONE", b="hq", op="ADD", spec="HWRD", kk=2)
    P.w(rd="T", a="ONE", b="hq", op="ADD", spec="HWRD", kk=3)
    P.w(rd="T", a="ONE", b="hq", op="ADD", spec="HWR")
    P.w(a="KLA", b="TK", spec="MWR", note="the key list")
    P.w(rd="KLA", a="KLA", b="ONE", op="ADD", seq="br", cond="NZ", target="hrec")
    P.label("hsegend")
    P.w(rd="T", b="scl", bmod="hi", setf=True)   # last_valid
    P.mov("RK", "slk", cond="NZ")
    P.jmp("hseg")
    # ---- which digits differ: digit k is the same in every key when the last key's bin
    # holds all records
    P.label("hdone")
    P.w(rd="N", a="KLA", b="w1b", op="SUB", note="records of the group")
    P.mov("NC", 0)
    P.cmp("N", 0)
    P.br("Z", "count")
    for k in range(4):
        P.w(spec="HRD", kk=k)
        P.cmp("N", "hq")
        P.w(rd="NC", a="NC", b=1 << k, op="ADD", cond="NZ")
    P.cmp("NC", 0)
    P.mov("NC", 1, cond="Z")                  # all keys equal: one pass on digit 0
    P.label("count")
    P.w(rd="T", a="OP", b="ordb", op="ADD")
    P.w(a="T", b="N", spec="MWR", note="the group's count word")
    P.cmp("N", 0)
    P.br("Z", "grpend")
    P.mov("TODO", "NC")
    P.mov("SRCK", 0)                          # source: the key list, in work area 1
    P.mov("SRCB", "w1b")
    P.mov("DSTB", "w0b")
    # ------------------------------------------------------------------ a pass
    P.label("pass")
    P.cmp("TODO", 0)
    P.br("Z", "grpend")
    for k in range(4):
        P.mov("K", k)
        P.mov("BIT", 1 << k)
        if k < 3:
            P.w(a="TODO", b=1 << k, op="AND", setf=True)
            P.br("NZ", "kset")
    P.label("kset")
    P.w(rd="TODO", a="TODO", b="BIT", op="SUB")
    P.w(rd="T", b="K", spec="PKSET")
    # where the entries go: 3 the order stream (last pass), 1 two words (digit 0 now and
    # digit 1 to come), 2 one word
    P.mov("DSTK", 2)
    P.cmp("K", 0)
    P.br("NZ", "dk1")
    P.w(a="NC", b=2, op="AND", setf=True)
    P.mov("DSTK", 1, cond="NZ")
    P.label("dk1")
    P.cmp("TODO", 0)
    P.mov("DSTK", 3, cond="Z")
    # ---- counts -> start positions
    P.mov("SUM", 0)
    P.mov("CNT", -256)                        # bins: the low eight bits of -256 .. -1
    P.label("scan")
    P.w(a="CNT", spec="HRDS")
    P.w(rd="CNT", a="CNT", b=-1, op="SUB", setf=True)    # Z after bin 255
    P.mov("T", "hq")
    P.w(b="SUM", spec="HWR")
    P.w(rd="SUM", a="SUM", b="T", op="ADD", seq="br", cond="NZ", target="scan")
    # ---- the reader: the source area's lines (N words, 2N for two-word entries)
    P.w(rd="T", a="N", b=7, op="ADD")
    P.cmp("SRCK", 1)
    P.w(rd="T", a="T", b="N", op="ADD", cond="Z")
    P.w(rd="T", a="T", op="SAR")
    P.w(rd="T", a="T", op="SAR")
    P.w(rd="T", a="T", op="SAR")
    P.w(rd="T2", a="SRCB", op="SAR")
    P.w(rd="T2", a="T2", op="SAR")
    P.w(rd="T2", a="T2", op="SAR", spec="RDLA")
    P.w(rd="T", b="T", spec="RDNL")
    P.mov("ECNT", "N")
    # ---- to the loop for this source and destination
    P.cmp("SRCK", 0)
    P.br("NZ", "d_n0")
    P.mov("SI", 0)
    P.mov("RI", 0)
    P.cmp("DSTK", 1)
    P.w(rd="DB", a="DSTB", b=-2, op="ADD")
    P.br("Z", "L_kl_2w")
    P.cmp("DSTK", 2)
    P.w(rd="DB", a="DSTB", b=-1, op="ADD")
    P.br("Z", "L_kl_1w")
    P.w(rd="DB", a="OP", b="ordb", op="ADD")
    P.jmp("L_kl_ord")
    P.label("d_n0")
    P.cmp("DSTK", 2)
    P.w(rd="DB", a="DSTB", b=-1, op="ADD")
    P.br("NZ", "d_ord")
    P.cmp("SRCK", 1)
    P.br("Z", "L_2w_1w")
    P.jmp("L_1w_1w")
    P.label("d_ord")
    P.w(rd="DB", a="OP", b="ordb", op="ADD")
    P.cmp("SRCK", 1)
    P.br("Z", "L_2w_ord")
    P.jmp("L_1w_ord")
    for src, dst in (("kl", "2w"), ("kl", "1w"), ("kl", "ord"), ("2w", "1w"), ("2w", "ord"),
                     ("1w", "1w"), ("1w", "ord")):
        scatter(P, src, dst)
    # ---- the pass is done: the rest of the last line is dropped; areas change roles
    P.label("pass_end")
    P.w(spec="QDRAIN")
    P.mov("SRCK", "DSTK")
    P.mov("T", "SRCB")
    P.mov("SRCB", "DSTB")
    P.mov("DSTB", "T", seq="jump", target="pass")
    P.label("grpend")
    P.w(rd="OP", a="OP", b="N", op="ADD")
    P.w(rd="OP", a="OP", b="ONE", op="ADD")
    P.w(rd="G", a="G", b="ONE", op="ADD", seq="jump", target="grp")
    P.label("bend")
    P.w(spec="BDONE")
    P.label("bstop")
    P.jmp("bstop")


def scatter(P, src, dst):
    """One pass's loop: every entry to start[digit]++ (POS is that plus one)."""
    L = f"L_{src}_{dst}"
    P.label(L)
    back = L + "_rec" if src == "kl" else L
    if src == "kl":
        # the records' line addresses from a walk over the group's segments
        P.label(L + "_seg")
        P.cmp("ECNT", 0)
        P.w(rd="T", b="gfs", bmod="lo")
        P.br("Z", "pass_end")
        P.w(rd="T", a="T", b="SI", op="ADD", spec="STA")
        P.w(rd="SI", a="SI", b="ONE", op="ADD")
        P.w(note="(the entry settles)")
        P.mov("CL", "sline")
        P.w(rd="RI", b="scl", bmod="lo", setf=True)
        P.br("Z", L + "_seg")
        P.label(L + "_rec")
        P.w(rd="TK", b="qh", spec="POPK")
        P.mov("ID", "CL")
        P.w(rd="RI", a="RI", b="ONE", op="SUB", setf=True)
        P.w(rd="CL", a="CL", b="ONE", op="ADD")
    elif src == "2w":
        P.w(rd="TK", b="qh", spec="POPK")
        P.w(rd="ID", b="qh", spec="POP")
    else:
        P.w(rd="TK", b="qh", spec="POPK")
    P.w(rd="ECNT", a="ECNT", b="ONE", op="SUB", setf=(src != "kl"), spec="HRD", kk="PK")
    P.w(rd="POS", a="ONE", b="hq", op="ADD", spec="HWR")
    if dst == "2w":
        P.w(rd="T", a="POS", b="POS", op="ADD")
        P.w(rd="T", a="T", b="DB", op="ADD")
        P.w(a="T", b="TK", spec="MWR")
        P.w(rd="T", a="T", b="ONE", op="ADD")
        P.w(rd="T2", a="M14", b="ID", op="AND")
        P.w(a="T", b="T2", spec="MWR", seq="br", cond="NZ", target=back)
    else:
        P.w(rd="T", a="DB", b="POS", op="ADD")
        if dst == "1w":
            if src == "1w":
                data = "TK"
            else:
                P.w(rd="T2", a="M16", b="TK", op="AND")
                if src == "kl":
                    P.w(rd="W0", a="M14", b="ID", op="AND")
                    P.w(rd="T2", a="T2", b="W0", op="ADD")
                else:
                    P.w(rd="T2", a="T2", b="ID", op="ADD")
                data = "T2"
        else:
            if src == "kl":
                data = "ID"
            elif src == "2w":
                P.w(rd="T2", a="ID", b="recl", op="ADD")
                data = "T2"
            else:
                P.w(rd="T2", a="M14", b="TK", op="AND")
                P.w(rd="T2", a="T2", b="recl", op="ADD")
                data = "T2"
        P.w(a="T", b=data, spec="MWR", seq="br", cond="NZ", target=back)
    P.jmp(L + "_seg" if src == "kl" else "pass_end")


if __name__ == "__main__":
    global_regs = None
    P = program()
    P.org(SORT_ENTRY)
    REGS = SREG
    sort_program(P)
    REGS = REG
    words = P.assemble()
    os.makedirs(os.path.dirname(OUT_LST), exist_ok=True)
    with open(OUT_MEM, "w") as f:
        for v in words + [0] * (DEPTH - len(words)):
            f.write(f"{v:012x}\n")
    names = {v: k for k, v in P.labels.items()}
    with open(OUT_LST, "w") as f:
        for i, (word, v) in enumerate(zip(P.words, words)):
            lab = names.get(i, "")
            f.write(f"{i:4d} {v:012x} {lab:14s} {word.spec or '':8s} {word.note}\n")
    used = sum(1 for w in P.words if w.note != "(free)")
    print(f"{len(words)} microwords ({used} used)")
