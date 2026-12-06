#!/usr/bin/env python3
"""The microprogram of m68u (rtl/m68u/m68u.sv) and its dispatch table.

    tools/m68u_ucode.py      writes rtl/m68u/m68u_um0.mem .. m68u_um3.mem, m68u_dtab.mem and
                             build/m68u/listing.txt

What an instruction does is MAME's 68000 (src/devices/cpu/m68000, generated from the real chip's
micro- and nanocode); tools/sim_m68u.sh compares with it after every instruction. How long it
takes and what it does on the bus is the real chip's: every SYNC word names the real
micro-instruction it stands for (its micro address, as MAME's m68000-sdf.cpp lists them for the
instruction: tools/m68_mame_seq.py shows them), and its bus attributes are read from the real
micro- and nanocode (tools/m68_urom.py). The words between two SYNC words compute.

Rules of the machine that every routine keeps (the assembler checks the first and the last):
  - a branch or dispatch in word j sees the flags, the last result and CNT as the words up to
    j-2 left them (word j is fetched while j-1 executes); CNT counted down by j-1 is seen;
  - the dispatch to the next instruction is decided by the word that executes it, at its T1,
    and costs one clock (the word fetched behind it is dropped);
  - a SYNC word waits for its micro-instruction's T1; its own operation happens at that T1.
    A bus cycle that starts there takes its address from MAR, or from the SYNC word's own result
    when the word loads MAR (mar="res" or mar="a"). A write takes MDR at T3, four clocks later:
    MDR may still be set by the first three words after the SYNC word;
  - the data of a read arrives at the end of the micro-instruction that waits for it (stop):
    the words after that SYNC word still see the old IRC and DBIN (up to five words after a SYNC
    word that waits without starting, up to thirteen after one that starts and waits);
  - between two SYNC words there is room for seven words in a micro-instruction of two clocks,
    for fifteen in one that starts a bus cycle and waits for it (the assembler checks this on
    every straight path).

Register file: 0-7 D0-D7, 8-15 A0-A7 (A7 the supervisor stack pointer), 16 USP (unused),
17 FA (the address of the next prefetch), 18 AT, 19 DT (the source operand when it is an
immediate or a long word from memory), 20-22 T0-T2.
At the start of an instruction at address A: IRC = DBIN = the word at A+2, FA = A+4.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from m68_urom import Micro                                   # noqa: E402

OUT = os.path.join(ROOT, "build", "m68u")
MEM = os.path.join(ROOT, "rtl", "m68u")
UA = 10

FIELDS = {  # name: (lowest bit, width), as rtl/m68u/m68u.sv reads them
    "adr": (0, 10), "seq": (10, 3), "cond": (13, 5), "inv": (18, 1), "scls": (19, 5),
    "asel": (24, 3), "ca": (27, 5), "bsel": (32, 3), "cb": (35, 5), "asrc": (40, 2),
    "bsrc": (42, 4), "alu": (46, 4), "sz": (50, 2), "wdst": (52, 3),
    "mrg": (55, 1), "mar": (56, 2), "mdr": (58, 2), "flg": (60, 3), "smd": (63, 3),
    "misc": (66, 4),
}
# A SYNC word's bus attributes are one of the classes in m68u_sync.mem (scls; 0: no SYNC word),
# packed LSB first as start wr stop cap(2) fcu(2) bb irirc grp1. A dispatch's key shares the
# condition's bits (a word branches or dispatches, never both).
SYNC_BITS = ("start", "wr", "stop", "cap", "fcu", "bb", "irirc", "grp1")

NEXT, JUMP, CALL, RET, DISP, BR, CALLD, TRAP = range(8)
C_CC, C_UZ, C_UN, C_UC, C_CNT0, C_AVIA, C_IRD8, C_BIT16, C_SRCMEM, C_EAREG, C_X, C_LONG, \
    C_IRD5, C_IXL, C_ROX, C_BW, C_EAIMM, C_IRD3, C_4E7, C_SR, C_MM0 = range(21)
K_INS, K_SRC, K_DSTA, K_CTL, K_REG, K_SZ76, K_LOW, K_SHIFT = range(8)
ADD, SUB, ADDX, SUBX, AND, OR, EOR, PASSB, SEXT, NOTB, MERGEW, RSUB, SWAP, PASSA, ANDN, IOP = range(16)
SB, SW, SL, SI = range(4)
F_XNZVC, F_NZVC, F_NZ, F_XNZVCZ, F_Z, F_SHIFT, F_CCR = range(1, 8)
M_SH, M_CNT, M_SR, M_XC, M_SCLR, M_IRQSR, M_MASK, M_SCX, M_IRD, M_POP, M_MUL, M_MULN = range(1, 13)
RX = 31                                    # register file address: the register of MOVEM's mask
S_LSL, S_LSR, S_ASR, S_ROL, S_ROR, S_ROXL, S_ROXR = range(1, 8)

# register file
SP = 15
FA, AT, DT, T0, T1, T2 = 17, 18, 19, 20, 21, 22
WD = {FA: 3, AT: 4, T0: 5, T1: 6, DT: 7}   # destinations wdst names without a port

# operand names for op(): register selects by the opcode's fields
SEL = {"DX": 1, "AX": 2, "DY": 3, "AY": 4, "EA": 5, "MD": 6, "XN": 7}
ASRC = {"zero": 1, "sh": 2, "dbin": 3}
BSRC = {"dbin": 1, "opnd": 2, "inc": 3, "irc": 4, "ircs": 5, "incd": 6, "ircb": 7, "k": 8,
        "quick": 9, "ird8": 10, "sr": 11, "sh": 12, "vec": 13, "mask": 14, "iack": 15}


class Asm:
    def __init__(self):
        self.words = {}
        self.labels = {}
        self.loc = 0
        self.names = {}
        self.sclass = {}

    def org(self, a):
        self.loc = a

    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = self.loc

    def emit(self, f, comment):
        assert self.loc not in self.words, f"address {self.loc:03x} used twice ({comment})"
        f.setdefault("sz", SL)
        for k in f:
            assert k in FIELDS or k in SYNC_BITS or k in ("sync", "key"), k
        self.words[self.loc] = (f, comment)
        self.loc += 1

    def encode(self, f):
        f = dict(f)
        if f.pop("sync", 0):
            t = tuple(f.pop(k, 0) for k in SYNC_BITS)
            if t not in self.sclass:
                self.sclass[t] = len(self.sclass) + 1
                assert self.sclass[t] < 32, "more than 31 kinds of SYNC word"
            f["scls"] = self.sclass[t]
        if "key" in f:
            assert "cond" not in f
            f["cond"] = f.pop("key")
        v = 0
        for k, x in f.items():
            if isinstance(x, str):
                x = self.labels[x]
            lsb, width = FIELDS[k]
            assert 0 <= x < (1 << width), (k, x)
            v |= x << lsb
        return v


A = Asm()


def op(dst=None, a=None, b=None, alu=None, sz=SL, flg=0, mar=None, mdr=None, mrg=0, misc=0,
       smd=0, **seqf):
    """One micro-operation: dst <- a (alu) b. a, b and dst are register numbers or the names of
    SEL; a may also be one of ASRC, b one of BSRC ('k' and 'mask' as (name, value))."""
    f = dict(seqf)
    if alu is not None:
        f["alu"] = alu
    f["sz"] = sz
    a_reg = b_reg = None
    if a is not None:
        if isinstance(a, int) or a in SEL:
            a_reg = a
        else:
            f["asrc"] = ASRC[a]
    b_const = False
    if b is not None:
        if isinstance(b, tuple):
            name, v = b
            f["bsrc"] = BSRC[name]
            if name == "k":
                f["bsel"] = 0
                f["cb"] = v
                b_const = True
            else:                                  # mask: of a register
                b_reg = v
        elif isinstance(b, int) or b in SEL:
            b_reg = b
        else:
            f["bsrc"] = BSRC[b]
            if b == "opnd":
                b_reg = "EA"

    def put(side, r):
        if isinstance(r, int):
            f[side + "sel"] = 0
            f["ca" if side == "a" else "cb"] = r
        else:
            f[side + "sel"] = SEL[r]
    if a_reg is not None:
        put("a", a_reg)
    if b_reg is not None:
        put("b", b_reg)
    if dst is not None and not mrg and dst in WD:
        f["wdst"] = WD[dst]                        # written without a port
    elif dst is not None:
        if mrg:
            assert a_reg is None or a_reg == dst, "a merge needs the destination on port A"
            put("a", dst)
            f["wdst"] = 1
            f["mrg"] = 1
        elif a_reg == dst:
            f["wdst"] = 1
        elif b_reg == dst:
            f["wdst"] = 2
        elif a_reg is None:
            put("a", dst)
            f["wdst"] = 1
        elif b_reg is None and not b_const:
            put("b", dst)
            f["wdst"] = 2
        else:
            raise AssertionError(f"no port for the destination {dst}")
    if flg:
        f["flg"] = flg
    if mar:
        f["mar"] = {"res": 1, "a": 2}[mar]
    if mdr:
        f["mdr"] = {"lo": 1, "hi": 2}[mdr]
    if misc:
        f["misc"] = misc
    if smd:
        f["smd"] = smd
    return f


def w(c="", **f):
    """a word: op() fields and sequencing"""
    A.emit(f, c)


def S(ua, c="", cap=None, **f):
    """a SYNC word: begins the real micro-instruction at micro address ua (hex string)"""
    m = Micro(int(ua, 16))
    f["sync"] = 1
    f["start"] = int(m.start)
    f["wr"] = int(m.write)
    f["stop"] = int(m.stop)
    f["cap"] = (int(m.to_irc) | int(m.to_dbin) << 1) if cap is None else cap
    f["fcu"] = m.fc
    f["bb"] = int(m.bus_byte)
    f["irirc"] = int(m.ir_irc)
    f["grp1"] = int(m.grp1)
    A.names[A.loc] = ua
    A.emit(f, f"[{ua}] " + c)


def fetch():
    """the prefetch's address: MAR <- FA, FA <- FA + 2 (put into the SYNC word that starts it)"""
    return op(FA, FA, ("k", 2), ADD, mar="a")


label = A.label


def j(target, **f):
    """an operation word that jumps on"""
    w("", seq=JUMP, adr=target, **f)


def table(name, base, entries, n=16):
    """a dispatch table of n words at base (None: the next free n-word boundary): entries
    maps a key to a function writing that entry's first word (it jumps on itself if it needs
    more); missing keys trap. The code goes on after the table."""
    if base is None:
        base = A.loc + (n - A.loc % n) % n
    A.org(base)
    label(name)
    for k in range(n):
        A.org(base + k)
        if k in entries:
            entries[k]()
        else:
            w("not built", seq=TRAP)
    A.org(base + n)


# the source operand modes as the K_SRC key numbers them
M_DN, M_AN, M_AI, M_PI, M_PD, M_D16, M_D8 = range(7)
M_AW, M_AL, M_PCD, M_PCX, M_IMM = 8, 9, 10, 11, 12
# MOVE's destination modes as K_DSTA numbers them, the control modes as K_CTL does
D_AI, D_PI, D_PD, D_D16, D_D8, D_AW, D_AL = range(7)
X_AI, X_D16, X_D8, X_AW, X_AL, X_PCD, X_PCX = range(7)


def program():
    # ================================================================ reset and interrupt
    # Reset (address 0): MAME's state_reset - SSP from 0, PC from 4, then the prefetch.
    A.org(0)
    S("002", "reset: fx68k runs a cleared micro-instruction first", seq=JUMP, adr="RST")
    A.org(2)
    S("1c4", "interrupt: T0 <- SR, AT <- the return address", **op(T0, None, "sr", PASSB),
      seq=JUMP, adr="IRQ")
    # ================================================================ the dispatch tables
    data_bw = dict(sz=SI, flg=F_NZ, mdr="lo")      # MDR <- the operand, with MOVE's flags
    data_hi = dict(flg=F_NZ, mdr="hi")
    smds = (S_ASR, S_LSL, S_LSR, S_LSL, S_ROXR, S_ROXL, S_ROR, S_ROL)
    def rbw_ai():
        S("006", "(An)", **op(AT, "AY", None, PASSA, mar="a"), seq=JUMP, adr="RBW_W024")
    def rbw_pi():
        S("21c", "(An)+", **op(AT, "AY", None, PASSA, mar="a"), seq=JUMP, adr="RBW_PI")
    def rbw_pd():
        S("103", "-(An)", **op("AY", "AY", "inc", SUB, sz=SI, mar="res"), seq=JUMP, adr="RBW_PD")
    def rbw_d16():
        S("1c2", "d16(An)", **fetch(), seq=JUMP, adr="RBW_D16")
    def rbw_d8():
        S("1e3", "d8(An,Xn)", **op(T0, "AY", "ircb", ADD), seq=JUMP, adr="RBW_X")
    def rbw_aw():
        S("00a", "abs.W", **fetch(), seq=JUMP, adr="RBW_AW")
    def rbw_al():
        S("1e2", "abs.L", **fetch(), seq=JUMP, adr="RBW_AL")
    def rbw_pcd():
        S("1c2", "d16(PC)", **fetch(), seq=JUMP, adr="RBW_PCD")
    def rbw_pcx():
        S("1e3", "d8(PC,Xn)", **op(T0, FA, "ircb", ADD), seq=JUMP, adr="RBW_PCX")
    def rbw_imm():
        S("0ea", "#imm", **fetch(), seq=JUMP, adr="RBW_IMM")
    def ret():
        w("a register", seq=RET)
    def rl_ai():
        S("00b", "(An)", **op(AT, "AY", None, PASSA, mar="a"), seq=JUMP, adr="RL_AI")
    def rl_pi():
        S("00f", "(An)+", **op(AT, "AY", None, PASSA, mar="a"), seq=JUMP, adr="RL_PI")
    def rl_pd():
        S("179", "-(An)", **op("AY", "AY", ("k", 4), SUB, mar="res"), seq=JUMP, adr="RL_PD")
    def rl_d16():
        S("1c6", "d16(An)", **fetch(), seq=JUMP, adr="RL_D16")
    def rl_d8():
        S("1e7", "d8(An,Xn)", **op(T0, "AY", "ircb", ADD), seq=JUMP, adr="RL_X")
    def rl_aw():
        S("00e", "abs.W", **fetch(), seq=JUMP, adr="RL_AW")
    def rl_al():
        S("1e6", "abs.L", **fetch(), seq=JUMP, adr="RL_AL")
    def rl_pcd():
        S("1c6", "d16(PC)", **fetch(), seq=JUMP, adr="RL_PCD")
    def rl_pcx():
        S("1e7", "d8(PC,Xn)", **op(T0, FA, "ircb", ADD), seq=JUMP, adr="RL_PCX")
    def rl_imm():
        S("0a7", "#imm", **fetch(), seq=JUMP, adr="RL_IMM")

    A.org(0x10)
    table("RBW", None, {M_DN: ret, M_AN: ret, M_AI: rbw_ai, M_PI: rbw_pi, M_PD: rbw_pd, M_D16: rbw_d16,
                        M_D8: rbw_d8, M_AW: rbw_aw, M_AL: rbw_al, M_PCD: rbw_pcd, M_PCX: rbw_pcx,
                        M_IMM: rbw_imm})
    table("RL", None, {M_DN: ret, M_AN: ret, M_AI: rl_ai, M_PI: rl_pi, M_PD: rl_pd, M_D16: rl_d16,
                       M_D8: rl_d8, M_AW: rl_aw, M_AL: rl_al, M_PCD: rl_pcd, M_PCX: rl_pcx,
                       M_IMM: rl_imm})
    table("MWR", None, {
        D_AI: lambda: S("2fa", "(An)", **op(None, "MD", "opnd", PASSB, mar="a", **data_bw),
                        seq=JUMP, adr="MW_AI"),
        D_PI: lambda: S("2fe", "(An)+", **op(None, "MD", "opnd", PASSB, mar="a", **data_bw),
                        seq=JUMP, adr="MW_PI"),
        D_PD: lambda: S("2f8", "-(An)", **fetch(), seq=JUMP, adr="MW_PD"),
        D_D16: lambda: S("2da", "d16(An)", **fetch(), seq=JUMP, adr="MWR_D16"),
        D_D8: lambda: S("1eb", "d8(An,Xn)", **op(T0, "MD", "ircb", ADD), seq=JUMP, adr="MWR_X"),
        D_AW: lambda: S("2d9", "abs.W", **fetch(), seq=JUMP, adr="MW_AW"),
        D_AL: lambda: S("1ea", "abs.L", **fetch(), seq=JUMP, adr="MWR_AL"),
    }, n=8)
    table("MWM", None, {
        D_AI: lambda: S("3ab", "(An)", **op(None, "MD", "opnd", PASSB, mar="a", **data_bw),
                        seq=JUMP, adr="MW_AI"),
        D_PI: lambda: S("3af", "(An)+", **op(None, "MD", "opnd", PASSB, mar="a", **data_bw),
                        seq=JUMP, adr="MW_PI"),
        D_PD: lambda: S("38b", "-(An)", **fetch(), seq=JUMP, adr="MW_PD"),
        D_D16: lambda: S("38a", "d16(An)", **fetch(), seq=JUMP, adr="MWM_D16"),
        D_D8: lambda: S("298", "d8(An,Xn)", **op(T0, "MD", "ircb", ADD), seq=JUMP, adr="MWM_X"),
        D_AW: lambda: S("388", "abs.W", **fetch(), seq=JUMP, adr="MW_AW"),
        D_AL: lambda: S("32b", "abs.L", **fetch(), seq=JUMP, adr="MWM_AL"),
    }, n=8)
    table("MLR", None, {
        D_AI: lambda: S("2f9", "(An): high half", **op(None, "MD", "EA", PASSB, mar="a", **data_hi),
                        seq=JUMP, adr="MLR_AI"),
        D_PI: lambda: S("2fd", "(An)+: high half", **op(None, "MD", "EA", PASSB, mar="a", **data_hi),
                        seq=JUMP, adr="MLR_PI"),
        D_PD: lambda: S("2fc", "-(An)", **fetch(), seq=JUMP, adr="MLR_PD"),
        D_D16: lambda: S("2de", "d16(An)", **fetch(), seq=JUMP, adr="MLR_D16"),
        D_D8: lambda: S("1ef", "d8(An,Xn)", **op(T0, "MD", "ircb", ADD), seq=JUMP, adr="MLR_X"),
        D_AW: lambda: S("2dd", "abs.W", **fetch(), seq=JUMP, adr="MLR_AW"),
        D_AL: lambda: S("1ee", "abs.L", **fetch(), seq=JUMP, adr="MLR_AL"),
    }, n=8)
    table("MLM", None, {
        D_AI: lambda: S("3a9", "(An): the high half", **op(None, "MD", None, PASSA, mar="a"),
                        seq=JUMP, adr="MLM_AI"),
        D_PI: lambda: S("3ad", "(An)+: the high half", **op(None, "MD", None, PASSA, mar="a"),
                        seq=JUMP, adr="MLM_PI"),
        D_PD: lambda: S("38f", "-(An)", **fetch(), seq=JUMP, adr="MLM_PD"),
        D_D16: lambda: S("38e", "d16(An)", **fetch(), seq=JUMP, adr="MLM_D16"),
        D_D8: lambda: S("29c", "d8(An,Xn)", **op(T0, "MD", "ircb", ADD), seq=JUMP, adr="MLM_X"),
        D_AW: lambda: S("38c", "abs.W", **fetch(), seq=JUMP, adr="MLM_AW"),
        D_AL: lambda: S("30f", "abs.L", **fetch(), seq=JUMP, adr="MLM_AL"),
    }, n=8)
    table("SHT", None, {k: (lambda k=k: S("2d3", "one bit", smd=smds[k], sz=SI, seq=JUMP, adr=f"SHN{k}"))
                        for k in range(8)}, n=8)
    table("SHM", None, {k: (lambda k=k: w("one bit", smd=smds[k], sz=SI, seq=RET)) for k in range(8)}, n=8)
    table("JMPT", None, {
        X_AI: lambda: S("255", **op(FA, "AY", ("k", 2), ADD, mar="a"), seq=JUMP, adr="B"),
        X_D16: lambda: S("2b4", **op(T0, "AY", "ircs", ADD), seq=JUMP, adr="JMP_0C5"),
        X_D8: lambda: S("1f7", **op(T0, "AY", "ircb", ADD), seq=JUMP, adr="JMP_X"),
        X_AW: lambda: S("297", **op(T0, None, "ircs", PASSB), seq=JUMP, adr="JMP_2B3W"),
        X_AL: lambda: S("1f6", **fetch(), seq=JUMP, adr="JMP_AL"),
        X_PCD: lambda: S("2b4", **op(T0, FA, "ircs", ADD), seq=JUMP, adr="JMP_PCD"),
        X_PCX: lambda: S("1f7", **op(T0, FA, "ircb", ADD), seq=JUMP, adr="JMP_PCX"),
    }, n=8)
    table("JSRT", None, {
        X_AI: lambda: S("273", "fetch at An", **op(T0, "AY", ("k", 2), ADD, mar="a"), seq=JUMP, adr="JSR_AI"),
        X_D16: lambda: S("2b0", **op(T0, "AY", "ircs", ADD), seq=JUMP, adr="JSR_274"),
        X_D8: lambda: S("1f3", **op(T0, "AY", "ircb", ADD), seq=JUMP, adr="JSR_X"),
        X_AW: lambda: S("293", **op(T0, None, "ircs", PASSB), seq=JUMP, adr="JSR_AW"),
        X_AL: lambda: S("1f2", **fetch(), seq=JUMP, adr="JSR_AL"),
        X_PCD: lambda: S("2b0", **op(T0, FA, "ircs", ADD), seq=JUMP, adr="JSR_PCD"),
        X_PCX: lambda: S("1f3", **op(T0, FA, "ircb", ADD), seq=JUMP, adr="JSR_PCX"),
    }, n=8)
    table("LEAT", None, {
        X_AI: lambda: S("2f1", **fetch(), seq=JUMP, adr="LEA_AI"),
        X_D16: lambda: S("2f2", **fetch(), seq=JUMP, adr="LEA_D16"),
        X_D8: lambda: S("1fb", **op(T0, "AY", "ircb", ADD), seq=JUMP, adr="LEA_X"),
        X_AW: lambda: S("275", **fetch(), seq=JUMP, adr="LEA_AW"),
        X_AL: lambda: S("3e4", **fetch(), seq=JUMP, adr="LEA_AL"),
        X_PCD: lambda: S("2f2", **fetch(), seq=JUMP, adr="LEA_PCD"),
        X_PCX: lambda: S("1fb", **op(T0, FA, "ircb", ADD), seq=JUMP, adr="LEA_PCX"),
    }, n=8)
    table("PEAT", None, {
        X_AI: lambda: S("17c", **fetch(), seq=JUMP, adr="PEA_AI"),
        X_D16: lambda: S("17d", **fetch(), seq=JUMP, adr="PEA_D16"),
        X_AW: lambda: S("178", **fetch(), seq=JUMP, adr="PEA_AW"),
        X_AL: lambda: S("1fa", **fetch(), seq=JUMP, adr="PEA_AL"),
        X_PCD: lambda: S("17d", **fetch(), seq=JUMP, adr="PEA_PCD"),
    }, n=8)
    table("T4E7", None, {
        1: lambda: j("B"),
        3: lambda: j("E_RTE"),
        5: lambda: j("E_RTS"),
    }, n=8)
    table("EXGT", None, {
        1: lambda: w("EXG Dx,Dy or Ax,Ay", seq=BR, cond=C_IRD3, adr="EXG_AA"),
        2: lambda: j("EXG_DD"),
    }, n=4)
    table("IMMSRT", None, {
        0: lambda: S("321", "CCR", **op(None, None, T1, PASSB, flg=F_CCR), seq=JUMP, adr="SR_1E1"),
        1: lambda: S("321", "SR", **op(None, None, T1, PASSB, misc=M_SR), seq=JUMP, adr="SR_1E1"),
    }, n=4)
    label("RST")
    S("002", "rstp3")
    S("296")
    S("27e", **op(None, None, ("k", 0), PASSB, flg=F_CCR))       # CCR <- 0
    S("27f", **op(FA, None, ("k", 0), PASSB))
    S("2fb", "read 0", **fetch())
    S("2ff", "read 2", **fetch())
    w("SP <- word 0 << 16", **op(SP, None, "dbin", SWAP))
    S("300", "read 4", **fetch())
    w("SP |= word 2", **op(SP, SP, "dbin", MERGEW))
    S("11e", "read 6", **fetch())
    w("AT <- word 4 << 16", **op(AT, None, "dbin", SWAP))
    S("2b7", "the first fetch at PC", **op(AT, AT, "dbin", MERGEW, mar="res"))
    w("FA <- PC + 2", **op(FA, AT, ("k", 2), ADD))
    S("11c")
    j("B")

    # The interrupt (address 2, from the dispatch): MAME's state_interrupt. The return address
    # is the next instruction's (FA - 4); the old SR is pushed after it.
    label("IRQ")
    w("AT <- FA - 4", **op(AT, FA, ("k", 4), SUB))
    S("234", "S, no T, the level", misc=M_IRQSR)
    w("MDR <- PC low", **op(None, AT, None, PASSA, mdr="lo"))
    S("235")
    w("MAR <- SP - 2", **op(None, SP, ("k", 2), SUB, mar="res"))
    w("SP <- SP - 6", **op(SP, SP, ("k", 6), SUB))
    S("0eb", "push the PC's low half")
    w("the acknowledge's address", **op(None, None, "iack", PASSB, mar="res"))
    S("236", "acknowledge")
    w("MDR <- the old SR", **op(None, T0, None, PASSA, mdr="lo"))
    w("", **op(None, SP, None, PASSA, mar="a"))
    S("118")
    w("the vector's address (autovector or the byte read)", **op(T1, None, "vec", PASSB))
    S("292")
    S("360", "push SR")
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("0ef", "push the PC's high half", **op(None, AT, None, PASSA, mdr="hi"))
    w("", **op(None, T1, None, PASSA, mar="a"))
    S("367", "the vector's high half")
    w("", **op(None, T1, ("k", 2), ADD, mar="res"))
    S("11a", "... its low half")
    w("AT <- the high half << 16", **op(AT, None, "dbin", SWAP))
    S("2b7", "fetch at the vector", **op(AT, AT, "dbin", MERGEW, mar="res"))
    w("", **op(FA, AT, ("k", 2), ADD))
    S("11c")
    j("B")

    # ================================================================ the end of most instructions
    label("B")
    S("363", "fetch; IR <- IRC", **fetch())
    S("34c", "the next instruction", seq=DISP, key=K_INS)
    label("E_TRAP")
    w("not built", seq=TRAP)

    # ================================================================ source operand, byte or word
    # The operand to DBIN (memory), or nothing to do (Dn, An: the tail reads the register),
    # or DT (an immediate). AT keeps the operand's address (for read-modify-write).











    label("RBW_PI")
    w("An += size", **op("AY", "AY", "inc", ADD, sz=SI))
    S("21d", seq=RET)
    label("RBW_PD")
    w("", **op(AT, "AY", None, PASSA))
    S("17b", seq=RET)
    label("RBW_D16")
    w("AT <- An + d16", **op(AT, "AY", "ircs", ADD, mar="res"))
    label("RBW_R")
    S("02a")
    label("RBW_W024")
    S("024", seq=RET)
    label("RBW_PCD")
    w("the extension word's address + d16", **op(T0, FA, "ircs", ADD))
    w("", **op(AT, T0, ("k", 4), SUB, mar="res"))
    j("RBW_R")
    label("RBW_PCX")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("RBW_X")                    # T0 = base + d8; the index from IRC [15:12]
    w("a long index?", seq=BR, cond=C_IXL, adr="RBW_XL")
    w("T1 <- the index, a word", **op(T1, None, "XN", SEXT, sz=SW))
    j("RBW_X2")
    label("RBW_XL")
    w("T1 <- the index, long", **op(T1, None, "XN", PASSB))
    label("RBW_X2")
    S("3e2", **fetch())
    w("AT <- T0 + index", **op(AT, T0, T1, ADD, mar="res"))
    S("120", seq=JUMP, adr="RBW_R")
    label("RBW_AW")
    w("", **op(AT, None, "ircs", PASSB, mar="res"))
    S("004", seq=RET)
    label("RBW_AL")
    w("the high half", **op(AT, None, "irc", SWAP))
    S("009", **fetch())
    w("... and the low", **op(AT, AT, "dbin", MERGEW, mar="res"))
    S("004", seq=RET)
    label("RBW_IMM")
    w("DT <- the immediate", **op(DT, None, "irc", PASSB), seq=RET)

    # ================================================================ source operand, long
    # The high half to DT (DT <- {high, 0}); the low half is in DBIN when the routine returns
    # (the tail merges it). AT keeps the address of the high half.










    label("RL_AI")
    w("the low half's address", **op(None, AT, ("k", 2), ADD, mar="res"))
    label("RL_005")
    S("005")
    w("DT <- the high half << 16", **op(DT, None, "dbin", SWAP), seq=RET)
    label("RL_PI")
    w("", **op(None, AT, ("k", 2), ADD, mar="res"))
    S("21a")
    w("", **op(DT, None, "dbin", SWAP))
    w("An += 4", **op("AY", "AY", ("k", 4), ADD))
    S("21b", seq=RET)
    label("RL_PD")
    w("", **op(AT, "AY", None, PASSA))
    S("17a")
    w("", **op(None, AT, ("k", 2), ADD, mar="res"))
    j("RL_005")
    label("RL_D16")
    w("AT <- An + d16", **op(AT, "AY", "ircs", ADD, mar="res"))
    label("RL_R")
    S("00c")
    w("", **op(None, AT, ("k", 2), ADD, mar="res"))
    S("026")
    w("DT <- the high half << 16", **op(DT, None, "dbin", SWAP), seq=RET)
    label("RL_PCD")
    w("the extension word's address + d16", **op(T0, FA, "ircs", ADD))
    w("", **op(AT, T0, ("k", 4), SUB, mar="res"))
    j("RL_R")
    label("RL_PCX")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("RL_X")
    w("a long index?", seq=BR, cond=C_IXL, adr="RL_XL")
    w("T1 <- the index, a word", **op(T1, None, "XN", SEXT, sz=SW))
    j("RL_X2")
    label("RL_XL")
    w("T1 <- the index, long", **op(T1, None, "XN", PASSB))
    label("RL_X2")
    S("3e6", **fetch())
    w("AT <- T0 + index", **op(AT, T0, T1, ADD, mar="res"))
    S("124", seq=JUMP, adr="RL_R")
    label("RL_AW")
    w("", **op(AT, None, "ircs", PASSB, mar="res"))
    label("RL_008")
    S("008")
    w("", **op(None, AT, ("k", 2), ADD, mar="res"))
    j("RL_005")
    label("RL_AL")
    w("the high half", **op(AT, None, "irc", SWAP))
    S("00d", **fetch())
    w("... and the low", **op(AT, AT, "dbin", MERGEW, mar="res"))
    j("RL_008")
    label("RL_IMM")
    w("DT <- the high half << 16", **op(DT, None, "irc", SWAP))
    S("0ea", **fetch())
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW), seq=RET)

    def src_bw():
        w("the source operand", seq=CALLD, key=K_SRC, adr="RBW")

    def src_l():
        w("the source operand", seq=CALLD, key=K_SRC, adr="RL")

    def merge_dt(skip):
        """DT <- its high half and DBIN, when the long source came from memory"""
        w("from memory?", seq=BR, cond=C_SRCMEM, inv=1, adr=skip)
        w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))

    # ================================================================ MOVE to Dn, MOVEA
    label("E_MOVE_D_BW")              # 121 27a / 29b 34c
    src_bw()
    S("29b", **fetch())
    w("Dn <- the operand", **op("MD", None, "opnd", PASSB, sz=SI, flg=F_NZ, mrg=1))
    S("34c", seq=DISP, key=K_INS)

    label("E_MOVE_D_L")               # 129 278 / 29f 36f
    src_l()
    S("29f", **fetch())
    merge_dt("MOVE_D_L1")
    label("MOVE_D_L1")
    w("Dn <- the operand", **op("MD", None, "EA", PASSB, flg=F_NZ))
    S("36f", seq=DISP, key=K_INS)

    label("E_MOVEA_W")                # 279 278 / 158 34c
    src_bw()
    S("158", **fetch())
    w("An <- the operand, sign-extended", **op("MD", None, "opnd", SEXT, sz=SW))
    S("34c", seq=DISP, key=K_INS)

    label("E_MOVEA_L")                # 129 278 / 29f 36f
    src_l()
    S("29f", **fetch())
    merge_dt("MOVEA_L1")
    label("MOVEA_L1")
    w("An <- the operand", **op("MD", None, "EA", PASSB))
    S("36f", seq=DISP, key=K_INS)

    # ================================================================ MOVE to memory
    # The source first; then the destination by MOVE's destination mode, in one of four
    # tables: byte/word or long, source a register or immediate (R) or memory (M).
    label("E_MOVE_M_BW")
    src_bw()
    w("a memory source?", seq=BR, cond=C_SRCMEM, adr="MOVE_MBW_M")
    w("", seq=DISP, key=K_DSTA, adr="MWR")
    label("MOVE_MBW_M")
    w("", seq=DISP, key=K_DSTA, adr="MWM")
    label("E_MOVE_M_L")
    src_l()
    w("a memory source?", seq=BR, cond=C_SRCMEM, adr="MOVE_ML_M")
    w("", seq=DISP, key=K_DSTA, adr="MLR")
    label("MOVE_ML_M")
    w("MDR <- the high half (most destinations write it first)", **op(None, DT, None, PASSA, mdr="hi"))
    w("", seq=DISP, key=K_DSTA, adr="MLM")


    # byte/word, a register or immediate source (the operand: register, DT)
    # byte/word, a memory source (the operand in DBIN)
    label("MW_AI")
    S("025", **fetch())
    S("34c", seq=DISP, key=K_INS)
    label("MW_PI")
    w("An += size", **op("MD", "MD", "incd", ADD, sz=SI))
    S("349", **fetch(), seq=DISP, key=K_INS)
    label("MW_PD")
    w("the operand first (MOVE An,-(An) writes An as it was)", **op(None, None, "opnd", PASSB, **data_bw))
    w("An -= size", **op("MD", "MD", "incd", SUB, sz=SI, mar="res"))
    S("34b", seq=DISP, key=K_INS)
    label("MWR_D16")
    w("", **op(None, "MD", "ircs", ADD, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    S("2db", seq=JUMP, adr="B")
    label("MWM_D16")
    w("", **op(None, "MD", "ircs", ADD, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    label("MW_389")
    S("389", seq=JUMP, adr="B")
    label("MWR_X")
    w("a long index?", seq=BR, cond=C_IXL, adr="MWR_XL")
    w("", **op(T1, None, "XN", SEXT, sz=SW))
    j("MWR_X2")
    label("MWR_XL")
    w("", **op(T1, None, "XN", PASSB))
    label("MWR_X2")
    S("109", **fetch())
    w("", **op(None, T0, T1, ADD, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    S("128")
    S("2db", seq=JUMP, adr="B")
    label("MWM_X")
    w("a long index?", seq=BR, cond=C_IXL, adr="MWM_XL")
    w("", **op(T1, None, "XN", SEXT, sz=SW))
    j("MWM_X2")
    label("MWM_XL")
    w("", **op(T1, None, "XN", PASSB))
    label("MWM_X2")
    S("101", **fetch())
    w("", **op(None, T0, T1, ADD, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    S("028", seq=JUMP, adr="MW_389")
    label("MW_AW")
    w("", **op(None, None, "ircs", PASSB, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    j("MW_389")
    label("MWR_AL")
    w("the address's high half", **op(T0, None, "irc", SWAP))
    S("2bb", **fetch())
    w("", **op(None, T0, "dbin", MERGEW, mar="res"))
    w("", **op(None, None, "opnd", PASSB, **data_bw))
    j("MW_389")
    label("MWM_AL")                   # the address's low half arrives in DBIN: keep the operand
    w("T1 <- the operand", **op(T1, None, "dbin", PASSB, sz=SI, flg=F_NZ))
    w("the address's high half", **op(T0, None, "irc", SWAP))
    S("32e", "write at {IRC, DBIN}", **op(None, T0, "dbin", MERGEW, mar="res"))
    w("", **op(None, T1, None, PASSA, mdr="lo"))
    S("1e1", **fetch(), seq=JUMP, adr="B")

    # long, a register or immediate source (the operand: the register or DT)
    # long, a memory source (the operand: DT's high half, DBIN the low)
    label("MLR_AI")                   # 2f9 23f 258
    w("", **op(None, "MD", ("k", 2), ADD, mar="res"))
    S("23f", "the low half", **op(None, None, "EA", PASSB, mdr="lo"))
    S("258", **fetch(), seq=DISP, key=K_INS)
    label("MLR_PI")                   # 2fd 23c 23d
    w("", **op(None, "MD", ("k", 2), ADD, mar="res"))
    S("23c", "the low half", **op(None, None, "EA", PASSB, mdr="lo"))
    w("An += 4", **op("MD", "MD", ("k", 4), ADD))
    S("23d", **fetch(), seq=DISP, key=K_INS)
    label("MLR_PD")                   # 2fc 23e 34b: the low half first, at An - 2
    w("the operand first (MOVE.L An,-(An) writes An as it was)", **op(T1, None, "EA", PASSB, flg=F_NZ, mdr="lo"))
    w("", **op("MD", "MD", ("k", 2), SUB, mar="res"))
    S("23e")
    w("", **op("MD", "MD", ("k", 2), SUB, mar="res"))
    S("34b", "the high half", **op(None, T1, None, PASSA, mdr="hi"), seq=DISP, key=K_INS)
    label("MLR_D16")                  # 2de 2be 2df 258
    w("", **op(T0, "MD", "ircs", ADD, mar="res"))
    w("", **op(None, None, "EA", PASSB, **data_hi))
    label("MLR_2BE")
    S("2be")
    w("", **op(None, T0, ("k", 2), ADD, mar="res"))
    S("2df", **op(None, None, "EA", PASSB, mdr="lo"))
    S("258", **fetch(), seq=DISP, key=K_INS)
    label("MLR_X")
    w("a long index?", seq=BR, cond=C_IXL, adr="MLR_XL")
    w("", **op(T1, None, "XN", SEXT, sz=SW))
    j("MLR_X2")
    label("MLR_XL")
    w("", **op(T1, None, "XN", PASSB))
    label("MLR_X2")
    S("105", **fetch())
    w("", **op(T0, T0, T1, ADD, mar="res"))
    w("", **op(None, None, "EA", PASSB, **data_hi))
    S("12c", seq=JUMP, adr="MLR_2BE")
    label("MLR_AW")                   # 2dd 2ba 348 363 34c
    w("", **op(T0, None, "ircs", PASSB, mar="res"))
    w("", **op(None, None, "EA", PASSB, **data_hi))
    label("MLR_2BA")
    S("2ba")
    w("", **op(None, T0, ("k", 2), ADD, mar="res"))
    S("348", **op(None, None, "EA", PASSB, mdr="lo"), seq=JUMP, adr="B")
    label("MLR_AL")                   # 1ee 2bf 2ba 348 363 34c
    w("", **op(T0, None, "irc", SWAP))
    S("2bf", **fetch())
    w("", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(None, None, "EA", PASSB, **data_hi))
    j("MLR_2BA")

    label("MLM_AI")                   # 3a9 3aa 025 34c
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("", **op(None, "MD", ("k", 2), ADD, mar="res"))
    S("3aa", "the low half", **op(None, DT, None, PASSA, mdr="lo"), seq=JUMP, adr="MW_AI")
    label("MLM_PI")                   # 3ad 3ae 349
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("", **op(None, "MD", ("k", 2), ADD, mar="res"))
    S("3ae", "the low half", **op(None, DT, None, PASSA, mdr="lo"))
    w("An += 4", **op("MD", "MD", ("k", 4), ADD))
    S("349", **fetch(), seq=DISP, key=K_INS)
    label("MLM_PD")                   # 38f 34a 34b
    w("", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("", **op("MD", "MD", ("k", 2), SUB, mar="res"))
    w("", **op(None, DT, None, PASSA, mdr="lo"))
    S("34a")
    w("", **op("MD", "MD", ("k", 2), SUB, mar="res"))
    S("34b", "the high half", **op(None, DT, None, PASSA, mdr="hi"), seq=DISP, key=K_INS)
    label("MLM_D16")                  # 38e 32f 348 363 34c
    w("", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("", **op(T0, "MD", "ircs", ADD, mar="res"))
    w("", **op(None, DT, None, PASSA, mdr="hi"))
    label("MLM_32F")
    S("32f")
    w("", **op(None, T0, ("k", 2), ADD, mar="res"))
    S("348", **op(None, DT, None, PASSA, mdr="lo"), seq=JUMP, adr="B")
    label("MLM_X")
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("a long index?", seq=BR, cond=C_IXL, adr="MLM_XL")
    w("", **op(T1, None, "XN", SEXT, sz=SW))
    j("MLM_X2")
    label("MLM_XL")
    w("", **op(T1, None, "XN", PASSB))
    label("MLM_X2")
    S("10d", **fetch())
    w("", **op(T0, T0, T1, ADD, mar="res"))
    w("", **op(None, DT, None, PASSA, mdr="hi"))
    S("02c", seq=JUMP, adr="MLM_32F")
    label("MLM_AW")
    w("", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("", **op(T0, None, "ircs", PASSB, mar="res"))
    w("", **op(None, DT, None, PASSA, mdr="hi"))
    j("MLM_32F")
    label("MLM_AL")                   # 30f 329 32a 1e1 363 34c
    w("", **op(DT, DT, "dbin", MERGEW, flg=F_NZ))
    w("the address's high half", **op(T0, None, "irc", SWAP))
    w("", **op(None, DT, None, PASSA, mdr="hi"))
    S("329", "write at {IRC, DBIN}", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(None, T0, ("k", 2), ADD, mar="res"))
    S("32a", "the low half", **op(None, DT, None, PASSA, mdr="lo"))
    S("1e1", **fetch(), seq=JUMP, adr="B")

    # ================================================================ ADD SUB AND OR CMP <ea>,Dn
    # The instruction's operation (IOP) and flags come from the opcode; CMP writes nothing.
    label("E_OPD_BW")                 # 1c1 27a / 1c3 27a; CMP 1d1 23a / 1d3 23a
    src_bw()
    S("1c3", **fetch())
    w("Dn <- Dn op operand", **op("DX", "DX", "opnd", IOP, sz=SI, flg=1, mrg=1))
    S("27a", seq=DISP, key=K_INS)

    label("E_OPD_L")                  # 1c5 3c0 25e 25d / 1cb 25c 25d
    src_l()
    S("1cb", **fetch())
    w("from memory?", seq=BR, cond=C_SRCMEM, adr="OPD_L_M")
    w("Dn <- Dn op operand", **op("DX", "DX", "EA", IOP, flg=1))
    S("3c0")
    S("25e")
    S("25d", seq=DISP, key=K_INS)
    label("OPD_L_M")
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))
    w("Dn <- Dn op operand", **op("DX", "DX", "EA", IOP, flg=1))
    S("25c")
    S("25d", seq=DISP, key=K_INS)

    label("E_CMP_L")                  # 1d5 173 08d / 1d7 172 08d
    src_l()
    S("1d7", **fetch())
    merge_dt("CMP_L1")
    label("CMP_L1")
    w("compare", **op(None, "DX", "EA", IOP, flg=1))
    S("172")
    S("08d", seq=DISP, key=K_INS)

    label("E_ADDA_W")                 # ADDA.W, SUBA.W: 1c9 3c8 25f 25d / 1c7 ...
    src_bw()
    S("1c7", **fetch())
    w("the source sign-extended", **op(T0, None, "opnd", SEXT, sz=SW))
    w("An <- An op it", **op("AX", "AX", T0, IOP))
    S("3c8")
    S("25f")
    S("25d", seq=DISP, key=K_INS)

    label("E_ADDA_L")                 # 1c5 3c0 25e 25d / 1cb 25c 25d
    src_l()
    S("1cb", **fetch())
    w("from memory?", seq=BR, cond=C_SRCMEM, adr="ADDA_L_M")
    w("An <- An op operand", **op("AX", "AX", "EA", IOP))
    S("3c0")
    S("25e")
    S("25d", seq=DISP, key=K_INS)
    label("ADDA_L_M")
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))
    w("An <- An op operand", **op("AX", "AX", "EA", IOP))
    S("25c")
    S("25d", seq=DISP, key=K_INS)

    label("E_CMPA_W")                 # 1d9 174 08d / 1cf 174 08d
    src_bw()
    S("1cf", **fetch())
    w("the source sign-extended", **op(T0, None, "opnd", SEXT, sz=SW))
    w("compare", **op(None, "AX", T0, IOP, flg=1))
    S("174")
    S("08d", seq=DISP, key=K_INS)

    label("E_CMPA_L")                 # 1d5 173 08d / 1d7 172 08d
    src_l()
    S("1d7", **fetch())
    merge_dt("CMPA_L1")
    label("CMPA_L1")
    w("compare", **op(None, "AX", "EA", IOP, flg=1))
    S("172")
    S("08d", seq=DISP, key=K_INS)

    # ================================================================ read-modify-write tails
    # The operand is read (src routines, AT its address); the result goes back to AT.
    def rmw_bw(pf, b, comment):
        """[pf: fetch, IR <- IRC] [38d: write]: T0 <- operand op b"""
        S(pf, comment, **fetch())
        w("", **op(T0, "dbin", b, IOP, sz=SI, flg=1))
        w("", **op(None, AT, None, PASSA, mar="a"))
        w("", **op(None, T0, None, PASSA, mdr="lo"))
        S("38d", seq=DISP, key=K_INS)

    def rmw_l(pf, wr2, b, comment):
        """[pf: fetch] [wr2: the low half to AT + 2] [38d: the high half to AT]"""
        S(pf, comment, **fetch())
        w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))
        w("", **op(T0, DT, b, IOP, flg=1))
        w("", **op(None, AT, ("k", 2), ADD, mar="res"))
        w("", **op(None, T0, None, PASSA, mdr="lo"))
        S(wr2)
        w("", **op(None, AT, None, PASSA, mar="a"))
        S("38d", **op(None, T0, None, PASSA, mdr="hi"), seq=DISP, key=K_INS)

    def rmw_l_unary(pf, wr2, comment):
        S(pf, comment, **fetch())
        w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))
        w("", **op(T0, "zero", DT, IOP, flg=1))
        w("", **op(None, AT, ("k", 2), ADD, mar="res"))
        w("", **op(None, T0, None, PASSA, mdr="lo"))
        S(wr2)
        w("", **op(None, AT, None, PASSA, mar="a"))
        S("38d", **op(None, T0, None, PASSA, mdr="hi"), seq=DISP, key=K_INS)

    # ================================================================ Dn,<ea>: ADD SUB AND OR EOR to memory
    # and the register forms that share these opcodes: ADDX SUBX (Dn), EOR Dn,Dn, EXG
    for ln in ("OR", "SUB", "EOR", "AND", "ADD"):
        label(f"E_{ln}M_BW")
        w("a register EA?", seq=BR, cond=C_EAREG, adr=f"{ln}M_R_BW")
        j("OPM_BW")
        label(f"E_{ln}M_L")
        w("a register EA?", seq=BR, cond=C_EAREG, adr=f"{ln}M_R_L")
        j("OPM_L")
    label("OPM_BW")                   # prefix, 299 38d
    src_bw()
    rmw_bw("299", "DX", "Dn to memory")
    label("OPM_L")                    # prefix, 29d 34d 38d
    src_l()
    rmw_l("29d", "34d", "DX", "Dn to memory")

    # ADDX, SUBX Dy,Dx (1c1 27a; long 1c5 3c0 25e 25d); the -(Ay),-(Ax) forms are not built
    for ln in ("ADD", "SUB"):
        label(f"{ln}M_R_BW")
        w("-(An),-(An)?", seq=BR, cond=C_IRD3, adr="E_TRAP")
        S("1c1", **fetch())
        w("Dx <- Dx op Dy op X", **op("DX", "DX", "DY", IOP, sz=SI, flg=1, mrg=1))
        S("27a", seq=DISP, key=K_INS)
        label(f"{ln}M_R_L")
        w("-(An),-(An)?", seq=BR, cond=C_IRD3, adr="E_TRAP")
        S("1c5", **fetch())
        w("Dx <- Dx op Dy op X", **op("DX", "DX", "DY", IOP, flg=1))
        S("3c0")
        S("25e")
        S("25d", seq=DISP, key=K_INS)
    # EOR Dx,Dy (100 08b; long 10c 259 25a 25b); CMPM is not built
    label("EORM_R_BW")
    w("CMPM?", seq=BR, cond=C_IRD3, adr="E_TRAP")
    S("100", **fetch())
    w("Dy <- Dy ^ Dx", **op("DY", "DY", "DX", IOP, sz=SI, flg=1, mrg=1))
    S("08b", seq=DISP, key=K_INS)
    label("EORM_R_L")
    w("CMPM?", seq=BR, cond=C_IRD3, adr="E_TRAP")
    S("10c", **fetch())
    w("Dy <- Dy ^ Dx", **op("DY", "DY", "DX", IOP, flg=1))
    S("259")
    S("25a")
    S("25b", seq=DISP, key=K_INS)
    # line C: ABCD (byte) is not built; EXG (3e3 231 08d): word slot Dx,Dy / Ax,Ay, long slot Dx,Ay
    label("ANDM_R_BW")
    w("", seq=DISP, key=K_SZ76, adr="EXGT")
    label("EXG_DD")
    S("3e3", **fetch())
    w("", **op(T0, None, "DX", PASSB))
    w("", **op("DX", None, "DY", PASSB))
    w("", **op("DY", None, T0, PASSB))
    j("EXG_E")
    label("EXG_AA")
    S("3e3", **fetch())
    w("", **op(T0, None, "AX", PASSB))
    w("", **op("AX", None, "AY", PASSB))
    w("", **op("AY", None, T0, PASSB))
    label("EXG_E")
    S("231")
    S("08d", seq=DISP, key=K_INS)
    label("ANDM_R_L")
    w("EXG Dx,Ay?", seq=BR, cond=C_IRD3, inv=1, adr="E_TRAP")
    S("3e3", **fetch())
    w("", **op(T0, None, "DX", PASSB))
    w("", **op("DX", None, "AY", PASSB))
    w("", **op("AY", None, T0, PASSB))
    j("EXG_E")
    label("ORM_R_BW")                 # SBCD is not built
    w("SBCD", seq=TRAP)
    label("ORM_R_L")
    w("", seq=TRAP)

    # ================================================================ immediates: ORI ANDI SUBI ADDI EORI CMPI
    # The immediate to T2; then Dn, memory, or (ORI ANDI EORI) CCR and SR.
    label("E_IMM_BW")                 # 2b9 100 08b / 2b9 prefix 299 38d; CMPI 2b9 108 23a / ... 087 34c
    S("2b9", **fetch())
    w("T2 <- the immediate", **op(T2, None, "irc", PASSB))
    w("Dn?", seq=BR, cond=C_EAREG, adr="IMM_D_BW")
    w("CCR or SR?", seq=BR, cond=C_EAIMM, adr="IMM_SR")
    src_bw()
    rmw_bw("299", T2, "the operation to memory")
    label("IMM_D_BW")
    S("100", **fetch())
    w("Dn <- Dn op T2", **op("DY", "DY", T2, IOP, sz=SI, flg=1, mrg=1))
    S("08b", seq=DISP, key=K_INS)

    label("E_CMPI_BW")
    S("2b9", **fetch())
    w("T2 <- the immediate", **op(T2, None, "irc", PASSB))
    w("Dn?", seq=BR, cond=C_EAREG, adr="IMM_D_BW")
    src_bw()
    S("087", **fetch())
    w("compare", **op(None, "dbin", T2, IOP, sz=SI, flg=1))
    S("34c", seq=DISP, key=K_INS)

    label("E_IMM_L")                  # 3e0 2b9 10c 259 25a 25b / 3e0 2b9 prefix 29d 34d 38d
    S("3e0", **fetch())
    w("T2 <- the immediate's high half", **op(T2, None, "irc", SWAP))
    S("2b9", **fetch())
    w("... and its low half", **op(T2, T2, "dbin", MERGEW))
    w("Dn?", seq=BR, cond=C_EAREG, adr="IMM_D_L")
    src_l()
    rmw_l("29d", "34d", T2, "the operation to memory")
    label("IMM_D_L")
    S("10c", **fetch())
    w("Dn <- Dn op T2", **op("DY", "DY", T2, IOP, flg=1))
    S("259")
    S("25a")
    S("25b", seq=DISP, key=K_INS)

    label("E_CMPI_L")                 # 3e0 2b9 104 239 08d / 3e0 2b9 prefix 08f 171
    S("3e0", **fetch())
    w("T2 <- the immediate's high half", **op(T2, None, "irc", SWAP))
    S("2b9", **fetch())
    w("... and its low half", **op(T2, T2, "dbin", MERGEW))
    w("Dn?", seq=BR, cond=C_EAREG, adr="CMPI_D_L")
    src_l()
    S("08f", **fetch())
    w("DT |= the low half", **op(DT, DT, "dbin", MERGEW))
    w("compare", **op(None, DT, T2, IOP, flg=1))
    S("171", seq=DISP, key=K_INS)
    label("CMPI_D_L")
    S("104", **fetch())
    w("compare", **op(None, "DY", T2, IOP, flg=1))
    S("239")
    S("08d", seq=DISP, key=K_INS)

    # ORI ANDI EORI to CCR (byte) and SR (word): 2b9 1cc 307 320 321 1e1 363 34c. The prefetch
    # is redone from the next instruction (FA - 2).
    label("IMM_SR")
    S("1cc")
    w("T1 <- SR op the immediate", **op(T1, None, "sr", PASSB))
    w("", **op(T1, T1, T2, IOP))
    S("307")
    w("", **op(FA, FA, ("k", 2), SUB))
    S("320")
    w("CCR (byte) or SR (word)", seq=DISP, key=K_SZ76, adr="IMMSRT")
    label("SR_1E1")
    S("1e1", **fetch(), seq=JUMP, adr="B")

    # ================================================================ ADDQ SUBQ
    label("E_QUICK_BW")               # 2d8 08b / prefix 2f3 38d; An: 2dc 259 25a 25b
    w("a register?", seq=BR, cond=C_EAREG, adr="QUICK_R_BW")
    src_bw()
    rmw_bw("2f3", "quick", "the operation to memory")
    label("QUICK_R_BW")
    w("An?", seq=BR, cond=C_IRD3, adr="QUICK_A")
    S("2d8", **fetch())
    w("Dn <- Dn op q", **op("DY", "DY", "quick", IOP, sz=SI, flg=1, mrg=1))
    S("08b", seq=DISP, key=K_INS)
    label("QUICK_A")                  # all of An, no flags
    S("2dc", **fetch())
    w("An <- An op q", **op("AY", "AY", "quick", IOP))
    S("259")
    S("25a")
    S("25b", seq=DISP, key=K_INS)
    label("E_QUICK_L")                # 2dc 259 25a 25b / prefix 2f7 34d 38d
    w("a register?", seq=BR, cond=C_EAREG, adr="QUICK_R_L")
    src_l()
    rmw_l("2f7", "34d", "quick", "the operation to memory")
    label("QUICK_R_L")
    w("An?", seq=BR, cond=C_IRD3, adr="QUICK_A")
    S("2dc", **fetch())
    w("Dn <- Dn op q", **op("DY", "DY", "quick", IOP, flg=1))
    S("259")
    S("25a")
    S("25b", seq=DISP, key=K_INS)

    # ================================================================ NEGX CLR NEG NOT (0 op operand)
    label("E_UNARY_BW")               # 133 08b / prefix 2b8 38d
    w("Dn?", seq=BR, cond=C_EAREG, adr="UNARY_R_BW")
    src_bw()
    S("2b8", **fetch())
    w("", **op(T0, "zero", "dbin", IOP, sz=SI, flg=1))
    w("", **op(None, AT, None, PASSA, mar="a"))
    w("", **op(None, T0, None, PASSA, mdr="lo"))
    S("38d", seq=DISP, key=K_INS)
    label("UNARY_R_BW")
    S("133", **fetch())
    w("Dn <- 0 op Dn", **op("DY", "zero", "DY", IOP, sz=SI, flg=1, mrg=1))
    S("08b", seq=DISP, key=K_INS)
    label("E_UNARY_L")                # 137 15e 25b / prefix 2bc 15d 38d
    w("Dn?", seq=BR, cond=C_EAREG, adr="UNARY_R_L")
    src_l()
    rmw_l_unary("2bc", "15d", "")
    label("UNARY_R_L")
    S("137", **fetch())
    w("Dn <- 0 op Dn", **op("DY", "zero", "DY", IOP, flg=1))
    S("15e")
    S("25b", seq=DISP, key=K_INS)

    # ================================================================ TST
    label("E_TST_BW")                 # 12d 34c / prefix 3c3 34c
    src_bw()
    S("3c3", **fetch())
    w("", **op(None, None, "opnd", PASSB, sz=SI, flg=F_NZ))
    S("34c", seq=DISP, key=K_INS)
    label("E_TST_L")                  # 125 362 / prefix 3cb 361
    src_l()
    S("3cb", **fetch())
    merge_dt("TST_L1")
    label("TST_L1")
    w("", **op(None, None, "EA", PASSB, flg=F_NZ))
    S("361", seq=DISP, key=K_INS)

    # ================================================================ MOVEQ SWAP EXT
    # MOVEM.L list,-(An): 3a4 21e (0c3 21f per register) 043 34c. The mask is the word behind
    # the opcode (IRC, DBIN at the start); RX is the register of its lowest bit (A7 first here).
    # Other destinations are not built and not told apart. Virtua Fighter's sound driver.
    label("MOVEM_PD")
    S("3a4", **fetch())
    w("the mask", **op(None, None, "dbin", PASSB), misc=M_MASK)
    w("AT <- An", **op(AT, None, "AY", PASSB))
    S("21e")
    w("no register?", seq=BR, cond=C_MM0, adr="MOVEM_PD3")
    label("MOVEM_PD4")
    S("0c3", "the low half below", **op(AT, AT, ("k", 2), SUB, mar="res"))
    w("", **op(None, RX, None, PASSA, mdr="lo"))
    S("21f", "the high half below that", **op(AT, AT, ("k", 2), SUB, mar="res"))
    w("the next register", **op(None, RX, None, PASSA, mdr="hi"), misc=M_POP)
    w("")
    w("one more?", seq=BR, cond=C_MM0, inv=1, adr="MOVEM_PD4")
    j("MOVEM_PD3")
    here = A.loc                      # the two ends live in the free words behind the reset entry
    A.org(3)
    label("MOVEM_PD3")
    w("An <- the last address", **op("AY", None, AT, PASSB))
    S("043", **fetch())
    S("34c", seq=DISP, key=K_INS)
    label("MOVEM_PI6")
    w("An <- the address behind", **op("AY", None, AT, PASSB))
    S("32c", **fetch())
    S("34c", seq=DISP, key=K_INS)
    A.org(here)
    # MOVEM.L (An)+,list: 123 115 (3ec 2f4 per register) 32c 34c; one word more is read than
    # the list needs, as the chip does.
    label("E_MOVEM_PI")
    S("123", **fetch())
    w("the mask", **op(None, None, "dbin", PASSB), misc=M_MASK)
    w("AT <- An", **op(AT, None, "AY", PASSB))
    S("115", "the first high half", **op(None, AT, None, PASSA, mar="a"))
    w("no register?", seq=BR, cond=C_MM0, adr="MOVEM_PI6")
    label("MOVEM_PI3")
    S("3ec", "the low half", **op(AT, AT, ("k", 2), ADD, mar="res"))
    w("the high half << 16", **op(T0, None, "dbin", SWAP))
    S("2f4", "the next high half", **op(AT, AT, ("k", 2), ADD, mar="res"))
    w("the register; the next one", **op(RX, T0, "dbin", MERGEW), misc=M_POP)
    w("")
    w("one more?", seq=BR, cond=C_MM0, inv=1, adr="MOVEM_PI3")
    j("MOVEM_PI6")

    # MULU.W <ea>,Dn: 15b 3c4, then 0e0 sixteen times and 060 for every 1 of the source (two
    # clocks each, here one loop of the same kind of word), 020. The product comes from a
    # multiplier at the end. Virtua Fighter's sound driver (Dn and immediate sources).
    here = A.loc                      # in the last free words: 009-00e and 3fe, 3ff
    A.org(9)
    label("E_MULU")
    src_bw()
    S("15b", **fetch())
    w("T1 <- the source; the steps", **op(T1, None, "opnd", PASSB, sz=SW), misc=M_MULN)
    S("3c4")
    label("MULU_STEP")
    S("0e0", "(a rotation counts CNT down and leaves X alone)", smd=S_ROR, seq=BR, cond=C_CNT0, inv=1, adr="MULU_STEP")
    w("SH <- Dn * the source", **op(None, "DX", T1, PASSA), misc=M_MUL, seq=JUMP, adr=0x3fe)
    A.org(0x3fe)
    w("Dn <- SH", **op("DX", None, "sh", PASSB, flg=F_NZ))
    S("020", seq=DISP, key=K_INS)
    A.org(here)

    label("E_MOVEQ")                  # 23b 34c
    S("23b", **fetch())
    w("Dn <- the byte, sign-extended", **op("DX", None, "ird8", PASSB, flg=F_NZ))
    S("34c", seq=DISP, key=K_INS)
    label("E_4840")                   # SWAP (Dn: 341 342) or PEA
    w("SWAP?", seq=BR, cond=C_EAREG, inv=1, adr="PEA")
    S("341", **fetch())
    w("", **op("DY", None, "DY", SWAP, flg=F_NZ))
    S("342", seq=DISP, key=K_INS)
    label("E_4880")                   # EXT.W (Dn: 133 08b) or MOVEM (not built)
    w("MOVEM?", seq=BR, cond=C_EAREG, inv=1, adr="E_TRAP")
    S("133", **fetch())
    w("", **op(T0, None, "DY", SEXT, sz=SB))
    w("", **op("DY", None, T0, PASSB, sz=SW, flg=F_NZ, mrg=1))
    S("08b", seq=DISP, key=K_INS)
    label("E_48C0")                   # EXT.L (Dn: 232 233) or MOVEM.L list,-(An)
    w("MOVEM?", seq=BR, cond=C_EAREG, inv=1, adr="MOVEM_PD")
    S("232", **fetch())
    w("", **op("DY", None, "DY", SEXT, sz=SW, flg=F_NZ))
    S("233", seq=DISP, key=K_INS)

    # ================================================================ bit operations
    # BTST BCHG BCLR BSET: the bit number to T2 from Dx (dynamic) or the immediate (static).
    # On Dn the number is taken modulo 32 and one of 16 or more costs a micro-instruction more
    # (BCHG BCLR BSET); in memory a byte, modulo 8. BCHG BCLR BSET are IOP (EOR, AND-NOT, OR).
    tails = ("BTST", "BMOD", "BCLR", "BMOD")
    for k in range(4):
        label(f"E_BITD{k}")
        w("T2 <- Dx", **op(T2, None, "DX", PASSB), seq=JUMP, adr=f"BIT_{tails[k]}")
        label(f"E_BITS{k}")
        S("2b9", **fetch())
        w("T2 <- the bit number", **op(T2, None, "irc", PASSB), seq=JUMP, adr=f"BIT_{tails[k]}")
    for kind in ("BTST", "BMOD", "BCLR"):
        label(f"BIT_{kind}")
        w("Dn?", seq=BR, cond=C_EAREG, adr=f"BIT_{kind}_R")
        src_bw()
        S({"BTST": "215", "BMOD": "081", "BCLR": "069"}[kind], **fetch())
        w("the bit number modulo 8", **op(T0, T2, ("k", 7), AND))
        w("", **op(T1, None, ("mask", T0), PASSB))
        w("Z", **op(None, "dbin", T1, AND, sz=SB, flg=F_Z))
        if kind == "BTST":
            S("34c", seq=DISP, key=K_INS)
        else:
            w("", **op(T0, "dbin", T1, IOP))
            w("", **op(None, AT, None, PASSA, mar="a"))
            w("", **op(None, T0, None, PASSA, mdr="lo"))
            if kind == "BCLR":
                S("067")
            S("082", seq=DISP, key=K_INS)
        label(f"BIT_{kind}_R")            # a data register, long
        S({"BTST": "3e7", "BMOD": "3ef", "BCLR": "3eb"}[kind], **fetch())
        w("", **op(T1, None, ("mask", T2), PASSB))
        w("Z", **op(None, "DY", T1, AND, flg=F_Z))
        if kind == "BTST":
            S("0e7")
            S("0c4", seq=DISP, key=K_INS)
            continue
        w("", **op("DY", "DY", T1, IOP))
        w("the bit number, for the test below", **op(T0, None, T2, PASSB))
        S("06e" if kind == "BCLR" else "06a")
        w("a bit number of 16 or more?", seq=BR, cond=C_BIT16, adr=f"BIT_{kind}_H")
        if kind == "BCLR":
            S("0cc")
        S("0c4", seq=DISP, key=K_INS)
        label(f"BIT_{kind}_H")
        S("08c" if kind == "BCLR" else "084")
        if kind == "BCLR":
            S("0c8")
        S("0a1", seq=DISP, key=K_INS)

    # ================================================================ shifts and rotates
    # SH holds the operand, CNT the count; each SYNC word of the loop shifts one bit (a
    # micro-instruction of two clocks per bit, as the 68000's).
    label("E_SHR_BW")                 # 381/382 383 (2d3 per bit) 253
    S("381", **fetch())
    a0 = A.loc
    w("SH <- Dy", **op(None, None, "DY", PASSB, misc=M_SH))
    w("the count from a register?", seq=BR, cond=C_IRD5, adr=a0 + 3)
    w("CNT <- q", **op(None, None, "quick", PASSB, misc=M_CNT), seq=JUMP, adr=a0 + 4)
    w("CNT <- Dx (modulo 64)", **op(None, None, "DX", PASSB, misc=M_CNT))
    w("", misc=M_SCLR)
    w("count 0?", seq=BR, cond=C_CNT0, adr="SHR_BW_Z")
    S("383", seq=CALLD, key=K_SHIFT, adr="SHT")
    label("SHR_BW_E")
    w("Dy <- SH", **op("DY", None, "sh", PASSB, sz=SI, flg=F_SHIFT, mrg=1))
    S("253", seq=DISP, key=K_INS)
    label("SHR_BW_Z")
    S("383")
    w("ROXL, ROXR?", seq=BR, cond=C_ROX, inv=1, adr="SHR_BW_E")
    w("by 0: C = X", misc=M_SCX, seq=JUMP, adr="SHR_BW_E")
    label("E_SHR_L")                  # 385/386 387 (2d7 per bit) 257 306
    S("385", **fetch())
    a0 = A.loc
    w("SH <- Dy", **op(None, None, "DY", PASSB, misc=M_SH))
    w("the count from a register?", seq=BR, cond=C_IRD5, adr=a0 + 3)
    w("CNT <- q", **op(None, None, "quick", PASSB, misc=M_CNT), seq=JUMP, adr=a0 + 4)
    w("CNT <- Dx (modulo 64)", **op(None, None, "DX", PASSB, misc=M_CNT))
    w("", misc=M_SCLR)
    w("count 0?", seq=BR, cond=C_CNT0, adr="SHR_L_Z")
    S("387", seq=CALLD, key=K_SHIFT, adr="SHT")
    label("SHR_L_E")
    w("Dy <- SH", **op("DY", None, "sh", PASSB, flg=F_SHIFT))
    S("257")
    S("306", seq=DISP, key=K_INS)
    label("SHR_L_Z")
    S("387")
    w("ROXL, ROXR?", seq=BR, cond=C_ROX, inv=1, adr="SHR_L_E")
    w("by 0: C = X", misc=M_SCX, seq=JUMP, adr="SHR_L_E")
    # the kinds, by {type, direction}: ASR ASL LSR LSL ROXR ROXL ROR ROL; one SYNC word a bit
    for k in range(8):
        label(f"SHN{k}")
        w("more?", seq=BR, cond=C_CNT0, inv=1, adr=A.labels["SHT"] + k)
        w("", seq=RET)
    # memory: one bit, a word (prefix 3c7 304 38d)
    label("E_SHM")
    src_bw()
    S("3c7", **fetch())
    w("SH <- the operand", **op(None, None, "dbin", PASSB, misc=M_SH))
    w("", misc=M_SCLR)
    w("", seq=CALLD, key=K_SHIFT, adr="SHM")
    w("", **op(T0, None, "sh", PASSB, sz=SW, flg=F_SHIFT))
    w("", **op(None, AT, None, PASSA, mar="a"))
    w("", **op(None, T0, None, PASSA, mdr="lo"))
    S("304")
    S("38d", seq=DISP, key=K_INS)

    # ================================================================ Bcc BRA BSR
    label("E_BCC")                    # .B: 308 (taken 0c5 | 045) 363 34c; .W: 068 (0c5 | 085 1e1) 363 34c
    w("a word displacement?", seq=BR, cond=C_BW, adr="BCC_W")
    S("308", **op(T0, FA, "ird8", ADD))
    w("T0 <- the target", **op(T0, T0, ("k", 2), SUB))
    w("taken?", seq=BR, cond=C_CC, adr="BCC_T")
    S("045", seq=JUMP, adr="B")
    label("BCC_T")
    S("0c5", "fetch at the target", **op(FA, T0, ("k", 2), ADD, mar="a"), seq=JUMP, adr="B")
    label("BCC_W")
    S("068", **op(T0, FA, "ircs", ADD))
    w("T0 <- the target", **op(T0, T0, ("k", 2), SUB))
    w("taken?", seq=BR, cond=C_CC, adr="BCC_T")
    S("085")
    S("1e1", **fetch(), seq=JUMP, adr="B")

    label("E_BSR")                    # .B: 089 102 0a8 1e1 363 34c; .W: 0a9 10e 0aa 1e1 363 34c
    w("a word displacement?", seq=BR, cond=C_BW, adr="BSR_W")
    S("089", **op(T1, FA, ("k", 2), SUB))
    w("the target", **op(T0, T1, "ird8", ADD))
    j("BSR_2")
    label("BSR_W")
    S("0a9", **op(T0, FA, "ircs", ADD))
    w("the target", **op(T0, T0, ("k", 2), SUB))
    w("the return address", **op(T1, None, FA, PASSB))
    label("BSR_2")
    w("SP -= 4", **op(SP, SP, ("k", 4), SUB, mar="res"))
    w("", **op(None, T1, None, PASSA, mdr="hi"))
    S("102", "push the return address")
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("0a8", **op(None, T1, None, PASSA, mdr="lo"))
    S("1e1", "fetch at the target", **op(FA, T0, ("k", 2), ADD, mar="a"), seq=JUMP, adr="B")

    # ================================================================ Scc, DBcc (line 5, size 11)
    label("E_SCC")
    w("Dn or An?", seq=BR, cond=C_EAREG, adr="SCC_R")
    src_bw()
    S("380", **fetch())               # memory: prefix 380 (04f | 0cf) 38d
    w("", **op(T0, None, ("k", 0), PASSB))
    w("", seq=BR, cond=C_CC, inv=1, adr=A.loc + 2)
    w("", **op(T0, None, ("k", 0), NOTB))
    w("", **op(None, AT, None, PASSA, mar="a"))
    w("", **op(None, T0, None, PASSA, mdr="lo"))
    S("04f")
    S("38d", seq=DISP, key=K_INS)
    label("SCC_R")
    w("DBcc?", seq=BR, cond=C_IRD3, adr="DBCC")
    S("384", **fetch())               # Dn: 384 (0cb 253 | 08b)
    w("", seq=BR, cond=C_CC, adr="SCC_T")
    w("Dn.b <- 0", **op("DY", None, ("k", 0), PASSB, sz=SB, mrg=1))
    S("08b", seq=DISP, key=K_INS)
    label("SCC_T")
    w("Dn.b <- FF", **op("DY", None, ("k", 0), NOTB, sz=SB, mrg=1))
    S("0cb")
    S("253", seq=DISP, key=K_INS)

    # DBcc: 06c, then cc true: 0c6 0c5 363 34c; else 046 (fetch at the target) 175, and the
    # counter not expired: 0c7 08b; expired: 007 0c7 08b
    label("DBCC")
    S("06c", **op(T0, FA, "ircs", ADD))
    w("T0 <- the target", **op(T0, T0, ("k", 2), SUB))
    w("the condition true?", seq=BR, cond=C_CC, adr="DBCC_T")
    S("046", "fetch at the target", **op(None, T0, None, PASSA, mar="a"))
    w("T1 <- Dn.w - 1 (C: it was 0)", **op(T1, "DY", ("k", 1), SUB, sz=SW))
    S("175")
    w("expired?", seq=BR, cond=C_UC, adr="DBCC_E")
    w("", **op(FA, T0, ("k", 2), ADD))
    w("Dn.w <- T1", **op("DY", None, T1, PASSB, sz=SW, mrg=1))
    label("DBCC_4")
    S("0c7", **fetch())
    S("08b", seq=DISP, key=K_INS)
    label("DBCC_E")
    w("Dn.w <- T1", **op("DY", None, T1, PASSB, sz=SW, mrg=1))
    S("007", **fetch(), seq=JUMP, adr="DBCC_4")
    label("DBCC_T")
    S("0c6")
    S("0c5", **fetch(), seq=JUMP, adr="B")

    # ================================================================ JMP JSR LEA PEA
    def ea_index(t, base_done=True):
        """T0 = base + d8 is done; T0 += the index (IRC [15:12], word or long)"""
        w("a long index?", seq=BR, cond=C_IXL, adr=A.loc + 3)
        w("", **op(T1, None, "XN", SEXT, sz=SW))
        j(A.loc + 2)
        w("", **op(T1, None, "XN", PASSB))
        w("", **op(T0, T0, T1, ADD))

    # JMP: (An) 255; d16 2b4 0c5; d8 1f7 2b6 (02d|0ed) 0c5; abs.W 297 2b3; abs.L 1f6 2b3
    label("E_JMP")
    w("", seq=DISP, key=K_CTL, adr="JMPT")
    label("JMP_PCD")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("JMP_0C5")
    S("0c5", "fetch at the target", **op(FA, T0, ("k", 2), ADD, mar="a"), seq=JUMP, adr="B")
    label("JMP_PCX")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("JMP_X")
    S("2b6")
    ea_index(T0)
    S("02d", seq=JUMP, adr="JMP_0C5")
    label("JMP_2B3W")
    S("2b3", "fetch at the target", **op(FA, T0, ("k", 2), ADD, mar="a"), seq=JUMP, adr="B")
    label("JMP_AL")
    w("", **op(T0, None, "irc", SWAP))
    S("2b3", "fetch at the target", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(FA, T0, ("k", 2), ADD))
    j("B")

    # JSR: (An) 273 271 272; d16 2b0 274 2b1 271 272; d8 1f3 2b2 (029|0e9) 274 2b1 271 272;
    # abs.W 293 270 271 272; abs.L 1f2 256 271 272 (then 363 34c)
    label("E_JSR")
    w("", seq=DISP, key=K_CTL, adr="JSRT")
    label("JSR_AI")
    w("the return address: the next instruction", **op(T1, FA, ("k", 2), SUB))
    label("JSR_PUSH")                 # T1 the return address, T0 the target + 2
    w("SP -= 4", **op(SP, SP, ("k", 4), SUB, mar="res"))
    w("", **op(None, T1, None, PASSA, mdr="hi"))
    S("271", "push the return address")
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("272", **op(None, T1, None, PASSA, mdr="lo"))
    w("", **op(FA, None, T0, PASSB))
    j("B")
    label("JSR_PCD")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("JSR_274")
    S("274", "fetch at the target", **op(T0, T0, ("k", 2), ADD, mar="a"))
    w("the return address", **op(T1, None, FA, PASSB))
    S("2b1", seq=JUMP, adr="JSR_PUSH")
    label("JSR_PCX")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("JSR_X")
    S("2b2")
    ea_index(T0)
    S("029", seq=JUMP, adr="JSR_274")
    label("JSR_AW")
    S("270", "fetch at the target", **op(T0, T0, ("k", 2), ADD, mar="a"))
    w("the return address", **op(T1, None, FA, PASSB))
    j("JSR_PUSH")
    label("JSR_AL")
    w("", **op(T0, None, "irc", SWAP))
    S("256", "fetch at the target", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(T0, T0, ("k", 2), ADD))
    w("the return address", **op(T1, None, FA, PASSB))
    j("JSR_PUSH")

    # LEA: (An) 2f1 066; d16 2f2 309; d8 1fb 3ea (130|1f0) 30a; abs.W 275; abs.L 3e4 2bd
    label("E_LEA")
    w("", seq=DISP, key=K_CTL, adr="LEAT")
    label("LEA_AI")
    w("", **op("AX", None, "AY", PASSB))
    S("066", seq=DISP, key=K_INS)
    label("LEA_D16")
    w("", **op("AX", "AY", "ircs", ADD))
    S("309", seq=JUMP, adr="B")
    label("LEA_PCD")
    w("PC + d16 (PC = FA - 4 after the fetch)", **op(T0, FA, "ircs", ADD))
    w("", **op("AX", None, T0, PASSB))
    w("", **op("AX", "AX", ("k", 4), SUB))
    S("309", seq=JUMP, adr="B")
    label("LEA_PCX")
    w("PC = FA - 2", **op(T0, T0, ("k", 2), SUB))
    label("LEA_X")
    ea_index(T0)
    S("3ea", **fetch())
    w("", **op("AX", None, T0, PASSB))
    S("130")
    S("30a", seq=JUMP, adr="B")
    label("LEA_AW")
    w("", **op("AX", None, "ircs", PASSB), seq=JUMP, adr="B")
    label("LEA_AL")
    w("", **op(T0, None, "irc", SWAP))
    S("2bd", **fetch())
    w("", **op("AX", T0, "dbin", MERGEW), seq=JUMP, adr="B")

    # PEA: (An) 17c 106 38d; d16 17d 17e 17f 106 38d; abs.W 178 10a 348 363 34c;
    # abs.L 1fa 15f 10a 348 363 34c; d8 not built
    label("PEA")
    w("", seq=DISP, key=K_CTL, adr="PEAT")
    label("PEA_AI")
    w("", **op(T1, None, "AY", PASSB))
    label("PEA_PUSH")                 # push T1 (106 38d)
    w("SP -= 4", **op(SP, SP, ("k", 4), SUB, mar="res"))
    w("", **op(None, T1, None, PASSA, mdr="hi"))
    S("106")
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("38d", **op(None, T1, None, PASSA, mdr="lo"), seq=DISP, key=K_INS)
    label("PEA_D16")
    w("", **op(T1, "AY", "ircs", ADD))
    label("PEA_17E")
    S("17e", **fetch())
    S("17f", seq=JUMP, adr="PEA_PUSH")
    label("PEA_PCD")
    w("PC + d16 (PC = FA - 4 after the fetch)", **op(T1, FA, "ircs", ADD))
    w("", **op(T1, T1, ("k", 4), SUB))
    j("PEA_17E")
    label("PEA_AW")                   # 178 10a 348
    w("", **op(T1, None, "ircs", PASSB))
    label("PEA_10A")
    w("SP -= 4", **op(SP, SP, ("k", 4), SUB, mar="res"))
    w("", **op(None, T1, None, PASSA, mdr="hi"))
    S("10a")
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("348", **op(None, T1, None, PASSA, mdr="lo"), seq=JUMP, adr="B")
    label("PEA_AL")
    w("", **op(T0, None, "irc", SWAP))
    S("15f", **fetch())
    w("", **op(T1, T0, "dbin", MERGEW))
    j("PEA_10A")

    # ================================================================ RTS RTE
    label("E_RTS")                    # 126 116 303 363 34c
    S("126", "the return address's high half", **op(None, SP, None, PASSA, mar="a"))
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("116")
    w("", **op(T0, None, "dbin", SWAP))
    w("SP += 4", **op(SP, SP, ("k", 4), ADD))
    S("303", "fetch at the return address", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(FA, T0, ("k", 2), ADD))
    j("B")
    label("E_RTE")                    # 12a 12b 3c5 302 2b3 363 34c
    S("12a", "SR", **op(None, SP, None, PASSA, mar="a"))
    w("", **op(None, SP, ("k", 2), ADD, mar="res"))
    S("12b", "the PC's high half")
    w("T1 <- SR", **op(T1, None, "dbin", PASSB))
    w("", **op(None, SP, ("k", 4), ADD, mar="res"))
    S("3c5", "the PC's low half")
    w("", **op(T0, None, "dbin", SWAP))
    w("SP += 6", **op(SP, SP, ("k", 6), ADD))
    S("302")
    w("SR <- T1", **op(None, None, T1, PASSB, misc=M_SR))
    S("2b3", "fetch at the PC", **op(T0, T0, "dbin", MERGEW, mar="res"))
    w("", **op(FA, T0, ("k", 2), ADD))
    j("B")

    # ================================================================ SR and CCR
    # MOVE to SR, to CCR: (Dn 301 | #imm 0ea 301 | memory prefix 159) 321 1e1 363 34c; the
    # prefetch is redone from the next instruction (FA - 2)
    label("E_MOVETSR")
    label("E_MOVETCCR")
    w("Dn?", seq=BR, cond=C_EAREG, adr="MTSR_D")
    w("#imm?", seq=BR, cond=C_EAIMM, adr="MTSR_I")
    src_bw()
    S("159")
    w("", **op(T1, None, "dbin", PASSB))
    j("MTSR_2")
    label("MTSR_I")
    S("0ea", **fetch())
    w("", **op(T1, None, "irc", PASSB))
    j("MTSR_1")
    label("MTSR_D")
    w("", **op(T1, None, "DY", PASSB))
    label("MTSR_1")
    S("301")
    label("MTSR_2")
    w("", **op(FA, FA, ("k", 2), SUB))
    w("SR or CCR?", seq=BR, cond=C_SR, adr="MTSR_SR")
    S("321", **op(None, None, T1, PASSB, flg=F_CCR), seq=JUMP, adr="SR_1E1")
    label("MTSR_SR")
    S("321", **op(None, None, T1, PASSB, misc=M_SR), seq=JUMP, adr="SR_1E1")
    # MOVE from SR: Dn 3a5 340 08d; memory prefix 3a1 324 38d
    label("E_MOVEFSR")
    w("Dn?", seq=BR, cond=C_EAREG, adr="MOVEFSR_D")
    src_bw()
    S("3a1", **fetch())
    w("", **op(None, AT, None, PASSA, mar="a"))
    w("", **op(None, None, "sr", PASSB, mdr="lo"))
    S("324")
    S("38d", seq=DISP, key=K_INS)
    label("MOVEFSR_D")
    S("3a5", **fetch())
    w("", **op("DY", None, "sr", PASSB, sz=SW, mrg=1))
    S("340")
    S("08d", seq=DISP, key=K_INS)

    # ================================================================ line 4E40..4E7F
    label("E_4E40")
    w("4E70..4E77?", seq=BR, cond=C_4E7, inv=1, adr="E_TRAP")
    w("", seq=DISP, key=K_LOW, adr="T4E7")


def dispatch_entry(i):
    """the label of the routine for opcodes with [15:6] = i (bits [5:0] are decoded inside)"""
    h = i << 6
    line = h >> 12
    r119 = (h >> 9) & 7
    b8 = (h >> 8) & 1
    s76 = (h >> 6) & 3
    m86 = (h >> 6) & 7
    bw = "BW" if s76 < 2 else "L"
    if line == 0:
        if b8:
            return f"E_BITD{s76}"
        if (h >> 8) & 0xf == 8:
            return f"E_BITS{s76}"
        if s76 == 3:
            return "E_TRAP"
        if r119 == 6:
            return "E_CMPI_BW" if s76 < 2 else "E_CMPI_L"
        if r119 in (0, 1, 2, 3, 5):
            return "E_IMM_BW" if s76 < 2 else "E_IMM_L"
        return "E_TRAP"
    if line in (1, 2, 3):
        if m86 == 1:
            return {1: "E_TRAP", 2: "E_MOVEA_L", 3: "E_MOVEA_W"}[line]
        sz = "BW" if line in (1, 3) else "L"
        return f"E_MOVE_D_{sz}" if m86 == 0 else f"E_MOVE_M_{sz}"
    if line == 4:
        if m86 == 7:
            return "E_LEA"
        if m86 == 6:
            return "E_TRAP"                                  # CHK
        top = (h >> 8) & 0xf
        if top in (0, 2, 4, 6):
            if s76 < 3:
                return f"E_UNARY_{bw}"
            return {0: "E_MOVEFSR", 2: "E_TRAP", 4: "E_MOVETCCR", 6: "E_MOVETSR"}[top]
        if top == 8:
            return {0: "E_TRAP", 1: "E_4840", 2: "E_4880", 3: "E_48C0"}[s76]
        if top == 0xa:
            return f"E_TST_{bw}" if s76 < 3 else "E_TRAP"
        if top == 0xc:
            return "E_MOVEM_PI" if s76 == 3 else "E_TRAP"    # MOVEM.L <ea>,list ((An)+ only)
        if top == 0xe:
            return {1: "E_4E40", 2: "E_JSR", 3: "E_JMP"}.get(s76, "E_TRAP")
        return "E_TRAP"
    if line == 5:
        if s76 == 3:
            return "E_SCC"
        return f"E_QUICK_{bw}"
    if line == 6:
        return "E_BSR" if (h >> 8) & 0xf == 1 else "E_BCC"
    if line == 7:
        return "E_TRAP" if b8 else "E_MOVEQ"
    if line in (8, 9, 0xb, 0xc, 0xd):
        nm = {8: "OR", 9: "SUB", 0xb: "EOR", 0xc: "AND", 0xd: "ADD"}[line]
        if s76 == 3:
            if line in (9, 0xd):
                return "E_ADDA_W" if not b8 else "E_ADDA_L"
            if line == 0xb:
                return "E_CMPA_W" if not b8 else "E_CMPA_L"
            if line == 0xc and not b8:
                return "E_MULU"
            return "E_TRAP"                                  # DIVU DIVS MULS
        if b8:
            return f"E_{nm}M_{bw}"
        if line == 0xb:
            return "E_OPD_BW" if s76 < 2 else "E_CMP_L"
        return "E_OPD_BW" if s76 < 2 else "E_OPD_L"
    if line == 0xe:
        if s76 == 3:
            return "E_SHM" if not (h >> 11) & 1 else "E_TRAP"
        return f"E_SHR_{bw}"
    return "E_TRAP"


def successors(adr, f, stack):
    """the next words (address, stack) of word adr"""
    seq = f.get("seq", NEXT)

    def lab(x):
        return A.labels[x] if isinstance(x, str) else x
    if seq == NEXT:
        return [(adr + 1, stack)]
    if seq == JUMP:
        return [(lab(f["adr"]), stack)]
    if seq == CALL:
        return [(lab(f["adr"]), stack + (adr + 1,))]
    if seq == RET:
        return [(stack[-1], stack[:-1])] if stack else []
    if seq == BR:
        return [(lab(f["adr"]), stack), (adr + 1, stack)]
    if seq == TRAP:
        return []
    base = lab(f.get("adr", 0))
    key = f.get("key", 0)
    if seq == DISP and key == K_INS:
        # the next instruction's first word, after a clock of bubble (counted by the checker)
        return [(a, ()) for a in sorted(set(A.labels[dispatch_entry(i)] for i in range(1024)) | {2})]
    tgt = [(base | k) for k in range(16) if (base | k) in A.words]
    if seq == CALLD:
        return [(t, stack + (adr + 1,)) for t in tgt]
    return [(t, stack) for t in tgt]


def check():
    """every straight path from a SYNC word to the next fits into the micro-instruction"""
    problems = []
    syncs = [a for a, (f, _) in A.words.items() if f.get("sync")]
    for a in syncs:
        f = A.words[a][0]
        budget = 15 if (f.get("start") and f.get("stop")) else 7
        # paths: (address, stack, words so far); the SYNC word's own successors first
        bubble = 1 if (f.get("seq") == DISP and f.get("key", 0) == K_INS) else 0
        todo = [(n, s, bubble) for n, s in successors(a, f, ())]
        seen = {}
        worst = 0
        while todo:
            adr, st, n = todo.pop()
            if adr not in A.words:
                problems.append(f"{a:03x}: runs into an empty address {adr:03x}")
                continue
            g = A.words[adr][0]
            if g.get("sync"):
                worst = max(worst, n)
                continue
            n += 1
            if g.get("seq") == DISP and g.get("key", 0) == K_INS:
                problems.append(f"{adr:03x}: an instruction dispatch outside a SYNC word")
            if n > 40:
                problems.append(f"{a:03x}: no SYNC word on a path through {adr:03x}")
                continue
            key = (adr, st)
            if seen.get(key, -1) >= n:
                continue
            seen[key] = n
            for nxt in successors(adr, g, st):
                todo.append((nxt[0], nxt[1], n))
        if worst > budget:
            problems.append(f"{a:03x} [{A.names.get(a)}]: {worst} words to the next SYNC word, room for {budget}")
    # a branch must not test what the word right before it computes (it sees j-2)
    preds = {}
    for a, (f, _) in A.words.items():
        for stack in ((), (0,)):
            for n, _s in successors(a, f, stack):
                preds.setdefault(n, set()).add(a)
    for a, (f, _) in A.words.items():
        if f.get("seq") != BR:
            continue
        c = f.get("cond", 0)
        for p in preds.get(a, ()):
            g = A.words[p][0]
            u = any(g.get(k) for k in ("wdst", "flg", "mar", "mdr", "misc"))
            fl = g.get("flg") or g.get("misc") in (M_SR, M_IRQSR, M_XC) or g.get("smd")
            if (c in (C_UZ, C_UN, C_UC, C_BIT16) and u) or (c in (C_CC, C_X) and fl) or                     (c == C_CNT0 and g.get("misc") == M_CNT):
                problems.append(f"{a:03x}: its branch tests what {p:03x} right before it computes")
    return problems


def main():
    program()
    words = [0] * (1 << UA)
    for a, (f, _) in A.words.items():
        assert a < (1 << UA), f"address {a:x} beyond the microprogram"
        words[a] = A.encode(f)
    dtab = [A.labels[dispatch_entry(i)] for i in range(1024)]
    os.makedirs(OUT, exist_ok=True)
    def put(name, lines):
        """write a .mem file, but leave it alone when it is unchanged (simulations that run
        meanwhile read these files)"""
        path = os.path.join(MEM, name)
        text = "".join(lines)
        if os.path.exists(path) and open(path, newline="").read() == text:
            return
        with open(path, "w", newline="\n") as fh:
            fh.write(text)
    for k in range(4):                     # three lanes of 20 bits, one of 10
        put(f"m68u_um{k}.mem", [f"{(v >> (20 * k)) & 0xfffff:05x}\n" if k < 3 else f"{(v >> 60) & 0x3ff:03x}\n"
                                for v in words])
    cls = {v: t for t, v in A.sclass.items()}
    sync = []
    for c in range(32):
        t = cls.get(c, (0,) * 8)
        b = t[0] | t[1] << 1 | t[2] << 2 | t[3] << 3 | t[4] << 5 | t[5] << 7 | t[6] << 8 | t[7] << 9
        sync.append(f"{b:03x}\n")
    put("m68u_sync.mem", sync)
    put("m68u_dtab.mem", [f"{v:03x}\n" for v in dtab])
    names = {v: k for k, v in A.labels.items()}
    with open(os.path.join(OUT, "listing.txt"), "w", newline="\n") as fh:
        for a in sorted(A.words):
            f, c = A.words[a]
            fs = " ".join(f"{k}={v}" for k, v in f.items() if k != "sz" or v != SL)
            fh.write(f"{a:03x} {names.get(a, ''):12s} {c:40s} {fs}\n")
    problems = check()
    for p in problems:
        print("TIMING", p)
    print(f"{len(A.words)} microwords of {1 << UA}, {len(set(dtab))} entries, "
          f"{len(A.sclass)} kinds of SYNC word; {MEM}")
    if problems:
        sys.exit(1)


if __name__ == "__main__":
    main()
