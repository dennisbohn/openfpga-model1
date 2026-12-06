#!/usr/bin/env python3
"""The microprogram of v60u (rtl/v60u/v60u.sv), its opcode table and the register file's
initial contents (the constants).

    tools/v60u_ucode.py     writes rtl/v60u/um0.mem .. um3.mem, optab.mem, rf.mem (the contents of
                            the core's ROMs and of its register file) and build/ucode/listing.txt

What an instruction does is taken from MAME's V60 (ref/mame-src/src/devices/cpu/v60), flags
included, because tools/sim_v60sys.sh compares against MAME after every instruction.
Instructions without a microprogram trap.

Rules of the sequencer that every routine here keeps (see the header of v60u.sv):
  - a branch or dispatch in word j sees what word j-2 and earlier did, not word j-1;
    a branch on the "last result" flags (UZ, US, UC, UV) tests the result of word j-2 exactly;
  - a register number taken from a fetched byte, from the operands' latches or from the current
    operand is valid in the register file addresses of word j if word j-2 or earlier set it;
  - sizes, the current operand and the flags used by the data path are the previous word's.

Register file: 00-1F R0-R31 (1F is SP), 20-2F temporaries, 30-3F constants, 40-5F the
privileged registers.
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "ucode")
MEM = os.path.join(ROOT, "rtl", "v60u")
UA = 11

FIELDS = {  # name: (lowest bit, width)
    "addr": (0, 11), "seq": (11, 3), "cond": (14, 5), "inv": (19, 1), "key": (20, 3),
    "asel": (23, 3), "ca": (26, 6), "bsel": (32, 3), "cb": (35, 6), "asrc": (41, 2),
    "bsrc": (43, 3), "ksel": (46, 2), "alu": (48, 4), "sz": (52, 2), "we": (54, 1),
    "mrg": (55, 1), "mar": (56, 1), "xdst": (57, 3), "flg": (60, 3), "mem": (63, 2),
    "msz": (65, 2), "isf": (67, 3), "ild": (70, 2), "smd": (72, 4), "misc": (76, 4),
}

NEXT, JUMP, CALL, RET, DISP, BR, LOOP, TRAP = range(8)                       # seq
C_UZ, C_US, C_UC, C_UV, C_CNT0, C_CC, C_F2, C_D, C_M, C_KREG, C_KIMM, C_K0REG, C_K1REG, C_IRQ = range(1, 15)
C_SH31, C_SL0, C_SC, C_SH0, C_WORD, C_MODB7 = 15, 16, 17, 18, 19, 20          # cond
C_FZ, C_FS, C_FOV, C_FCY, C_SOV, C_ULE = 23, 24, 25, 26, 27, 28
K_ENTRY, K_MODE, K_G7, K_BASE, K_MOD2, K_SUB, K_CLS, K_OPC = range(8)        # key
CONST, MODB, FLGB, MOD2, KRN0, KRN1, PRIV, COSEL = range(8)                  # asel, bsel
A_RF, A_PC, A_ZERO, A_SH = range(4)                                          # asrc
B_RF, B_MDR, B_ISD, B_SMALL, B_SL, B_RFSH, B_MAR, B_IP = range(8)            # bsrc
KS_CONST, KS_SIZE, KS_QUICK, KS_STAT = range(4)                              # ksel
ADD, SUB, RSUB, ADC, SBC, AND, OR, XOR, PASSB, NOTB, ANDN, SEXT, ZEXT, BITM = range(14)   # alu
A_INSTR = 15
S_B, S_H, S_W, S_CUR = range(4)                                              # sz, msz
X_MDR, X_JUMP, X_SH, X_SL, X_CNT, X_PSW, X_WB = range(1, 8)                  # xdst
F_ALL, F_LOGIC, F_SHIFT, F_INSTR, F_LOAD, F_SHL = range(1, 7)                # flg
M_RD, M_WR, M_RDS = 1, 2, 3                                                  # mem
I_B, I_BS, I_H, I_HS, I_W, I_CUR, I_PEEK = range(1, 8)                       # isf
L_OPC, L_FLG, L_MOD = 1, 2, 3                                                # ild
(M_OSEL0, M_OSEL1, M_KREG, M_KMEM, M_KIMM, M_COMMIT, M_IACK, M_IO, M_SIZES, M_KFLG,
 M_KRN1, M_CCR, M_CCDB, M_KRN0P) = range(1, 15)                              # misc
F_ZS = 7
(SM_SHL, SM_SHR, SM_SAR, SM_ROL, SM_ROR, SM_SHL64, SM_SHR64, SM_SAR64, SM_MULU, SM_MULS,
 SM_DIV, SM_PROD) = range(1, 13)                                             # smd

# register file
SP = 31
PSWI = 0x20        # the PSW without its four flags (they live in flip-flops)
EA0, EA1 = 0x22, 0x23
V0, V1 = 0x24, 0x25            # the two operands' values (V0 + current operand)
TA, TB = 0x26, 0x27
T4, T5, T6, T7 = 0x28, 0x29, 0x2a, 0x2b
TAM = 0x2c                     # the addressing modes' own temporary
CONST_BASE = 0x30
PRIV_BASE = 0x40
P_SBR = 5                      # privileged register numbers, as LDPR takes them


class Asm:
    def __init__(self):
        self.words = {}
        self.labels = {}
        self.loc = 0
        self.rf = [0] * 128             # (addresses 00-5F are used; the RAM has 128 words)
        self.consts = {}

    def const(self, v):
        v &= 0xffffffff
        if v not in self.consts:
            adr = CONST_BASE + len(self.consts)
            assert adr < PRIV_BASE, "no room for another constant"
            self.consts[v] = adr
            self.rf[adr] = v
        return self.consts[v]

    def org(self, a):
        self.loc = a

    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = self.loc

    def w(self, comment="", **f):
        assert self.loc not in self.words, f"address {self.loc:03x} used twice"
        f.setdefault("sz", S_W)
        for k in f:
            assert k in FIELDS, k
        self.words[self.loc] = (f, comment)
        self.loc += 1

    def encode(self, f):
        v = 0
        for k, x in f.items():
            if isinstance(x, str):
                x = self.labels[x]
            lsb, width = FIELDS[k]
            assert 0 <= x < (1 << width), (k, x)
            v |= x << lsb
        return v


def program():
    a = Asm()
    w, label = a.w, a.label
    C_PSW0 = a.const(0x10000000)
    C_00FFFFFF = a.const(0x00ffffff)
    C_FFFFF000 = a.const(0xfffff000)
    C_IRQAND = a.const(0xd4f8ffff)     # an interrupt clears EL, IE, TE, TP, AE and EM ...
    C_IRQOR = a.const(0x90000000)      # ... and sets IS and ASA
    C_4 = a.const(4)                   # the OV flag
    C_SIGN = a.const(0x80000000)
    C_FFFF0000 = a.const(0xffff0000)
    C_NOV = a.const(0xb)               # the flags without OV
    C_100 = a.const(100)               # (ADDDC SUBDC SUBRDC)
    for n, v in ((7, 0x70), (8, 0xe000), (9, 0x6000), (15, 0xf002)):   # SYCW, TKCW, PIR, PSW2
        a.rf[PRIV_BASE + n] = v

    def from_sh(dst, **f):
        """dst <- SH"""
        w(f.pop("c", ""), asel=CONST, ca=dst, asrc=A_SH, bsrc=B_SMALL, cb=0, alu=ADD, we=1, **f)

    def neg(reg, **f):
        """reg <- 0 - reg"""
        w(f.pop("c", ""), asel=CONST, ca=reg, asrc=A_ZERO, bsel=CONST, cb=reg, alu=SUB, we=1, **f)

    def test(reg, **f):
        """the sign and zero of reg for a branch two words on"""
        w(f.pop("c", ""), asel=CONST, ca=reg, bsrc=B_SMALL, cb=0, alu=ADD, **f)

    def push(c, **f):
        """SP <- SP - 4, MDR to the stack"""
        w(c, asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=SUB, we=1, mar=1, mem=M_WR, msz=S_W, **f)

    def top(c, **f):
        """read the word on top of the stack"""
        w(c, asel=CONST, ca=SP, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, **f)

    def drop(**f):
        w("SP <- SP + 4", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=ADD, we=1, **f)

    def mov(dst, src, **f):
        """dst <- src, two register file words"""
        w(f.pop("c", ""), asel=CONST, ca=dst, bsel=CONST, cb=src, alu=PASSB, we=1, **f)

    # ------------------------------------------------------------ reset, fetch
    label("RESET")
    w("PSW <- 10000000", asel=CONST, ca=PSWI, bsel=CONST, cb=C_PSW0, alu=PASSB, we=1, xdst=X_PSW)
    w("PC <- FFFFFFF0", bsrc=B_SMALL, cb=15, alu=NOTB, xdst=X_JUMP)
    label("FETCH")
    w("the opcode; PC <- IP", isf=I_B, ild=L_OPC, misc=M_COMMIT)
    w("look at the byte after it; an interrupt?", isf=I_PEEK, ild=L_FLG, misc=M_OSEL0,
      seq=BR, cond=C_IRQ, addr="IRQ")
    w("to the instruction", seq=DISP, key=K_ENTRY)

    label("E_TRAP")
    w("not implemented", seq=TRAP)
    label("STOP")
    w("", seq=JUMP, addr="STOP")
    label("E_NOP")
    w("", seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ interrupt
    # The opcode of the instruction that is not executed now has been fetched and PC points
    # at it: that is the return address. MAME's v60_do_irq.
    label("IRQ")
    w("IP <- PC", asrc=A_PC, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_JUMP)
    # The PSW changes first, and with it the stack pointer (MAME's v60WritePSW): SP goes to the
    # place of the old PSW's stack (ISP with IS set, else L0SP..L3SP by the level) and comes from
    # the interrupt stack pointer; the old PSW and PC are pushed on THAT stack. Virtua Racing and
    # Virtua Fighter run with IS set all the time (nothing changes for them), Star Wars does not.
    w("the PSW with its flags", asel=CONST, ca=PSWI, bsrc=B_SMALL, cb=15, alu=ANDN, we=1)
    w("", asel=CONST, ca=PSWI, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=OR, we=1)
    mov(T6, PSWI, c="T6 <- the old PSW", seq=CALL, addr="SPSLOT")
    w("")
    w("its stack pointer's place <- SP", asel=PRIV, bsel=CONST, cb=SP, alu=PASSB, we=1)
    w("the new PSW", asel=CONST, ca=PSWI, bsel=CONST, cb=C_IRQAND, alu=AND, we=1)
    w("", asel=CONST, ca=PSWI, bsel=CONST, cb=C_IRQOR, alu=OR, we=1, xdst=X_PSW, seq=CALL, addr="SPSLOT")
    w("")
    w("SP <- the interrupt stack pointer", asel=CONST, ca=SP, bsel=PRIV, alu=PASSB, we=1)
    w("MDR <- the old PSW", bsel=CONST, cb=T6, alu=PASSB, xdst=X_MDR)
    w("push it", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=SUB, we=1, mar=1, mem=M_WR, msz=S_W)
    w("MDR <- PC", asrc=A_PC, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_MDR)
    w("push it", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=SUB, we=1, mar=1, mem=M_WR, msz=S_W)
    w("SBR", bsrc=B_SMALL, cb=P_SBR, alu=PASSB, misc=M_KRN1)
    w("", misc=M_IACK)
    w("", asel=CONST, ca=TA, bsel=PRIV, alu=PASSB, we=1)
    w("its page", asel=CONST, ca=TA, bsel=CONST, cb=C_FFFFF000, alu=AND, we=1)
    w("the vector", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_STAT, cb=1, alu=ADD, mar=1,
      mem=M_RD, msz=S_W)
    w("PC <- vector", bsrc=B_MDR, alu=PASSB, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    # SPSLOT: operand 2's register number <- the privileged register that holds the stack pointer
    # for the PSW as it is (in PSWI): 0, ISP, with IS (bit 28) set, else 1 + level (bits 25:24):
    # L0SP..L3SP. The caller uses it (asel or bsel PRIV) two words later. Takes SH, CNT, T7.
    label("SPSLOT")
    w("SH <- PSW", bsel=CONST, cb=PSWI, alu=PASSB, xdst=X_SH)
    w("CNT <- 24", bsrc=B_SMALL, cb=24, alu=PASSB, xdst=X_CNT)
    w("")
    w(">> 24", smd=SM_SHR, seq=LOOP)
    w("T7 <- the level", asel=CONST, ca=T7, asrc=A_SH, bsrc=B_SMALL, cb=3, alu=AND, we=1)
    w("+ 1", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    w("IS?", asrc=A_SH, bsrc=B_SMALL, cb=16, alu=AND)
    w("")
    w("", seq=BR, cond=C_UZ, addr="SPSLOT_L")
    w("the interrupt stack pointer", asel=CONST, ca=T7, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    label("SPSLOT_L")
    w("which", bsel=CONST, cb=T7, alu=PASSB, misc=M_KRN1, seq=RET)

    # ------------------------------------------------------------ addressing modes
    # AMR: the value of the current operand to V. AMW: its place, MAR or a register (class).
    # The mode byte is fetched here; F3R, F3W take the byte that FETCH has latched (format III).
    for name, tab in (("AMR", "TAB_R"), ("AMW", "TAB_W")):
        label(name)
        w("the mode byte", isf=I_B, ild=L_MOD)
        w("")
        w("by mode", seq=DISP, key=K_MODE, addr=tab)
    label("F3R")
    w("take the mode byte", isf=I_B, seq=DISP, key=K_MODE, addr="TAB_R")
    label("F3W")
    w("take the mode byte", isf=I_B, seq=DISP, key=K_MODE, addr="TAB_W")

    label("RD_INC")
    w("Rn <- Rn + size", asel=MODB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    label("RD_FIN")
    w("V <- MDR", asel=COSEL, ca=V0, bsrc=B_MDR, alu=PASSB, we=1, seq=RET)
    label("RD_IND")
    w("the pointer", bsrc=B_MDR, alu=PASSB, mar=1, mem=M_RD, msz=S_CUR, seq=JUMP, addr="RD_FIN")
    label("W_INC")
    w("Rn <- Rn + size", asel=MODB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1, seq=RET)
    label("WR_IND")
    w("the pointer", bsrc=B_MDR, alu=PASSB, mar=1, misc=M_KMEM, seq=RET)
    # disp2[disp1[Rn]]: the pointer is in MDR, the second displacement follows
    for k, isf in enumerate((I_BS, I_HS, I_W)):
        label(f"RD_DD{k}")
        w("the pointer", asel=CONST, ca=TAM, bsrc=B_MDR, alu=PASSB, we=1)
        w("+ displacement", isf=isf, asel=CONST, ca=TAM, bsrc=B_ISD, alu=ADD, mar=1,
          mem=M_RD, msz=S_CUR, seq=JUMP, addr="RD_FIN")
        label(f"WR_DD{k}")
        w("the pointer", asel=CONST, ca=TAM, bsrc=B_MDR, alu=PASSB, we=1)
        w("+ displacement", isf=isf, asel=CONST, ca=TAM, bsrc=B_ISD, alu=ADD, mar=1,
          misc=M_KMEM, seq=RET)
    # indexed: the base address is in TAM, the index register in the second mode byte
    label("RDX")
    w("")
    w("by base mode", seq=DISP, key=K_BASE, addr="TAB_RX")
    label("WRX")
    w("")
    w("by base mode", seq=DISP, key=K_BASE, addr="TAB_WX")
    label("RDX_IND")
    w("the pointer", asel=CONST, ca=TAM, bsrc=B_MDR, alu=PASSB, we=1)
    label("RDX_FIN")
    w("+ index * size", asel=CONST, ca=TAM, bsel=MOD2, bsrc=B_RFSH, sz=S_CUR, alu=ADD, mar=1,
      mem=M_RD, msz=S_CUR, seq=JUMP, addr="RD_FIN")
    label("WRX_IND")
    w("the pointer", asel=CONST, ca=TAM, bsrc=B_MDR, alu=PASSB, we=1)
    label("WRX_FIN")
    w("+ index * size", asel=CONST, ca=TAM, bsel=MOD2, bsrc=B_RFSH, sz=S_CUR, alu=ADD, mar=1,
      misc=M_KMEM, seq=RET)

    disp = ((I_BS, "disp8"), (I_HS, "disp16"), (I_W, "disp32"))

    def tables(rd):
        """the mode tables for reading (rd) or for the place only"""
        t = "R" if rd else "W"
        base = {"R": 0x400, "W": 0x480}[t]
        # what a mode's last word does once MAR holds the operand's address
        fin = dict(mem=M_RD, msz=S_CUR, seq=JUMP, addr="RD_FIN") if rd else dict(misc=M_KMEM, seq=RET)
        ind = dict(mem=M_RD, msz=S_W, seq=JUMP)            # a pointer is read first

        a.org(base)
        label("TAB_" + t)                                  # {m, mode byte [7:5]}
        for k, (isf, nm) in enumerate(disp):
            a.org(base + k)
            w(nm + "[Rn]", isf=isf, asel=MODB, bsrc=B_ISD, alu=ADD, mar=1, **fin)
            a.org(base + 4 + k)
            w(f"[{nm}[Rn]]", isf=isf, asel=MODB, bsrc=B_ISD, alu=ADD, mar=1,
              addr=("RD_IND" if rd else "WR_IND"), **ind)
            a.org(base + 8 + k)
            w(f"{nm}[{nm}[Rn]]", isf=isf, asel=MODB, bsrc=B_ISD, alu=ADD, mar=1,
              addr=f"{t}D_DD{k}" if False else (f"RD_DD{k}" if rd else f"WR_DD{k}"), **ind)
        a.org(base + 3)
        w("[Rn]", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, **fin)
        a.org(base + 7)
        w("group 7", seq=DISP, key=K_G7, addr="TAB_" + t + "7")
        a.org(base + 11)
        if rd:
            w("Rn", asel=COSEL, ca=V0, bsel=MODB, alu=PASSB, we=1, seq=RET)
            w("[Rn+]", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_CUR,
              seq=JUMP, addr="RD_INC")
            w("[-Rn]", asel=MODB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=SUB, we=1, mar=1, **fin)
        else:
            w("Rn", misc=M_KREG, seq=RET)
            w("[Rn+]", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, misc=M_KMEM,
              seq=JUMP, addr="W_INC")
            w("[-Rn]", asel=MODB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=SUB, we=1, mar=1, **fin)
        w("indexed: the base mode's byte", isf=I_B, ild=L_MOD, seq=JUMP, addr=t + ("DX" if rd else "RX"))

        g7 = base + 0x20
        a.org(g7)
        label("TAB_" + t + "7")                            # mode byte [4:0]
        if rd:
            for k in range(16):
                a.org(g7 + k)
                w("#quick", asel=COSEL, ca=V0, bsrc=B_SMALL, ksel=KS_QUICK, alu=PASSB, we=1, seq=RET)
            a.org(g7 + 20)
            w("#imm", isf=I_CUR, asel=COSEL, ca=V0, bsrc=B_ISD, alu=PASSB, we=1, seq=RET)
        for k, (isf, nm) in enumerate(disp):
            a.org(g7 + 16 + k)
            w(nm + "[PC]", isf=isf, asrc=A_PC, bsrc=B_ISD, alu=ADD, mar=1, **fin)
            a.org(g7 + 24 + k)
            w(f"[{nm}[PC]]", isf=isf, asrc=A_PC, bsrc=B_ISD, alu=ADD, mar=1,
              addr=("RD_IND" if rd else "WR_IND"), **ind)
            a.org(g7 + 28 + k)
            w(f"{nm}[{nm}[PC]]", isf=isf, asrc=A_PC, bsrc=B_ISD, alu=ADD, mar=1,
              addr=(f"RD_DD{k}" if rd else f"WR_DD{k}"), **ind)
        a.org(g7 + 19)
        w("address", isf=I_W, asrc=A_ZERO, bsrc=B_ISD, alu=ADD, mar=1, **fin)
        a.org(g7 + 27)
        w("[address]", isf=I_W, asrc=A_ZERO, bsrc=B_ISD, alu=ADD, mar=1,
          addr=("RD_IND" if rd else "WR_IND"), **ind)

        # indexed: the base mode by its byte's [7:5], the base address to TAM
        xfin = t + ("DX_FIN" if rd else "RX_FIN")
        xind = t + ("DX_IND" if rd else "RX_IND")
        bx = base + 0x40
        a.org(bx)
        label("TAB_" + t + "X")
        for k, (isf, nm) in enumerate(disp):
            a.org(bx + k)
            w(nm + "[Rn](Rx)", isf=isf, asel=MODB, bsel=CONST, cb=TAM, bsrc=B_ISD, alu=ADD, we=1,
              xdst=X_WB, seq=JUMP, addr=xfin)
            a.org(bx + 4 + k)
            w(f"[{nm}[Rn]](Rx)", isf=isf, asel=MODB, bsrc=B_ISD, alu=ADD, mar=1, addr=xind, **ind)
        a.org(bx + 3)
        w("[Rn](Rx)", asel=CONST, ca=TAM, bsel=MODB, alu=PASSB, we=1, seq=JUMP, addr=xfin)
        a.org(bx + 7)
        w("group 7", seq=DISP, key=K_G7, addr="TAB_" + t + "X7")
        bx7 = base + 0x60
        a.org(bx7)
        label("TAB_" + t + "X7")
        for k, (isf, nm) in enumerate(disp):
            a.org(bx7 + 16 + k)
            w(nm + "[PC](Rx)", isf=isf, asrc=A_PC, bsel=CONST, cb=TAM, bsrc=B_ISD, alu=ADD, we=1,
              xdst=X_WB, seq=JUMP, addr=xfin)
            a.org(bx7 + 24 + k)
            w(f"[{nm}[PC]](Rx)", isf=isf, asrc=A_PC, bsrc=B_ISD, alu=ADD, mar=1, addr=xind, **ind)
        a.org(bx7 + 19)
        w("address(Rx)", isf=I_W, asel=CONST, ca=TAM, bsrc=B_ISD, alu=PASSB, we=1, seq=JUMP, addr=xfin)
        a.org(bx7 + 27)
        w("[address](Rx)", isf=I_W, asrc=A_ZERO, bsrc=B_ISD, alu=ADD, mar=1, addr=xind, **ind)

    code = a.loc                                           # the routines go on below the tables
    tables(True)
    tables(False)
    a.org(code)

    # ------------------------------------------------------------ two-operand formats
    # Format I has one addressing mode and a register in the flag byte, format II two modes.
    # DEC_W: V0 <- operand 1, the place of operand 2. DEC_RW: and V1 <- operand 2.
    # DEC_RV: V0, V1 <- the two operands. All leave operand 2 the current one.
    label("AMRW")                                          # place and value of operand 2
    w("its place", seq=CALL, addr="AMW")
    w("")
    w("a register?", seq=BR, cond=C_K1REG, addr="AMRW_R")
    w("read it", mem=M_RD, msz=S_CUR)
    w("V1 <- MDR", asel=CONST, ca=V1, bsrc=B_MDR, alu=PASSB, we=1, seq=RET)
    label("AMRW_R")
    w("V1 <- Rn", asel=CONST, ca=V1, bsel=KRN1, alu=PASSB, we=1, seq=RET)

    for name, second in (("DEC_W", "AMW"), ("DEC_RW", "AMRW"), ("DEC_RV", "AMR")):
        label(name)
        w("take the flag byte; format II?", isf=I_B, seq=BR, cond=C_F2, addr=name + "_F2")
        w("is operand 1 the addressing mode?", seq=BR, cond=C_D, addr=name + "_AR")
        w("V0 <- Rn; operand 2", asel=CONST, ca=V0, bsel=FLGB, alu=PASSB, we=1, misc=M_OSEL1,
          seq=JUMP, addr=second)
        label(name + "_AR")
        w("operand 1", seq=CALL, addr="AMR")
        w("operand 2 is the register", misc=M_OSEL1)
        if second == "AMW":
            w("", misc=M_KFLG, seq=RET)
        else:
            w("V1 <- Rn", asel=CONST, ca=V1, bsel=FLGB, alu=PASSB, we=1, misc=M_KFLG, seq=RET)
        label(name + "_F2")
        w("operand 1", seq=CALL, addr="AMR")
        w("operand 2", misc=M_OSEL1, seq=JUMP, addr=second)

    label("STORE")                                         # V1 to operand 2, then the next instruction
    w("MDR <- V1; a register?", bsel=CONST, cb=V1, alu=PASSB, xdst=X_MDR, seq=BR, cond=C_K1REG,
      addr="STORE_R")
    w("write", mem=M_WR, msz=S_CUR, seq=JUMP, addr="FETCH")
    label("STORE_R")
    w("Rn <- V1", asel=KRN1, bsel=CONST, cb=V1, alu=PASSB, sz=S_CUR, we=1, mrg=1, seq=JUMP, addr="FETCH")

    # format III: one operand, the current one stays operand 1
    label("F3RW")                                          # place and value
    w("its place", seq=CALL, addr="F3W")
    w("")
    w("a register?", seq=BR, cond=C_K0REG, addr="F3RW_R")
    w("read it", mem=M_RD, msz=S_CUR)
    w("V0 <- MDR", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1, seq=RET)
    label("F3RW_R")
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=KRN0, alu=PASSB, we=1, seq=RET)
    label("STORE0")                                        # V0 to operand 1
    w("MDR <- V0; a register?", bsel=CONST, cb=V0, alu=PASSB, xdst=X_MDR, seq=BR, cond=C_K0REG,
      addr="STORE0_R")
    w("write", mem=M_WR, msz=S_CUR, seq=JUMP, addr="FETCH")
    label("STORE0_R")
    w("Rn <- V0", asel=KRN0, bsel=CONST, cb=V0, alu=PASSB, sz=S_CUR, we=1, mrg=1, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ MOV and its kin
    label("E_MOV")                                         # also MOVT: the store truncates
    w("", seq=CALL, addr="DEC_W")
    mov(V1, V0, c="V1 <- V0", seq=JUMP, addr="STORE")
    label("E_MOVX")                                        # MOVZ, MOVS: extend from operand 1's size
    w("", seq=CALL, addr="DEC_W")
    w("", misc=M_OSEL0)
    w("V1 <- V0 extended", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=A_INSTR, sz=S_CUR, we=1,
      misc=M_OSEL1, seq=JUMP, addr="STORE")
    label("E_MOVEA")                                       # the address of operand 1
    w("take the flag byte; format II?", isf=I_B, seq=BR, cond=C_F2, addr="MOVEA_F2")
    w("operand 1's place", seq=CALL, addr="AMW")
    w("V1 <- MAR", asel=CONST, ca=V1, bsrc=B_MAR, alu=PASSB, we=1, misc=M_OSEL1)
    w("operand 2 is the register", misc=M_KFLG)
    w("", seq=JUMP, addr="STORE")
    label("MOVEA_F2")
    w("operand 1's place", seq=CALL, addr="AMW")
    w("V1 <- MAR", asel=CONST, ca=V1, bsrc=B_MAR, alu=PASSB, we=1, misc=M_OSEL1, seq=CALL, addr="AMW")
    w("", seq=JUMP, addr="STORE")
    # MOV.D: 64 bits, as MAME's opMOVD: both operands decoded as places (ReadAMAddress), the
    # low word at the address and the high word 4 above it, or a register and the one above it;
    # no flags. The places come from AMD: as AMW, but [Rn+] and [-Rn] step by 8 (TAB_D). Virtua
    # Racing moves the best times with it after a race (format I) and pushes the play times
    # in the test menu's book keeping (format II, `mov.d F0[R20], [-SP]`).
    label("E_MOVD")
    w("take the flag byte; format II?", isf=I_B, seq=BR, cond=C_F2, addr="MOVD_F2")
    w("is operand 1 the addressing mode?", seq=BR, cond=C_D, addr="MOVD_AR")
    w("operand 1 the flag byte's register pair; operand 2 current", misc=M_OSEL1)
    w("its register: the flag byte's (for now)", misc=M_KFLG)
    w("and the one above", misc=M_KRN0P)
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=KRN1, alu=PASSB, we=1)
    w("V1 <- Rn+1", asel=CONST, ca=V1, bsel=KRN0, alu=PASSB, we=1)
    w("operand 2's place", seq=CALL, addr="AMD")
    label("MOVD_WR")
    w("")
    w("a register?", seq=BR, cond=C_K1REG, addr="MOVD_R")
    w("MDR <- V0", bsel=CONST, cb=V0, alu=PASSB, xdst=X_MDR)
    w("write the low word", mem=M_WR, msz=S_W)
    w("MDR <- V1", bsel=CONST, cb=V1, alu=PASSB, xdst=X_MDR)
    w("write the high word at MAR + 4", asel=CONST, ca=a.const(4), bsrc=B_MAR, alu=ADD, mar=1,
      mem=M_WR, msz=S_W, seq=JUMP, addr="FETCH")
    label("MOVD_R")                                        # to operand 2's register pair
    w("and the register above", misc=M_KRN0P)
    w("")
    w("Rn <- V0", asel=KRN1, bsel=CONST, cb=V0, alu=PASSB, we=1)
    w("Rn+1 <- V1", asel=KRN0, bsel=CONST, cb=V1, alu=PASSB, we=1, seq=JUMP, addr="FETCH")
    label("MOVD_AR")                                       # operand 1 the addressing mode
    w("operand 1's place", seq=CALL, addr="AMD")
    w("")
    w("a register?", seq=BR, cond=C_K0REG, addr="MOVD_RR")
    w("read the low word", mem=M_RD, msz=S_W)
    w("V0 <- MDR", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1)
    w("read the high word at MAR + 4", asel=CONST, ca=a.const(4), bsrc=B_MAR, alu=ADD, mar=1,
      mem=M_RD, msz=S_W)
    w("V1 <- MDR", asel=CONST, ca=V1, bsrc=B_MDR, alu=PASSB, we=1)
    label("MOVD_TO")                                       # V0, V1 to the flag byte's register pair
    w("operand 2 current", misc=M_OSEL1)
    w("its register: the flag byte's", misc=M_KFLG)
    w("and the one above", misc=M_KRN0P)
    w("")
    w("Rn <- V0", asel=KRN1, bsel=CONST, cb=V0, alu=PASSB, we=1)
    w("Rn+1 <- V1", asel=KRN0, bsel=CONST, cb=V1, alu=PASSB, we=1, seq=JUMP, addr="FETCH")
    label("MOVD_RR")                                       # operand 1 a register pair too
    w("operand 2 current", misc=M_OSEL1)
    w("its register: the mode byte's", misc=M_KREG)
    w("and the one above", misc=M_KRN0P)
    w("")
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=KRN1, alu=PASSB, we=1)
    w("V1 <- Rn+1", asel=CONST, ca=V1, bsel=KRN0, alu=PASSB, we=1, seq=JUMP, addr="MOVD_TO")
    label("MOVD_F2")                                       # two addressing modes
    w("operand 1's place", seq=CALL, addr="AMD")
    w("")
    w("a register?", seq=BR, cond=C_K0REG, addr="MOVD2_R")
    w("read the low word", mem=M_RD, msz=S_W)
    w("V0 <- MDR", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1)
    w("read the high word at MAR + 4", asel=CONST, ca=a.const(4), bsrc=B_MAR, alu=ADD, mar=1,
      mem=M_RD, msz=S_W)
    w("V1 <- MDR", asel=CONST, ca=V1, bsrc=B_MDR, alu=PASSB, we=1)
    label("MOVD2_TO")
    w("operand 2's place", misc=M_OSEL1, seq=CALL, addr="AMD")
    w("", seq=JUMP, addr="MOVD_WR")
    label("MOVD2_R")                                       # operand 1 a register pair
    w("and the register above", misc=M_KRN0P)
    w("")
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=KRN1, alu=PASSB, we=1)
    w("V1 <- Rn+1", asel=CONST, ca=V1, bsel=KRN0, alu=PASSB, we=1, seq=JUMP, addr="MOVD2_TO")
    # AMD: the place of a 64-bit operand
    label("AMD")
    w("the mode byte", isf=I_B, ild=L_MOD)
    w("")
    w("by mode", seq=DISP, key=K_MODE, addr="TAB_D")
    label("D_INC")
    w("Rn <- Rn + 8", asel=MODB, bsrc=B_SMALL, cb=8, alu=ADD, we=1, seq=RET)
    label("E_NOT")
    w("", seq=CALL, addr="DEC_W")
    w("V1 <- not V0", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=NOTB, sz=S_CUR, flg=F_LOGIC, we=1,
      seq=JUMP, addr="STORE")
    label("E_NEG")
    w("", seq=CALL, addr="DEC_W")
    w("V1 <- 0 - V0", asel=CONST, ca=V1, asrc=A_ZERO, bsel=CONST, cb=V0, alu=SUB, sz=S_CUR, flg=F_ALL,
      we=1, seq=JUMP, addr="STORE")

    # ------------------------------------------------------------ arithmetic and logic
    label("E_ALU")                                         # ADD ADDC SUB SUBC AND OR XOR
    w("", seq=CALL, addr="DEC_RW")
    w("V1 <- V1 op V0", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=A_INSTR, sz=S_CUR, flg=F_INSTR,
      we=1, seq=JUMP, addr="STORE")
    label("E_CMP")
    w("", seq=CALL, addr="DEC_RV")
    w("flags of V1 - V0", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=SUB, sz=S_CUR, flg=F_ALL,
      seq=JUMP, addr="FETCH")

    # TEST1 SET1 CLR1 NOT1: CY <- the bit, Z <- its complement; S and OV stay
    label("BITFLAGS")
    w("the bit's mask", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=BITM, we=1)
    w("the bit", asel=CONST, ca=V1, bsel=CONST, cb=T4, alu=AND)
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("without CY and Z", asel=CONST, ca=TB, bsrc=B_SMALL, cb=9, alu=ANDN, we=1, seq=BR, cond=C_UZ,
      addr="BIT_Z")
    w("CY", asel=CONST, ca=TB, bsrc=B_SMALL, cb=8, alu=OR, flg=F_LOAD, seq=RET)
    label("BIT_Z")
    w("Z", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=OR, flg=F_LOAD, seq=RET)
    label("E_TEST1")
    w("", seq=CALL, addr="DEC_RV")
    w("", seq=CALL, addr="BITFLAGS")
    w("", seq=JUMP, addr="FETCH")
    label("E_BIT1")
    w("", seq=CALL, addr="DEC_RW")
    w("", seq=CALL, addr="BITFLAGS")
    w("V1 <- V1 op mask", asel=CONST, ca=V1, bsel=CONST, cb=T4, alu=A_INSTR, we=1, seq=JUMP, addr="STORE")

    # ------------------------------------------------------------ I/O, PSW
    label("E_IN")                                          # operand 1 is the port's address
    w("take the flag byte; format II?", isf=I_B, seq=BR, cond=C_F2, addr="IN_F2")
    w("the port", seq=CALL, addr="AMW")
    w("read it", mem=M_RD, msz=S_CUR, misc=M_IO)
    w("V1 <- MDR", asel=CONST, ca=V1, bsrc=B_MDR, alu=PASSB, we=1, misc=M_OSEL1)
    w("operand 2 is the register", misc=M_KFLG)
    w("", seq=JUMP, addr="STORE")
    label("IN_F2")
    w("the port", seq=CALL, addr="AMW")
    w("read it", mem=M_RD, msz=S_CUR, misc=M_IO)
    w("V1 <- MDR", asel=CONST, ca=V1, bsrc=B_MDR, alu=PASSB, we=1, misc=M_OSEL1, seq=CALL, addr="AMW")
    w("", seq=JUMP, addr="STORE")
    label("E_OUT")                                         # operand 2 is the port's address
    w("", seq=CALL, addr="DEC_W")
    w("MDR <- V0", bsel=CONST, cb=V0, alu=PASSB, xdst=X_MDR, misc=M_OSEL0)
    w("write it", mem=M_WR, msz=S_CUR, misc=M_IO, seq=JUMP, addr="FETCH")

    label("E_UPDPSW")                                      # PSW <- PSW and not mask, or new and mask
    w("", seq=CALL, addr="DEC_RV")
    w("new, at its size", asel=CONST, ca=V0, bsel=CONST, cb=V0, alu=ZEXT, sz=S_CUR, we=1)
    w("mask, at its size", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=ZEXT, sz=S_CUR, we=1)
    w("only the low 24 bits", asel=CONST, ca=V1, bsel=CONST, cb=C_00FFFFFF, alu=AND, we=1)
    w("new and mask", asel=CONST, ca=V0, bsel=CONST, cb=V1, alu=AND, we=1)
    w("the PSW with its flags", asel=CONST, ca=PSWI, bsrc=B_SMALL, cb=15, alu=ANDN, we=1)
    w("", asel=CONST, ca=PSWI, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=OR, we=1)
    w("and not mask", asel=CONST, ca=PSWI, bsel=CONST, cb=V1, alu=ANDN, we=1)
    w("or new", asel=CONST, ca=PSWI, bsel=CONST, cb=V0, alu=OR, we=1, xdst=X_PSW, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ branches, calls
    label("E_BCC8")
    w("the condition", seq=BR, cond=C_CC, addr="BCC8_T")
    w("skip the displacement", isf=I_B, seq=JUMP, addr="FETCH")
    label("BCC8_T")
    w("PC <- PC + disp8", isf=I_BS, asrc=A_PC, bsrc=B_ISD, alu=ADD, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    label("E_BCC16")
    w("the condition", seq=BR, cond=C_CC, addr="BCC16_T")
    w("skip the displacement", isf=I_H, seq=JUMP, addr="FETCH")
    label("BCC16_T")
    w("PC <- PC + disp16", isf=I_HS, asrc=A_PC, bsrc=B_ISD, alu=ADD, xdst=X_JUMP, seq=JUMP, addr="FETCH")

    label("E_BSR")
    w("TA <- PC + disp16", isf=I_HS, asel=CONST, ca=TA, asrc=A_PC, bsrc=B_ISD, alu=ADD, we=1)
    label("CALL_TA")                                       # push IP, PC <- TA
    w("MDR <- IP", bsrc=B_IP, alu=PASSB, xdst=X_MDR)
    w("SP <- SP - 4, write there", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=SUB, we=1, mar=1,
      mem=M_WR, msz=S_W)
    w("PC <- TA", bsel=CONST, cb=TA, alu=PASSB, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    label("E_JSR")
    w("the address of the operand", seq=CALL, addr="F3W")
    w("TA <- MAR", asel=CONST, ca=TA, bsrc=B_MAR, alu=PASSB, we=1, seq=JUMP, addr="CALL_TA")
    label("E_JMP")
    w("the address of the operand", seq=CALL, addr="F3W")
    w("PC <- MAR", bsrc=B_MAR, alu=PASSB, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    label("E_RSR")
    w("read the return address", asel=CONST, ca=SP, bsrc=B_SMALL, cb=0, alu=ADD, mar=1,
      mem=M_RD, msz=S_W)
    w("SP <- SP + 4", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=ADD, we=1)
    w("PC <- MDR", bsrc=B_MDR, alu=PASSB, xdst=X_JUMP, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ one operand
    label("E_INCDEC")
    w("", seq=CALL, addr="F3RW")
    w("V0 <- V0 +- 1", asel=CONST, ca=V0, bsrc=B_SMALL, cb=1, alu=A_INSTR, sz=S_CUR, flg=F_ALL, we=1,
      seq=JUMP, addr="STORE0")
    label("E_TEST")                                        # Z S of the operand, CY = OV = 0
    w("", seq=CALL, addr="F3R")
    w("flags of V0 + 0", asel=CONST, ca=V0, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR, flg=F_ALL,
      seq=JUMP, addr="FETCH")
    label("E_PUSH")
    w("", seq=CALL, addr="F3R")
    w("MDR <- V0", bsel=CONST, cb=V0, alu=PASSB, xdst=X_MDR)
    w("SP <- SP - 4, write there", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=SUB, we=1, mar=1,
      mem=M_WR, msz=S_W, seq=JUMP, addr="FETCH")
    label("E_POP")
    w("read", asel=CONST, ca=SP, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_W)
    w("SP <- SP + 4", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=ADD, we=1)
    w("V0 <- MDR", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1, seq=CALL, addr="F3W")
    w("", seq=JUMP, addr="STORE0")

    # ------------------------------------------------------------ strings (format VII)
    # MOVCU, MOVCFU: copy min(length 1, length 2) elements upward, R28 and R27 the addresses
    # behind them; MOVCFU fills the rest of the destination with R26.
    label("E_STR")
    w("take the sub-opcode", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_STR")
    label("MOVC_DEC")                                      # TA, TB the addresses, T4, T5 the lengths, T6 the smaller
    w("the source", seq=CALL, addr="AMW")
    w("TA <- MAR", asel=CONST, ca=TA, bsrc=B_MAR, alu=PASSB, we=1)
    w("its length", isf=I_B, ild=L_MOD, asel=CONST, ca=T4, bsrc=B_ISD, alu=PASSB, we=1)
    w("", misc=M_OSEL1)
    w("in a register?", seq=BR, cond=C_MODB7, addr="MOVC_L1R")
    label("MOVC_L1")
    w("the destination", seq=CALL, addr="AMW")
    w("TB <- MAR", asel=CONST, ca=TB, bsrc=B_MAR, alu=PASSB, we=1)
    w("its length", isf=I_B, ild=L_MOD, asel=CONST, ca=T5, bsrc=B_ISD, alu=PASSB, we=1)
    w("")
    w("in a register?", seq=BR, cond=C_MODB7, addr="MOVC_L2R")
    label("MOVC_L2")
    w("length 1 - length 2", asel=CONST, ca=T4, bsel=CONST, cb=T5, alu=SUB)
    mov(T6, T5, c="count <- length 2")
    w("length 1 less?", seq=BR, cond=C_UC, addr="MOVC_MIN1")
    w("", seq=RET)
    label("MOVC_COPY")
    w("", seq=CALL, addr="MOVC_DEC")
    label("MOVC_CNT")
    w("count = 0?", asel=CONST, ca=T6, bsrc=B_SMALL, cb=0, alu=ADD)
    w("")
    w("", seq=BR, cond=C_UZ, addr="MOVC_DONE")
    label("MOVC_LOOP")
    w("read", asel=CONST, ca=TA, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_CUR)
    w("source + size", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    w("count - 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=SUB, we=1)
    w("write", asel=CONST, ca=TB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_WR, msz=S_CUR)
    w("destination + size", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1,
      seq=BR, cond=C_UZ, inv=1, addr="MOVC_LOOP")
    label("MOVC_DONE")
    mov(28, TA, c="R28 <- source")
    mov(27, TB, c="R27 <- destination", seq=RET)
    label("MOVC_L1R")
    w("length 1 <- Rn", asel=CONST, ca=T4, bsel=MODB, alu=PASSB, we=1, seq=JUMP, addr="MOVC_L1")
    label("MOVC_L2R")
    w("length 2 <- Rn", asel=CONST, ca=T5, bsel=MODB, alu=PASSB, we=1, seq=JUMP, addr="MOVC_L2")
    label("MOVC_MIN1")
    mov(T6, T4, c="count <- length 1", seq=RET)

    # CMPC: compare two strings element by element up to the shorter length, as MAME's opCMPSTR:
    # S = the first differing element of string 1 is the larger one (or, with all equal, string 1
    # is the longer one), Z = equal and equally long; R28, R27 <- the LENGTHS plus the offset
    # reached (MAME's quirk, not the addresses). Virtua Fighter compares the two copies of its
    # settings in the backup RAM with CMPC.H when the test menu's game assignments are left.
    label("E_CMPC")
    w("", seq=CALL, addr="MOVC_DEC")
    w("offset <- 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    w("T7 <- the flags", asel=CONST, ca=T7, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("S = Z = 0", asel=CONST, ca=T7, bsrc=B_SMALL, cb=3, alu=ANDN, we=1)
    label("CMPC_LOOP")
    w("count = 0?", asel=CONST, ca=T6, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_W)
    w("")
    w("", seq=BR, cond=C_UZ, addr="CMPC_END")
    w("read 1", asel=CONST, ca=TA, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_CUR)
    w("V0 <- element 1", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1)
    w("read 2", asel=CONST, ca=TB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_CUR)
    w("element 1 - element 2", asel=CONST, ca=V0, bsrc=B_MDR, alu=SUB, sz=S_W)
    w("(again, for the second branch)", asel=CONST, ca=V0, bsrc=B_MDR, alu=SUB, sz=S_W)
    w("smaller?", seq=BR, cond=C_UC, addr="CMPC_OUT")
    w("larger?", seq=BR, cond=C_UZ, inv=1, addr="CMPC_GT")
    w("address 1 + size", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    w("address 2 + size", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    w("offset + size", asel=CONST, ca=V1, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    w("count - 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=SUB, we=1, seq=JUMP, addr="CMPC_LOOP")
    label("CMPC_END")                                      # all equal: the lengths decide
    w("length 1 - length 2", asel=CONST, ca=T4, bsel=CONST, cb=T5, alu=SUB, sz=S_W)
    w("(again)", asel=CONST, ca=T4, bsel=CONST, cb=T5, alu=SUB, sz=S_W)
    w("shorter?", seq=BR, cond=C_UC, addr="CMPC_OUT")
    w("longer?", seq=BR, cond=C_UZ, inv=1, addr="CMPC_GT")
    w("Z <- 1", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=OR, we=1, seq=JUMP, addr="CMPC_OUT")
    label("CMPC_GT")
    w("S <- 1", asel=CONST, ca=T7, bsrc=B_SMALL, cb=2, alu=OR, we=1)
    label("CMPC_OUT")
    w("the flags", asel=CONST, ca=T7, bsrc=B_SMALL, cb=0, alu=OR, flg=F_LOAD)
    mov(28, T4, c="R28 <- length 1")
    w("+ offset", asel=CONST, ca=28, bsel=CONST, cb=V1, alu=ADD, we=1)
    mov(27, T5, c="R27 <- length 2")
    w("+ offset", asel=CONST, ca=27, bsel=CONST, cb=V1, alu=ADD, we=1, seq=JUMP, addr="FETCH")

    label("E_MOVCU")
    w("", seq=CALL, addr="MOVC_COPY")
    w("", seq=JUMP, addr="FETCH")
    label("E_MOVCFU")
    w("", seq=CALL, addr="MOVC_COPY")
    mov(T6, T5, c="rest <- length 2")
    w("- length 1", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=SUB, we=1)
    w("MDR <- R26", bsel=CONST, cb=26, alu=PASSB, xdst=X_MDR)
    w("none?", seq=BR, cond=C_ULE, addr="FETCH")
    label("MOVC_FILL")
    w("rest - 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=SUB, we=1)
    w("write", asel=CONST, ca=TB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_WR, msz=S_CUR)
    w("destination + size", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1,
      seq=BR, cond=C_UZ, inv=1, addr="MOVC_FILL")
    mov(27, TB, c="R27 <- destination", seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ multiply
    # Z S of the product at the size; OV if anything is left above it, as MAME has it (for a
    # byte or halfword the rest of the 32-bit product, for a word the high word)
    for name, smd in (("E_MULU", SM_MULU), ("E_MUL", SM_MULS)):
        label(name)
        w("", seq=CALL, addr="DEC_RW")
        w("extend operand 1", asel=CONST, ca=V0, bsel=CONST, cb=V0, alu=A_INSTR, sz=S_CUR, we=1)
        w("extend operand 2", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=A_INSTR, sz=S_CUR, we=1)
        w("multiply", asel=CONST, ca=V1, bsel=CONST, cb=V0, smd=smd)
        w("")
        w("{SH,SL} <- product", smd=SM_PROD, seq=JUMP, addr="MUL_FIN")
    label("MUL_FIN")
    w("V1 <- product, Z S", asel=CONST, ca=V1, bsrc=B_SL, alu=PASSB, sz=S_CUR, flg=F_LOGIC, we=1)
    w("its part at the size", asel=CONST, ca=T4, bsrc=B_SL, alu=ZEXT, sz=S_CUR, we=1,
      seq=BR, cond=C_WORD, addr="MUL_W")
    w("the bits above", asel=CONST, ca=T4, bsrc=B_SL, alu=XOR)
    w("")
    w("none?", seq=BR, cond=C_UZ, addr="STORE")
    label("SET_OV")                                        # then V1 to operand 2
    w("OV <- 1", asel=CONST, ca=C_4, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=OR, flg=F_LOAD,
      seq=JUMP, addr="STORE")
    label("MUL_W")
    w("the high word: none?", seq=BR, cond=C_SH0, addr="STORE")
    w("", seq=JUMP, addr="SET_OV")

    # ------------------------------------------------------------ divide
    # One quotient bit a clock. DIVGO: SL = dividend, T4 = divisor, CNT = 32 loaded at least
    # two words before; SL <- quotient, SH <- remainder.
    label("DIVGO")
    w("SH <- 0", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SH)
    w("a quotient bit", asrc=A_SH, bsel=CONST, cb=T4, alu=SUB, smd=SM_DIV, seq=LOOP)
    w("", seq=RET)
    label("DIV_Z")                                         # by zero: the operand stays
    w("Z S of the operand", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR, flg=F_LOGIC,
      seq=JUMP, addr="FETCH")

    for name, rem in (("E_DIVU", 0), ("E_REMU", 1)):
        label(name)
        w("", seq=CALL, addr="DEC_RW")
        w("SL <- dividend", bsel=CONST, cb=V1, alu=ZEXT, sz=S_CUR, xdst=X_SL)
        w("T4 <- divisor", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=ZEXT, sz=S_CUR, we=1)
        w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT)
        w("by zero?", seq=BR, cond=C_UZ, addr="DIV_Z")
        w("", seq=CALL, addr="DIVGO")
        if rem:
            from_sh(V1, c="V1 <- remainder, Z S", sz=S_CUR, flg=F_LOGIC, seq=JUMP, addr="STORE")
        else:
            w("V1 <- quotient, Z S", asel=CONST, ca=V1, bsrc=B_SL, alu=PASSB, sz=S_CUR, flg=F_LOGIC,
              we=1, seq=JUMP, addr="STORE")

    # signed: divide the magnitudes, T6 has the sign of the quotient, T7 of the remainder
    for name, rem in (("E_DIVS", 0), ("E_REMS", 1)):
        label(name)
        w("", seq=CALL, addr="DEC_RW")
        w("T5 <- dividend", asel=CONST, ca=T5, bsel=CONST, cb=V1, alu=SEXT, sz=S_CUR, we=1)
        mov(T7, T5)
        mov(T6, T5)
        w("T4 <- divisor", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=SEXT, sz=S_CUR, we=1)
        w("the sign of the quotient", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=XOR, we=1)
        test(T5, c="dividend negative? by zero?", seq=BR, cond=C_UZ, addr="DIV_Z")
        test(T4, c="divisor negative?")
        w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT, seq=BR, cond=C_US, addr=name + "_NA")
        w("", seq=BR, cond=C_US, addr=name + "_NB")
        label(name + "_GO")
        w("SL <- dividend", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SL, seq=CALL, addr="DIVGO")
        if rem:
            test(T7, c="the sign of the remainder")
            from_sh(V1, c="V1 <- remainder")
            w("", seq=BR, cond=C_US, addr="NEG_STORE")
            w("Z S", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR, flg=F_LOGIC,
              seq=JUMP, addr="STORE")
        else:
            test(T6, c="the sign of the quotient")
            w("V1 <- quotient", asel=CONST, ca=V1, bsrc=B_SL, alu=PASSB, we=1)
            w("", seq=BR, cond=C_US, addr="NEG_STORE")
            w("Z S; negative where it should not be?", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD,
              sz=S_CUR, flg=F_LOGIC)
            w("")
            w("the one overflow: the smallest number by -1", seq=BR, cond=C_US, addr="SET_OV")
            w("", seq=JUMP, addr="STORE")
        label(name + "_NA")
        neg(T5, c="its magnitude", seq=BR, cond=C_US, inv=1, addr=name + "_GO")
        label(name + "_NB")
        neg(T4, c="its magnitude", seq=JUMP, addr=name + "_GO")
    label("NEG_STORE")
    w("V1 <- -V1, Z S", asel=CONST, ca=V1, asrc=A_ZERO, bsel=CONST, cb=V1, alu=SUB, sz=S_CUR,
      flg=F_LOGIC, we=1, seq=JUMP, addr="STORE")

    # 64 bits by 32 (DIVX, DIVUX): operand 2 is a register pair, quotient to the lower and
    # remainder to the upper register; Z S of the quotient. UDIV64: T7:T5 by V0, CNT = 32.
    label("UDIV64")
    w("does the quotient fit in 32 bits?", asel=CONST, ca=T7, bsel=CONST, cb=V0, alu=SUB)
    w("SL <- low", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SL)
    w("SH <- high", bsel=CONST, cb=T7, alu=PASSB, xdst=X_SH, seq=BR, cond=C_UC, addr="UDIV_GO")
    w("no: the high half first, its remainder goes on", bsel=CONST, cb=T7, alu=PASSB, xdst=X_SL)
    w("", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SH)
    w("", asrc=A_SH, bsel=CONST, cb=V0, alu=SUB, smd=SM_DIV, seq=LOOP)
    w("SL <- low", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SL)
    w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT)
    w("")
    label("UDIV_GO")
    w("a quotient bit", asrc=A_SH, bsel=CONST, cb=V0, alu=SUB, smd=SM_DIV, seq=LOOP)
    w("", seq=RET)

    def pair():
        w("", seq=CALL, addr="DEC_W")
        w("the register above", misc=M_KRN0P)
        w("T5 <- low half; a register pair?", asel=CONST, ca=T5, bsel=KRN1, alu=PASSB, we=1,
          seq=BR, cond=C_K1REG, inv=1, addr="E_TRAP")
        w("T7 <- high half", asel=CONST, ca=T7, bsel=KRN0, alu=PASSB, we=1)

    label("E_DIVUX")
    pair()
    w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT)
    w("", seq=CALL, addr="UDIV64")
    w("Rn <- quotient, Z S", asel=KRN1, bsrc=B_SL, alu=PASSB, flg=F_ZS, we=1)
    w("Rn+1 <- remainder", asel=KRN0, asrc=A_SH, bsrc=B_SMALL, cb=0, alu=ADD, we=1, seq=JUMP, addr="FETCH")

    label("E_DIVX")
    pair()
    mov(TA, T7, c="the sign of the remainder")
    mov(T6, T7)
    w("the sign of the quotient", asel=CONST, ca=T6, bsel=CONST, cb=V0, alu=XOR, we=1)
    test(T7, c="dividend negative?")
    w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT)
    w("", seq=BR, cond=C_US, inv=1, addr="DIVX_1")
    neg(T5, c="its magnitude: low")
    w("high", asel=CONST, ca=T7, bsel=CONST, cb=T7, alu=NOTB, we=1)
    w("", seq=BR, cond=C_UZ, inv=1, addr="DIVX_1")
    w("a carry", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    label("DIVX_1")
    test(V0, c="divisor negative?")
    w("")
    w("", seq=BR, cond=C_US, inv=1, addr="DIVX_2")
    neg(V0, c="its magnitude")
    label("DIVX_2")
    w("", seq=CALL, addr="UDIV64")
    test(T6, c="the sign of the quotient")
    w("T4 <- quotient", asel=CONST, ca=T4, bsrc=B_SL, alu=PASSB, we=1)
    from_sh(T5, c="T5 <- remainder", seq=BR, cond=C_US, inv=1, addr="DIVX_3")
    neg(T4)
    label("DIVX_3")
    test(TA, c="the sign of the remainder")
    w("Rn <- quotient, Z S", asel=KRN1, bsel=CONST, cb=T4, alu=PASSB, flg=F_ZS, we=1)
    w("", seq=BR, cond=C_US, inv=1, addr="DIVX_4")
    neg(T5)
    label("DIVX_4")
    w("Rn+1 <- remainder", asel=KRN0, bsel=CONST, cb=T5, alu=PASSB, we=1, seq=JUMP, addr="FETCH")

    # 32 by 32 to 64 bits (MULX, MULUX): the product to the register pair of operand 2; S of
    # the high word, Z if both words are zero
    for name, smd in (("E_MULX", SM_MULS), ("E_MULUX", SM_MULU)):
        label(name)
        pair()
        w("multiply", asel=CONST, ca=T5, bsel=CONST, cb=V0, smd=smd)
        w("")
        w("{SH,SL} <- product", smd=SM_PROD)
        w("Rn <- low word", asel=KRN1, bsrc=B_SL, alu=PASSB, we=1)
        w("Rn+1 <- high word; S, and Z if it is zero", asel=KRN0, asrc=A_SH, bsrc=B_SMALL, cb=0, alu=ADD,
          flg=F_ZS, we=1)
        w("the low word zero too?", seq=BR, cond=C_UZ, addr="FETCH")
        w("no: the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
        w("Z <- 0", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=ANDN, flg=F_LOAD, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ shifts, rotates
    # One bit a clock. The count is a signed byte, negative to the right; counts beyond 63 are
    # not handled (CNT has six bits).
    for name, left, right, lflg in (("E_SHL", SM_SHL, SM_SHR, F_SHL), ("E_SHA", SM_SHL, SM_SAR, F_SHIFT),
                                    ("E_ROT", SM_ROL, SM_ROR, F_SHL)):
        label(name)
        w("", seq=CALL, addr="DEC_RW")
        w("SH <- operand", bsel=CONST, cb=V1, alu=PASSB, xdst=X_SH)
        w("T4 <- count", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=SEXT, sz=S_B, we=1)
        w("CNT <- count", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT)
        w("none?", seq=BR, cond=C_UZ, addr="SH_ZERO")
        w("to the right?", seq=BR, cond=C_US, addr=name + "_R")
        w("one bit left", smd=left, sz=S_CUR, seq=LOOP)
        from_sh(V1, c="V1 <- SH, flags", sz=S_CUR, flg=lflg, seq=JUMP, addr="STORE")
        label(name + "_R")
        w("CNT <- -count", asrc=A_ZERO, bsel=CONST, cb=T4, alu=SUB, xdst=X_CNT)
        w("")
        w("one bit right", smd=right, sz=S_CUR, seq=LOOP)
        from_sh(V1, c="V1 <- SH, flags", sz=S_CUR, flg=F_SHL, seq=JUMP, addr="STORE")
    # ROTC: rotate through the carry (to the left: Star Wars uses #4; to the right: E_ROTC_R below):
    # x + x + CY shifts the carry in and the top bit out, one bit a clock (the shifter runs
    # along only to count). MAME: S Z of the result, OV = 0, CY the last bit out.
    label("E_ROTC")
    w("", seq=CALL, addr="DEC_RW")
    w("T4 <- count", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=SEXT, sz=S_B, we=1)
    w("CNT <- count", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT)
    w("none?", seq=BR, cond=C_UZ, addr="SH_ZERO")
    w("to the right?", seq=BR, cond=C_US, addr="E_ROTC_R")
    w("one bit left through the carry", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=ADC, sz=S_CUR, flg=F_ALL,
      we=1, smd=SM_SHL, seq=LOOP)
    w("Z S, OV = 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR, flg=F_LOGIC, seq=JUMP,
      addr="STORE")
    label("SH_ZERO")
    w("Z S of the operand, CY = OV = 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR,
      flg=F_ALL, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ privileged registers, PSW
    label("E_LDPR")                                        # operand 1 a register or a constant
    w("", seq=CALL, addr="DEC_RV")
    w("which", bsel=CONST, cb=V1, alu=PASSB, misc=M_KRN1)
    w("")
    w("it <- operand 1", asel=PRIV, bsel=CONST, cb=V0, alu=PASSB, we=1, seq=JUMP, addr="FETCH")
    # STPR: operand 2 <- a privileged register (the number is operand 1). Built for a memory
    # destination and for format I with the register in the flag byte (stpr #n, Rn: Star Wars).
    label("E_STPR")
    w("", seq=CALL, addr="DEC_W")
    w("which", bsel=CONST, cb=V0, alu=PASSB, misc=M_KRN1)
    w("")
    w("V1 <- it; into a register?", asel=CONST, ca=V1, bsel=PRIV, alu=PASSB, we=1, seq=BR, cond=C_K1REG, addr="STPR_R")
    w("MDR <- V1", bsel=CONST, cb=V1, alu=PASSB, xdst=X_MDR)
    w("write", mem=M_WR, msz=S_W, seq=JUMP, addr="FETCH")
    label("STPR_R")
    w("format II?", seq=BR, cond=C_F2, addr="E_TRAP")
    w("the register is operand 1?", seq=BR, cond=C_D, inv=1, addr="E_TRAP")
    w("Rn <- V1", asel=FLGB, bsel=CONST, cb=V1, alu=PASSB, we=1, seq=JUMP, addr="FETCH")
    label("E_GETPSW")
    w("the PSW with its flags", asel=CONST, ca=PSWI, bsrc=B_SMALL, cb=15, alu=ANDN, we=1)
    w("", asel=CONST, ca=PSWI, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=OR, we=1)
    mov(V0, PSWI, seq=CALL, addr="F3W")
    w("", seq=JUMP, addr="STORE0")
    label("E_SETF")                                        # 1 or 0 by the condition in operand 1
    w("", seq=CALL, addr="DEC_W")
    w("the condition", bsel=CONST, cb=V0, alu=PASSB, misc=M_CCR)
    w("V1 <- 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    w("true?", seq=BR, cond=C_CC, addr="SETF_1")
    w("", seq=JUMP, addr="STORE")
    label("SETF_1")
    w("V1 <- 1", asel=CONST, ca=V1, bsrc=B_SMALL, cb=1, alu=PASSB, we=1, seq=JUMP, addr="STORE")

    # ------------------------------------------------------------ procedures
    label("E_CALL")                                        # push AP, AP <- address 2, call address 1
    w("take the flag byte", isf=I_B, seq=BR, cond=C_F2, inv=1, addr="E_TRAP")
    w("the target", seq=CALL, addr="AMW")
    w("TA <- MAR", asel=CONST, ca=TA, bsrc=B_MAR, alu=PASSB, we=1, misc=M_OSEL1, seq=CALL, addr="AMW")
    w("MDR <- AP", bsel=CONST, cb=29, alu=PASSB, xdst=X_MDR)
    w("AP <- address of operand 2", asel=CONST, ca=29, bsrc=B_MAR, alu=PASSB, we=1)
    push("push the old AP", seq=JUMP, addr="CALL_TA")
    for name, what in (("E_RET", 29), ("E_RETIS", PSWI)):  # PC, then AP or PSW from the stack
        label(name)
        w("", seq=CALL, addr="F3R")
        top("read the return address", msz=S_W)
        w("TA <- MDR", asel=CONST, ca=TA, bsrc=B_MDR, alu=PASSB, we=1)
        w("read the second word", asel=CONST, ca=SP, bsrc=B_SMALL, cb=4, alu=ADD, we=1, mar=1,
          mem=M_RD, msz=S_W)
        drop()
        w("SP <- SP + operand", asel=CONST, ca=SP, bsel=CONST, cb=V0, alu=ADD, we=1)
        if what == PSWI:                                   # the stack pointer changes with the PSW (see IRQ)
            w("", seq=CALL, addr="SPSLOT")
            w("")
            w("the old PSW's stack pointer's place <- SP", asel=PRIV, bsel=CONST, cb=SP, alu=PASSB, we=1)
            w("PSW <- MDR", asel=CONST, ca=PSWI, bsrc=B_MDR, alu=PASSB, we=1, xdst=X_PSW, seq=CALL, addr="SPSLOT")
            w("")
            w("SP <- the new PSW's stack pointer", asel=CONST, ca=SP, bsel=PRIV, alu=PASSB, we=1)
        else:
            w("AP <- MDR", asel=CONST, ca=what, bsrc=B_MDR, alu=PASSB, we=1)
        w("PC <- TA", bsel=CONST, cb=TA, alu=PASSB, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    label("E_PREPARE")
    w("", seq=CALL, addr="F3R")
    w("MDR <- FP", bsel=CONST, cb=30, alu=PASSB, xdst=X_MDR)
    push("push it")
    mov(30, SP, c="FP <- SP")
    w("SP <- SP - operand", asel=CONST, ca=SP, bsel=CONST, cb=V0, alu=SUB, we=1, seq=JUMP, addr="FETCH")
    label("E_DISPOSE")
    w("SP <- FP, read the old FP", asel=CONST, ca=SP, bsel=CONST, cb=30, alu=PASSB, we=1, mar=1,
      mem=M_RD, msz=S_W)
    drop()
    w("FP <- MDR", asel=CONST, ca=30, bsrc=B_MDR, alu=PASSB, we=1, seq=JUMP, addr="FETCH")

    # PUSHM: bit 31 the PSW, then R30 down to R0. The list is in SH with the bit of the next
    # register on top; two clocks for a register that is not in it, done when SH is empty.
    label("E_PUSHM")
    w("", seq=CALL, addr="F3R")
    w("SH <- list", bsel=CONST, cb=V0, alu=PASSB, xdst=X_SH)
    w("R30 first", asel=CONST, ca=T4, bsrc=B_SMALL, cb=30, alu=PASSB, we=1, misc=M_KRN1)
    w("bit 31: the PSW?", smd=SM_SHL, seq=BR, cond=C_SH31, addr="PM_PSW")
    w("")
    label("PM_L0")
    w("this register? the next bit to the top", smd=SM_SHL, seq=BR, cond=C_SH31, addr="PM_PUSH")
    label("PM_L1")
    w("the register below; more?", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=SUB, we=1, misc=M_KRN1,
      seq=BR, cond=C_SH0, inv=1, addr="PM_L0")
    w("", seq=JUMP, addr="FETCH")
    label("PM_PUSH")
    w("MDR <- Rn", bsel=KRN1, alu=PASSB, xdst=X_MDR)
    push("push it", seq=JUMP, addr="PM_L1")
    label("PM_PSW")
    w("the PSW with its flags", asel=CONST, ca=PSWI, bsrc=B_SMALL, cb=15, alu=ANDN, we=1)
    w("", asel=CONST, ca=PSWI, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=OR, we=1, xdst=X_MDR)
    push("push it", seq=JUMP, addr="PM_L0")

    # POPM: R0 up to R30, then bit 31, the low half of the PSW. The bit of the next register
    # is the one shifted out of SH; after a pop the loop must look at it before it may stop.
    label("E_POPM")
    w("", seq=CALL, addr="F3R")
    w("SH <- list without bit 31", asel=CONST, ca=V0, bsel=CONST, cb=C_SIGN, alu=ANDN, xdst=X_SH)
    w("R0 first", asel=CONST, ca=T4, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, misc=M_KRN1)
    w("bit 0 out", smd=SM_SHR)
    w("")
    label("PO_L0")
    w("this register? the next bit out", smd=SM_SHR, seq=BR, cond=C_SC, addr="PO_POP")
    w("the register above; more?", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=ADD, we=1, misc=M_KRN1,
      seq=BR, cond=C_SH0, inv=1, addr="PO_L0")
    test(V0, c="bit 31: the PSW?")
    w("")
    w("", seq=BR, cond=C_US, addr="PO_PSW")
    w("", seq=JUMP, addr="FETCH")
    label("PO_POP")
    top("read", msz=S_W)
    drop()
    w("Rn <- MDR", asel=KRN1, bsrc=B_MDR, alu=PASSB, we=1)
    w("the register above", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=ADD, we=1, misc=M_KRN1,
      seq=JUMP, addr="PO_L0")
    label("PO_PSW")
    top("read a halfword", msz=S_H)
    drop()
    w("the high half stays", asel=CONST, ca=PSWI, bsel=CONST, cb=C_FFFF0000, alu=AND, we=1)
    w("PSW", asel=CONST, ca=PSWI, bsrc=B_MDR, alu=OR, we=1, xdst=X_PSW, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ decrement and branch, TB
    # The second byte has the condition and the register; the tables hold one word for each
    # of its eight conditions (TB is one of them).
    label("E_DB")
    w("take the byte; its condition", isf=I_B, misc=M_CCDB, seq=DISP, key=K_BASE, addr="TAB_DB")
    label("E_DB7")
    w("take the byte; its condition", isf=I_B, misc=M_CCDB, seq=DISP, key=K_BASE, addr="TAB_DB7")
    label("DB_1")
    w("the condition", seq=BR, cond=C_CC, inv=1, addr="DB_NO")
    w("the register has reached zero?", seq=BR, cond=C_UZ, addr="DB_NO")
    label("DB_GO")
    w("PC <- PC + disp16", isf=I_HS, asrc=A_PC, bsrc=B_ISD, alu=ADD, xdst=X_JUMP, seq=JUMP, addr="FETCH")
    label("TB_1")
    w("")
    w("the register is zero?", seq=BR, cond=C_UZ, addr="DB_GO")
    label("DB_NO")
    w("skip the displacement", isf=I_H, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ bit fields
    # EXTBFZ, EXTBFL: a field of a 32-bit word read at a bit address. BFREAD leaves the field
    # in V0, right-aligned, and its length in T5. The bit addresses in use: offset@[Rn] with
    # an 8-, 16- or 32-bit offset, @[Rn], @address.
    label("E_BF")
    w("take the sub-opcode", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_BF")
    label("BFREAD")
    w("the mode byte", isf=I_B, ild=L_MOD)
    w("")
    w("by mode", seq=DISP, key=K_MODE, addr="TAB_BAM")
    label("BAM_G6")
    w("")
    w("T4 <- the index register: the bit offset", asel=CONST, ca=T4, bsel=MOD2, alu=PASSB, we=1)
    label("BAM_OFF")                                       # T4 = the bit offset
    w("SH <- offset", bsel=CONST, cb=T4, alu=PASSB, xdst=X_SH)
    w("/ 8", smd=SM_SHR)
    w("", smd=SM_SHR)
    w("", smd=SM_SHR)
    w("read at Rn + offset / 8", asrc=A_SH, bsel=MODB, alu=ADD, mar=1, mem=M_RD, msz=S_W)
    w("the bit in the byte", asel=CONST, ca=T4, bsrc=B_SMALL, cb=7, alu=AND, we=1)
    w("SH <- MDR", bsrc=B_MDR, alu=PASSB, xdst=X_SH)
    w("CNT <- bit; none?", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT, seq=BR, cond=C_UZ, addr="BAM_FIELD")
    w("")
    w("down to bit 0", smd=SM_SHR, seq=LOOP)
    label("BAM_FIELD")
    w("the length", isf=I_B, ild=L_MOD, asel=CONST, ca=T5, bsrc=B_ISD, alu=PASSB, we=1)
    w("")
    w("in a register?", seq=BR, cond=C_MODB7, addr="BF_LENR")
    label("BF_MASK")
    w("1 << length", asel=CONST, ca=T6, bsel=CONST, cb=T5, alu=BITM, we=1)
    w("- 1: the mask", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=SUB, we=1)
    w("V0 <- the field", asel=CONST, ca=V0, asrc=A_SH, bsel=CONST, cb=T6, alu=AND, we=1, seq=RET)
    label("BF_LENR")
    w("length <- Rn", asel=CONST, ca=T5, bsel=MODB, alu=PASSB, we=1, seq=JUMP, addr="BF_MASK")
    label("BAM_0")                                         # the field starts at bit 0 of the word
    w("SH <- MDR", bsrc=B_MDR, alu=PASSB, xdst=X_SH, seq=JUMP, addr="BAM_FIELD")
    label("E_EXTBFZ")
    w("", seq=CALL, addr="BFREAD")
    mov(V1, V0, misc=M_OSEL1, seq=CALL, addr="AMW")
    w("", seq=JUMP, addr="STORE")
    label("E_EXTBFL")                                      # the field at the top of the word
    w("", seq=CALL, addr="BFREAD")
    w("32 - length", asel=CONST, ca=T5, bsrc=B_SMALL, cb=32, alu=RSUB, we=1, xdst=X_CNT)
    w("SH <- field", bsel=CONST, cb=V0, alu=PASSB, xdst=X_SH)
    w("none?", seq=BR, cond=C_UZ, addr="EXTBFL_S")
    w("to the top", smd=SM_SHL, seq=LOOP)
    label("EXTBFL_S")
    from_sh(V1, c="V1 <- SH", misc=M_OSEL1, seq=CALL, addr="AMW")
    w("", seq=JUMP, addr="STORE")

    # INSBFR: the low bits of operand 1 into a field of the 32-bit word at a bit address (as
    # MAME's opINSBFR; no flags). BFREAD gives the place (MAR, the word in MDR, the bit in T4,
    # the mask in T6). Virtua Racing's input test uses it. INSBFL is not built.
    label("E_INSBFR")
    w("", seq=CALL, addr="AMR")
    mov(TA, V0, c="TA <- operand 1; operand 2", misc=M_OSEL1)
    w("no bit offset so far", asel=CONST, ca=T4, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, seq=CALL, addr="BFREAD")
    w("TA <- operand 1 & mask", asel=CONST, ca=TA, bsel=CONST, cb=T6, alu=AND, we=1)
    test(T4)
    w("SH <- mask", bsel=CONST, cb=T6, alu=PASSB, xdst=X_SH)
    w("CNT <- bit; none?", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT, seq=BR, cond=C_UZ, addr="INSBF_1")
    w("")
    w("up to its bit", smd=SM_SHL, seq=LOOP)
    label("INSBF_1")
    from_sh(T7, c="T7 <- the mask in place")
    test(T4)
    w("SH <- the bits", bsel=CONST, cb=TA, alu=PASSB, xdst=X_SH)
    w("CNT <- bit; none?", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT, seq=BR, cond=C_UZ, addr="INSBF_2")
    w("")
    w("up to their bit", smd=SM_SHL, seq=LOOP)
    label("INSBF_2")
    from_sh(TB, c="TB <- the bits in place")
    w("T5 <- the word", asel=CONST, ca=T5, bsrc=B_MDR, alu=PASSB, we=1)
    w("without the field", asel=CONST, ca=T5, bsel=CONST, cb=T7, alu=ANDN, we=1)
    w("with the bits", asel=CONST, ca=T5, bsel=CONST, cb=TB, alu=OR, we=1, xdst=X_MDR)
    w("write it", mem=M_WR, msz=S_W, seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ XCH, MOVT
    label("XCH_OP1")                                       # the place of operand 1 (EA0 or register), V0 <- it
    w("", seq=CALL, addr="AMW")
    w("EA0 <- MAR", asel=CONST, ca=EA0, bsrc=B_MAR, alu=PASSB, we=1)
    w("a register?", seq=BR, cond=C_K0REG, addr="XCH_O1R")
    w("read it", mem=M_RD, msz=S_CUR)
    w("V0 <- MDR", asel=CONST, ca=V0, bsrc=B_MDR, alu=PASSB, we=1, seq=RET)
    label("XCH_O1R")
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=KRN0, alu=PASSB, we=1, seq=RET)
    label("E_XCH")
    w("take the flag byte; format II?", isf=I_B, seq=BR, cond=C_F2, addr="XCH_F2")
    w("is operand 1 the addressing mode?", seq=BR, cond=C_D, addr="XCH_AR")
    w("operand 1 is the register", misc=M_KFLG)
    w("V0 <- Rn", asel=CONST, ca=V0, bsel=FLGB, alu=PASSB, we=1, misc=M_OSEL1, seq=JUMP, addr="XCH_2")
    label("XCH_AR")
    w("", seq=CALL, addr="XCH_OP1")
    w("", misc=M_OSEL1)
    w("operand 2 is the register; V1 <- Rn", asel=CONST, ca=V1, bsel=FLGB, alu=PASSB, we=1, misc=M_KFLG)
    w("", seq=JUMP, addr="XCH_ST")
    label("XCH_F2")
    w("", seq=CALL, addr="XCH_OP1")
    w("", misc=M_OSEL1)
    label("XCH_2")
    w("", seq=CALL, addr="AMRW")
    label("XCH_ST")
    w("MDR <- V0; operand 2 a register?", bsel=CONST, cb=V0, alu=PASSB, xdst=X_MDR, seq=BR, cond=C_K1REG,
      addr="XCH_S1R")
    w("write", mem=M_WR, msz=S_CUR, seq=JUMP, addr="XCH_S2")
    label("XCH_S1R")
    w("Rn <- V0", asel=KRN1, bsel=CONST, cb=V0, alu=PASSB, sz=S_CUR, we=1, mrg=1)
    label("XCH_S2")
    w("MDR <- V1; operand 1 a register?", bsel=CONST, cb=V1, alu=PASSB, xdst=X_MDR, seq=BR, cond=C_K0REG,
      addr="XCH_S2R")
    w("write at EA0", bsel=CONST, cb=EA0, alu=PASSB, mar=1, mem=M_WR, msz=S_CUR, seq=JUMP, addr="FETCH")
    label("XCH_S2R")
    w("Rn <- V1", asel=KRN0, bsel=CONST, cb=V1, alu=PASSB, sz=S_CUR, we=1, mrg=1, seq=JUMP, addr="FETCH")

    label("E_MOVT")                                        # OV unless the lost bits are the sign's copies
    w("", seq=CALL, addr="DEC_W")
    w("the result, extended back", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=SEXT, sz=S_CUR, we=1)
    w("against the source", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=XOR, we=1, misc=M_OSEL0)
    w("at the source's size", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=ZEXT, sz=S_CUR, we=1, misc=M_OSEL1)
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("OV <- 0", asel=CONST, ca=TB, bsrc=B_SMALL, cb=4, alu=ANDN, we=1, flg=F_LOAD, seq=BR, cond=C_UZ,
      addr="MOVT_S")
    w("OV <- 1", asel=CONST, ca=TB, bsrc=B_SMALL, cb=4, alu=OR, flg=F_LOAD)
    label("MOVT_S")
    mov(V1, V0, seq=JUMP, addr="STORE")

    # ------------------------------------------------------------ more strings
    # SCHCU: the first element equal to operand 2; R28 its address, R27 its index, Z if none.
    label("E_SCHCU")
    w("the string", seq=CALL, addr="AMW")
    w("TA <- MAR", asel=CONST, ca=TA, bsrc=B_MAR, alu=PASSB, we=1)
    w("its length", isf=I_B, ild=L_MOD, asel=CONST, ca=T4, bsrc=B_ISD, alu=PASSB, we=1)
    w("", misc=M_OSEL1)
    w("in a register?", seq=BR, cond=C_MODB7, addr="SCH_LR")
    label("SCH_L")
    w("the element looked for", seq=CALL, addr="AMR")
    w("at its size", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=ZEXT, sz=S_CUR, we=1)
    w("index <- 0", asel=CONST, ca=T6, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    label("SCH_LOOP")
    w("at the end?", asel=CONST, ca=T4, bsel=CONST, cb=T6, alu=SUB)
    w("")
    w("", seq=BR, cond=C_UZ, addr="SCH_NONE")
    w("read", asel=CONST, ca=TA, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_CUR)
    w("equal?", asel=CONST, ca=V1, bsrc=B_MDR, alu=XOR)
    w("")
    w("", seq=BR, cond=C_UZ, addr="SCH_FOUND")
    w("address + size", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD, we=1)
    w("index + 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=ADD, we=1, seq=JUMP, addr="SCH_LOOP")
    label("SCH_LR")
    w("length <- Rn", asel=CONST, ca=T4, bsel=MODB, alu=PASSB, we=1, seq=JUMP, addr="SCH_L")
    label("SCH_NONE")
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("Z <- 1", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=OR, flg=F_LOAD, seq=JUMP, addr="SCH_OUT")
    label("SCH_FOUND")
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("Z <- 0", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=ANDN, flg=F_LOAD)
    label("SCH_OUT")
    mov(28, TA, c="R28 <- address")
    mov(27, T6, c="R27 <- index", seq=JUMP, addr="FETCH")

    # SCH1BSU (5B, sub-opcode 2): the first 1 bit of a bit string, upward, as MAME's opSCHBS: the
    # string is read byte by byte, R28 is the address of the byte looked at last, operand 2
    # gets the bit's index or the length, Z when there is none. Virtua Fighter uses it
    # ([Rn], a length of 30, into a register). SCH0BSU and the bit string moves are not built.
    label("E_BS")
    w("take the sub-opcode", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_BS")
    label("E_SCH1BSU")
    w("no bit offset so far", asel=CONST, ca=T4, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, seq=CALL, addr="BFREAD")
    w("TA <- the first byte's address", asel=CONST, ca=TA, bsrc=B_MAR, alu=PASSB, we=1)
    w("index <- 0", asel=CONST, ca=T6, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    w("read the byte", asel=CONST, ca=TA, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_B)
    w("the bit in it", asel=CONST, ca=T4, bsrc=B_SMALL, cb=7, alu=AND)
    w("SH <- MDR", bsrc=B_MDR, alu=PASSB, xdst=X_SH)
    w("CNT <- bit; none?", bsel=CONST, cb=T4, alu=PASSB, xdst=X_CNT, seq=BR, cond=C_UZ, addr="BS_LOOP")
    w("")
    w("down to bit 0", smd=SM_SHR, seq=LOOP)
    label("BS_LOOP")
    w("at the end?", asel=CONST, ca=T5, bsel=CONST, cb=T6, alu=SUB)
    w("the bit, out of the shifter", smd=SM_SHR)
    w("", seq=BR, cond=C_UZ, addr="BS_NONE")
    w("R28 <- the byte's address; a one?", asel=CONST, ca=28, bsel=CONST, cb=TA, alu=PASSB, we=1,
      seq=BR, cond=C_SC, addr="BS_FOUND")
    w("index + 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    w("bit + 1", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    w("in the byte", asel=CONST, ca=T4, bsrc=B_SMALL, cb=7, alu=AND, we=1)
    w("")
    w("the same byte?", seq=BR, cond=C_UZ, inv=1, addr="BS_LOOP")
    w("the next byte", asel=CONST, ca=TA, bsrc=B_SMALL, cb=1, alu=ADD, we=1, mar=1, mem=M_RD, msz=S_B)
    w("SH <- MDR", bsrc=B_MDR, alu=PASSB, xdst=X_SH, seq=JUMP, addr="BS_LOOP")
    label("BS_NONE")
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("Z <- 1", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=OR, flg=F_LOAD, seq=JUMP, addr="BS_OUT")
    label("BS_FOUND")
    w("the flags", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("Z <- 0", asel=CONST, ca=TB, bsrc=B_SMALL, cb=1, alu=ANDN, flg=F_LOAD)
    label("BS_OUT")
    mov(V1, T6, c="V1 <- index; operand 2", misc=M_OSEL1, seq=CALL, addr="AMW")
    w("", seq=JUMP, addr="STORE")

    # MOVCD: copy min(length 1, length 2) elements from the last down; R28, R27 as MAME
    # leaves them: the address of element (length - copied - 1) of each string
    label("E_MOVCD")
    w("", seq=CALL, addr="MOVC_DEC")
    mov(T7, T6, c="the number copied")
    w("behind the last source element", asel=CONST, ca=TA, bsel=CONST, cb=T6, bsrc=B_RFSH, sz=S_CUR,
      alu=ADD, we=1)
    w("behind the last destination element", asel=CONST, ca=TB, bsel=CONST, cb=T6, bsrc=B_RFSH, sz=S_CUR,
      alu=ADD, we=1)
    test(T6, c="none?")
    w("")
    w("", seq=BR, cond=C_UZ, addr="MOVCD_END")
    label("MOVCD_LOOP")
    w("source - size, read", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=SUB, we=1,
      mar=1, mem=M_RD, msz=S_CUR)
    w("count - 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=SUB, we=1)
    w("destination - size, write", asel=CONST, ca=TB, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=SUB, we=1,
      mar=1, mem=M_WR, msz=S_CUR)
    w("", seq=BR, cond=C_UZ, inv=1, addr="MOVCD_LOOP")
    label("MOVCD_END")
    for length, adr, reg in ((T4, TA, 28), (T5, TB, 27)):
        w("length - copied", asel=CONST, ca=length, bsel=CONST, cb=T7, alu=SUB, we=1)
        w("- 1", asel=CONST, ca=length, bsrc=B_SMALL, cb=1, alu=SUB, we=1)
        w("that element", asel=CONST, ca=adr, bsel=CONST, cb=length, bsrc=B_RFSH, sz=S_CUR, alu=ADD, we=1)
        mov(reg, adr)
    w("", seq=JUMP, addr="FETCH")

    # ------------------------------------------------------------ floating point
    # IEEE single precision with the integer data path, round to nearest even. Not handled:
    # denormals (taken as zero), infinities, NaN, results beyond the exponent's range.
    # In the routines: T4 the exponent, T5 the sign as bit 8, SH (and SL below it) the
    # mantissa with its leading one at bit 31.
    label("E_FP")                                          # 5C
    w("take the flag byte", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_FP")
    label("E_FP5F")                                        # 5F: the conversions
    w("take the flag byte", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_FP5F")
    label("FP_FLAGS")                                      # Z S of the bits in V1, CY = OV = 0; store
    w("", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, flg=F_ALL, seq=JUMP, addr="STORE")
    label("CLR_OV")                                        # then V1 to operand 2
    w("OV <- 0", asel=CONST, ca=C_NOV, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=AND, flg=F_LOAD,
      seq=JUMP, addr="STORE")

    label("FP_UNPACK")                                     # SL = a float: SH <- sign and exponent, T5 <- mantissa
    w("SH <- 0", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SH)
    w("8 bits", bsrc=B_SMALL, cb=8, alu=PASSB, xdst=X_CNT)
    w("")
    w("the sign and seven bits of the exponent", smd=SM_SHL64, seq=LOOP)
    w("T5 <- 1.m at the top", asel=CONST, ca=C_SIGN, bsel=CONST, cb=T5, bsrc=B_SL, alu=OR, we=1, xdst=X_WB)
    w("the exponent's last bit", smd=SM_SHL64, seq=RET)

    label("FP_NORM_A")                                     # SH up until its top bit is set
    w("one bit, one off the exponent", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=SUB, we=1, smd=SM_SHL)
    label("FP_NORM")                                       # enter here, SH loaded and not zero
    w("")
    w("there?", seq=BR, cond=C_SH31, inv=1, addr="FP_NORM_A")
    w("", seq=RET)
    label("FP_NORM64_A")                                   # the same with SL below SH
    w("one bit, one off the exponent", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=SUB, we=1, smd=SM_SHL64)
    label("FP_NORM64")
    w("")
    w("there?", seq=BR, cond=C_SH31, inv=1, addr="FP_NORM64_A")
    w("", seq=RET)

    label("FP_PACK")                                       # round SH's low eight bits away, V1 <- the float
    w("half an LSB", asel=CONST, ca=T7, bsrc=B_SMALL, cb=7, alu=BITM, we=1)
    w("round", asel=CONST, ca=T6, asrc=A_SH, bsel=CONST, cb=T7, alu=ADD, we=1)
    w("a tie?", asel=CONST, ca=T7, bsel=CONST, cb=T6, alu=ZEXT, sz=S_B, we=1)
    w("the mantissa ran over?", seq=BR, cond=C_UC, addr="FP_PACK_C")
    w("", seq=BR, cond=C_UZ, inv=1, addr="FP_PACK_P")
    w("a tie goes to even", asel=CONST, ca=T7, bsrc=B_SMALL, cb=8, alu=BITM, we=1)
    w("", asel=CONST, ca=T6, bsel=CONST, cb=T7, alu=ANDN, we=1)
    label("FP_PACK_P")
    w("SL <- mantissa without its leading one", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, xdst=X_SL)
    w("SH <- sign, exponent", asel=CONST, ca=T4, bsel=CONST, cb=T5, alu=OR, xdst=X_SH)
    w("9 bits", bsrc=B_SMALL, cb=9, alu=PASSB, xdst=X_CNT)
    w("")
    w("into place", smd=SM_SHR64, seq=LOOP)
    w("V1 <- the float", asel=CONST, ca=V1, bsrc=B_SL, alu=PASSB, we=1, seq=RET)
    label("FP_PACK_C")
    w("it is 1.0, one binade up", asel=CONST, ca=T4, bsrc=B_SMALL, cb=1, alu=ADD, we=1, seq=JUMP,
      addr="FP_PACK_P")

    label("E_MOVF")
    w("", seq=CALL, addr="DEC_W_F2")
    mov(V1, V0, seq=JUMP, addr="STORE")

    # CMPF: Z if equal, S if operand 2 is the smaller, CY = OV = 0. The floats are compared as
    # integers, sign and magnitude turned into two's complement.
    label("E_CMPF")
    w("", seq=CALL, addr="DEC_RV_F2")
    for k, v in enumerate((V0, V1)):
        test(v, c="negative?")
        w("its magnitude", asel=CONST, ca=v, bsel=CONST, cb=C_SIGN, alu=ANDN, we=1)
        w("less than: S xor OV", bsrc=B_SMALL, cb=12, alu=PASSB, misc=M_CCR, seq=BR, cond=C_US, inv=1,
          addr=f"CMPF_{k}")
        neg(v)
        label(f"CMPF_{k}")
    w("operand 2 - operand 1", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=SUB, flg=F_ALL)
    w("")
    w("less?", seq=BR, cond=C_CC, addr="CMPF_LT")
    w("equal?", seq=BR, cond=C_FZ, addr="CMPF_EQ")
    w("greater: no flag", bsrc=B_SMALL, cb=0, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="FETCH")
    label("CMPF_LT")
    w("S", bsrc=B_SMALL, cb=2, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="FETCH")
    label("CMPF_EQ")
    w("Z", bsrc=B_SMALL, cb=1, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="FETCH")

    # SCLF: times 2^n, n a signed halfword: n goes onto the exponent
    label("E_SCLF")
    w("operand 1 is a halfword", bsrc=B_SMALL, cb=S_H | S_W << 2, misc=M_SIZES)
    w("", seq=CALL, addr="DEC_RW_F2")
    w("n", asel=CONST, ca=T4, bsel=CONST, cb=V0, alu=SEXT, sz=S_H, we=1)
    w("2^23", asel=CONST, ca=T5, bsrc=B_SMALL, cb=23, alu=BITM, we=1)
    w("n * 2^23", asel=CONST, ca=T4, bsel=CONST, cb=T5, smd=SM_MULS)
    w("zero stays zero", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=ADD)
    w("", smd=SM_PROD)
    w("", seq=BR, cond=C_UZ, addr="FP_FLAGS")
    w("onto the exponent", asel=CONST, ca=V1, bsrc=B_SL, alu=ADD, we=1, seq=JUMP, addr="FP_FLAGS")

    # CVTWS: integer to float. CY and S if negative, Z if zero, OV = 0.
    label("E_CVTWS")
    w("", seq=CALL, addr="DEC_W_F2")
    w("SH <- the integer", bsel=CONST, cb=V0, alu=PASSB, xdst=X_SH)
    w("the exponent of bit 31: 158", asel=CONST, ca=T4, bsrc=B_SMALL, cb=7, alu=BITM, we=1)
    w("zero?", asel=CONST, ca=T4, bsrc=B_SMALL, cb=30, alu=ADD, we=1, seq=BR, cond=C_UZ, addr="CVTWS_Z")
    w("positive?", asel=CONST, ca=T5, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, seq=BR, cond=C_SH31, inv=1,
      addr="CVTWS_P")
    w("SH <- its magnitude", asrc=A_ZERO, bsel=CONST, cb=V0, alu=SUB, xdst=X_SH)
    w("negative", asel=CONST, ca=T5, bsrc=B_SMALL, cb=8, alu=BITM, we=1)
    label("CVTWS_P")
    w("", seq=CALL, addr="FP_NORM")
    w("", seq=CALL, addr="FP_PACK")
    test(T5, c="negative?")
    w("")
    w("", seq=BR, cond=C_UZ, addr="CVTWS_F0")
    w("CY, S", bsrc=B_SMALL, cb=10, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("CVTWS_F0")
    w("no flag", bsrc=B_SMALL, cb=0, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("CVTWS_Z")
    w("V1 <- 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    w("Z", bsrc=B_SMALL, cb=1, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")

    # CVTSW: float to integer, rounded as TKCW's mode says (0, the one after
    # reset: to the nearest, halves away from zero). Z S of the integer, OV if its sign is not the
    # float's; CY stays. The mantissa goes down by 158 - exponent, the last bit out rounds.
    label("E_CVTSW")
    w("which: TKCW", bsrc=B_SMALL, cb=8, alu=PASSB, misc=M_KRN1)       # (before the operands take KRN1)
    w("")
    w("TB <- TKCW", asel=CONST, ca=TB, bsel=PRIV, alu=PASSB, we=1)
    w("", seq=CALL, addr="DEC_W_F2")
    w("SL <- the float", bsel=CONST, cb=V0, alu=PASSB, xdst=X_SL, seq=CALL, addr="FP_UNPACK")
    from_sh(T4, c="T4 <- sign, exponent")
    w("158", asel=CONST, ca=T7, bsrc=B_SMALL, cb=7, alu=BITM, we=1)
    w("", asel=CONST, ca=T7, bsrc=B_SMALL, cb=30, alu=ADD, we=1)
    w("the exponent", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=ZEXT, sz=S_B, we=1)
    w("k = 158 - exponent", asel=CONST, ca=T6, bsel=CONST, cb=T7, alu=RSUB, we=1, xdst=X_CNT)
    w("k < 33?", asel=CONST, ca=T6, bsrc=B_SMALL, cb=33, alu=SUB)
    w("SH <- mantissa; k = 0?", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SH, seq=BR, cond=C_UZ, addr="CVTSW_M")
    w("", seq=BR, cond=C_UC, inv=1, addr="CVTSW_BIG")
    w("SL <- 0: it takes what goes out below", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SL)
    w("down", smd=SM_SHR64, seq=LOOP)
    from_sh(T5, c="T5 <- the integer part")
    # the rounding, by TKCW's low three bits as MAME's opCVTSW: 0 to the nearest, halves away from zero;
    # 1 down (towards minus infinity); 2 up; else towards zero. T6 = what is below the integer.
    w("T6 <- the part below", asel=CONST, ca=T6, bsrc=B_SL, alu=PASSB, we=1)
    label("CVTSW_MODE")
    mov(T7, TB)
    w("the mode; nothing below?", asel=CONST, ca=T7, bsrc=B_SMALL, cb=7, alu=AND, we=1, seq=BR, cond=C_UZ,
      addr="CVTSW_M")
    w("mode 1?", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=SUB)
    w("mode 0?", seq=BR, cond=C_UZ, addr="CVTSW_R0")
    w("mode 2?", asel=CONST, ca=T7, bsrc=B_SMALL, cb=2, alu=SUB, seq=BR, cond=C_UZ, addr="CVTSW_DN")
    w("")
    w("", seq=BR, cond=C_UZ, addr="CVTSW_UPW")
    w("towards zero", seq=JUMP, addr="CVTSW_M")
    label("CVTSW_R0")
    test(T6, c="the half?")
    w("")
    w("", seq=BR, cond=C_US, inv=1, addr="CVTSW_M")
    label("CVTSW_INC")
    w("away from zero", asel=CONST, ca=T5, bsrc=B_SMALL, cb=1, alu=ADD, we=1, seq=JUMP, addr="CVTSW_M")
    label("CVTSW_DN")                                      # down: a negative number's magnitude grows
    w("bit 8", asel=CONST, ca=T7, bsrc=B_SMALL, cb=8, alu=BITM, we=1)
    w("the sign", asel=CONST, ca=T7, bsel=CONST, cb=T4, alu=AND)
    w("")
    w("positive?", seq=BR, cond=C_UZ, addr="CVTSW_M")
    w("", seq=JUMP, addr="CVTSW_INC")
    label("CVTSW_UPW")                                     # up: a positive number's magnitude grows
    w("bit 8", asel=CONST, ca=T7, bsrc=B_SMALL, cb=8, alu=BITM, we=1)
    w("the sign", asel=CONST, ca=T7, bsel=CONST, cb=T4, alu=AND)
    w("")
    w("negative?", seq=BR, cond=C_UZ, inv=1, addr="CVTSW_M")
    w("", seq=JUMP, addr="CVTSW_INC")
    label("CVTSW_M")                                       # T5 = the magnitude
    w("the exponent", asel=CONST, ca=T7, bsel=CONST, cb=T4, alu=ZEXT, sz=S_B, we=1)
    w("the sign", asel=CONST, ca=T7, bsel=CONST, cb=T4, alu=XOR)
    w("V1 <- magnitude, Z S", asel=CONST, ca=V1, bsel=CONST, cb=T5, alu=PASSB, flg=F_ZS, we=1)
    w("negative?", seq=BR, cond=C_UZ, inv=1, addr="CVTSW_N")
    w("bit 31 set: too large", seq=BR, cond=C_US, addr="SET_OV")
    w("", seq=JUMP, addr="CLR_OV")
    label("CVTSW_N")
    w("V1 <- -magnitude, Z S", asel=CONST, ca=V1, asrc=A_ZERO, bsel=CONST, cb=T5, alu=SUB, flg=F_ZS, we=1)
    w("")
    w("negative as it should be?", seq=BR, cond=C_FS, addr="CLR_OV")
    w("or zero?", seq=BR, cond=C_FZ, addr="CLR_OV")
    w("", seq=JUMP, addr="SET_OV")
    label("CVTSW_BIG")                                     # k beyond 32: nothing left, or k negative: up
    test(T6, c="negative?")
    w("CNT <- -k", asrc=A_ZERO, bsel=CONST, cb=T6, alu=SUB, xdst=X_CNT)
    w("zero", asel=CONST, ca=T5, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, seq=BR, cond=C_US, addr="CVTSW_UP")
    w("below a half; nothing at all if the float is zero", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=ZEXT, sz=S_B,
      we=1, seq=JUMP, addr="CVTSW_MODE")
    label("CVTSW_UP")
    w("up", smd=SM_SHL, seq=LOOP)
    from_sh(T5, seq=JUMP, addr="CVTSW_M")

    # ADDF, SUBF. "a" is operand 2, "b" operand 1 (its sign turned for SUBF). Both mantissas
    # go to bit 29; the one with the smaller exponent moves down over SH and SL, both become
    # two's complement by their signs, the sum's magnitude is normalised and rounded.
    label("E_SUBF")
    w("", seq=CALL, addr="DEC_RW_F2")
    w("-b", asel=CONST, ca=V0, bsel=CONST, cb=C_SIGN, alu=XOR, we=1, seq=JUMP, addr="FP_ADD")
    label("E_ADDF")
    w("", seq=CALL, addr="DEC_RW_F2")
    label("FP_ADD")
    for v, se, m in ((V1, TA, EA0), (V0, TB, EA1)):
        w("unpack", bsel=CONST, cb=v, alu=PASSB, xdst=X_SL, seq=CALL, addr="FP_UNPACK")
        from_sh(se, c="its sign and exponent")
        w("SH <- its mantissa", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SH)
        w("to bit 29: room for the sign and a carry", smd=SM_SHR)
        w("", smd=SM_SHR)
        from_sh(m)
    w("a's exponent", asel=CONST, ca=T6, bsel=CONST, cb=TA, alu=ZEXT, sz=S_B, we=1)
    w("b's exponent", asel=CONST, ca=T7, bsel=CONST, cb=TB, alu=ZEXT, sz=S_B, we=1)
    mov(T4, T6, c="the result's exponent; a zero: b", seq=BR, cond=C_UZ, addr="FA_B")
    w("d = a's - b's; b zero: a", asel=CONST, ca=T6, bsel=CONST, cb=T7, alu=SUB, we=1, xdst=X_CNT,
      seq=BR, cond=C_UZ, addr="FP_FLAGS")
    w("")
    w("b has the larger exponent?", seq=BR, cond=C_UC, addr="FA_SWAP")
    label("FA_ALIGN")                                      # a the larger, d >= 0 in T6 and CNT
    w("d < 27?", asel=CONST, ca=T6, bsrc=B_SMALL, cb=27, alu=SUB)
    w("SH <- b's mantissa", bsel=CONST, cb=EA1, alu=PASSB, xdst=X_SH)
    w("SL <- 0; b too small to count: a", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SL,
      seq=BR, cond=C_UC, inv=1, addr="FP_FLAGS")
    w("d = 0?", seq=BR, cond=C_CNT0, addr="FA_AL")
    w("b down by d", smd=SM_SHR64, seq=LOOP)
    label("FA_AL")
    from_sh(T7, c="b: T7 high, T6 low")
    w("", asel=CONST, ca=T6, bsrc=B_SL, alu=PASSB, we=1)
    w("b's exponent", asel=CONST, ca=T5, bsel=CONST, cb=TB, alu=ZEXT, sz=S_B, we=1)
    w("b's sign", asel=CONST, ca=T5, bsel=CONST, cb=TB, alu=XOR)
    w("")
    w("", seq=BR, cond=C_UZ, addr="FA_S2")
    neg(T6, c="-b: low")
    w("high", asel=CONST, ca=T7, bsel=CONST, cb=T7, alu=NOTB, we=1)
    w("", seq=BR, cond=C_UZ, inv=1, addr="FA_S2")
    w("a carry", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    label("FA_S2")
    w("a's exponent", asel=CONST, ca=T5, bsel=CONST, cb=TA, alu=ZEXT, sz=S_B, we=1)
    w("a's sign", asel=CONST, ca=T5, bsel=CONST, cb=TA, alu=XOR)
    w("")
    w("", seq=BR, cond=C_UZ, addr="FA_S3")
    neg(EA0, c="-a")
    label("FA_S3")
    w("the sum, high word", asel=CONST, ca=T7, bsel=CONST, cb=EA0, alu=ADD, we=1)
    w("positive", asel=CONST, ca=T5, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    w("", seq=BR, cond=C_US, inv=1, addr="FA_S4")
    neg(T6, c="its magnitude: low")
    w("high", asel=CONST, ca=T7, bsel=CONST, cb=T7, alu=NOTB, we=1)
    w("negative", asel=CONST, ca=T5, bsrc=B_SMALL, cb=8, alu=BITM, we=1, seq=BR, cond=C_UZ, inv=1,
      addr="FA_S4")
    w("a carry", asel=CONST, ca=T7, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    label("FA_S4")
    w("SH <- high", bsel=CONST, cb=T7, alu=PASSB, xdst=X_SH)
    w("SL <- low", bsel=CONST, cb=T6, alu=PASSB, xdst=X_SL)
    w("bit 31 is two exponents up; nothing left?", asel=CONST, ca=T4, bsrc=B_SMALL, cb=2, alu=ADD, we=1,
      seq=BR, cond=C_UZ, addr="FA_ZERO")
    label("FA_RND")                                        # {SH,SL} a magnitude, T4 bit 31's exponent, T5 the sign
    w("", seq=CALL, addr="FP_NORM64")
    w("anything below SH?", asel=CONST, ca=T6, bsrc=B_SL, alu=PASSB, we=1)
    w("")
    w("", seq=BR, cond=C_UZ, addr="FA_PK")
    w("it counts in the rounding", asrc=A_SH, bsrc=B_SMALL, cb=1, alu=OR, xdst=X_SH)
    label("FA_PK")
    w("", seq=CALL, addr="FP_PACK")
    w("", seq=JUMP, addr="FP_FLAGS")
    label("FA_ZERO")
    w("V1 <- +0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=PASSB, we=1, seq=JUMP, addr="FP_FLAGS")
    label("FA_B")                                          # a's exponent is zero: the sum is b - unless b is a zero too
    w("b a zero?", asel=CONST, ca=V0, bsel=CONST, cb=C_SIGN, alu=ANDN)
    w("a a zero (not a denormal)?", asel=CONST, ca=V1, bsel=CONST, cb=C_SIGN, alu=ANDN)
    w("", seq=BR, cond=C_UZ, addr="FA_BZ")
    mov(V1, V0, seq=JUMP, addr="FP_FLAGS")
    label("FA_BZ")                                         # b is a zero: the sum is a; of two zeros -0 only if both are
    w("", seq=BR, cond=C_UZ, addr="FA_ZZ")                 # (IEEE, as MAME's host arithmetic: (+0) - (+0) = +0)
    w("", seq=JUMP, addr="FP_FLAGS")
    label("FA_ZZ")
    w("the signs' AND", asel=CONST, ca=V1, bsel=CONST, cb=V0, alu=AND, we=1, seq=JUMP, addr="FP_FLAGS")
    label("FA_SWAP")                                       # b becomes a
    for x, y in ((EA0, EA1), (TA, TB)):
        mov(T5, x)
        mov(x, y)
        mov(y, T5)
    mov(V1, V0)
    mov(T4, T7)
    neg(T6, c="d", xdst=X_CNT, seq=JUMP, addr="FA_ALIGN")

    assert a.loc <= 0x400, hex(a.loc)

    # MULF, DIVF, NEGF, ABSF (2026-11-28, Wing War), behind the tables. As MAME's opMULFS/opDIVFS/opNEGFS/opABSFS:
    # Z and S of the result's bits, CY = OV = 0 (NEGF: CY if the result is below zero, Z for either zero).
    # Not handled, as in the rest: denormals, infinities (a division by zero gives zero), exponents out of range.
    a.org(0x680)
    label("FP_2")                                          # unpack V1 (a: TA, EA0) and V0 (b: TB, EA1);
    for v, se, m in ((V1, TA, EA0), (V0, TB, EA1)):        # T5 <- the result's sign (bit 8), T6, T7 <- the exponents
        w("unpack", bsel=CONST, cb=v, alu=PASSB, xdst=X_SL, seq=CALL, addr="FP_UNPACK")
        from_sh(se, c="its sign and exponent")
        mov(m, T5, c="its mantissa, the leading one at bit 31")
    mov(T5, TA)
    w("the signs differ?", asel=CONST, ca=T5, bsel=CONST, cb=TB, alu=XOR, we=1)
    w("bit 8", asel=CONST, ca=T6, bsrc=B_SMALL, cb=8, alu=BITM, we=1)
    w("T5 <- the sign", asel=CONST, ca=T5, bsel=CONST, cb=T6, alu=AND, we=1)
    w("a's exponent", asel=CONST, ca=T6, bsel=CONST, cb=TA, alu=ZEXT, sz=S_B, we=1)
    w("b's exponent", asel=CONST, ca=T7, bsel=CONST, cb=TB, alu=ZEXT, sz=S_B, we=1, seq=RET)
    label("FP_SZERO")                                      # V1 <- a zero with the sign of T5
    w("SH <- the sign", bsel=CONST, cb=T5, alu=PASSB, xdst=X_SH)
    w("23 bits", bsrc=B_SMALL, cb=23, alu=PASSB, xdst=X_CNT)
    w("")
    w("to bit 31", smd=SM_SHL, seq=LOOP)
    from_sh(V1, seq=JUMP, addr="FP_FLAGS")

    # MULF: the mantissas' 64-bit product has its leading one at bit 63 or 62; bit 63 is exponent a + b - 126
    label("E_MULF")
    w("", seq=CALL, addr="DEC_RW_F2")
    w("", seq=CALL, addr="FP_2")
    mov(T4, T6, c="a's exponent; a zero?", seq=BR, cond=C_UZ, addr="FP_SZERO")
    w("+ b's; b zero?", asel=CONST, ca=T4, bsel=CONST, cb=T7, alu=ADD, we=1, seq=BR, cond=C_UZ, addr="FP_SZERO")
    w("- 126", asel=CONST, ca=T4, bsrc=B_SMALL, cb=63, alu=SUB, we=1)
    w("", asel=CONST, ca=T4, bsrc=B_SMALL, cb=63, alu=SUB, we=1)
    w("multiply", asel=CONST, ca=EA0, bsel=CONST, cb=EA1, smd=SM_MULU)
    w("")
    w("{SH,SL} <- product", smd=SM_PROD, seq=JUMP, addr="FA_RND")

    # DIVF: operand 2 / operand 1. The mantissas as 24-bit numbers: (a * 2^27) / b has its leading one at bit
    # 27 (exponent a - b + 127) or 26, four bits below the 24 that count; the remainder goes below it in SL.
    label("E_DIVF")
    w("", seq=CALL, addr="DEC_RW_F2")
    w("", seq=CALL, addr="FP_2")
    mov(T4, T6, c="a's exponent; a zero?", seq=BR, cond=C_UZ, addr="FP_SZERO")
    w("- b's; b zero?", asel=CONST, ca=T4, bsel=CONST, cb=T7, alu=SUB, we=1, seq=BR, cond=C_UZ, addr="FP_SZERO")
    w("+ 131: bit 31's exponent", asel=CONST, ca=T4, bsrc=B_SMALL, cb=63, alu=ADD, we=1)
    w("", asel=CONST, ca=T4, bsrc=B_SMALL, cb=63, alu=ADD, we=1)
    w("", asel=CONST, ca=T4, bsrc=B_SMALL, cb=5, alu=ADD, we=1)
    w("SH <- b's mantissa", bsel=CONST, cb=EA1, alu=PASSB, xdst=X_SH)
    w("8 bits", bsrc=B_SMALL, cb=8, alu=PASSB, xdst=X_CNT)
    mov(TA, T5, c="the sign (T5 is the dividend's low word)")
    w("down to 24 bits", smd=SM_SHR, seq=LOOP)
    from_sh(V0, c="the divisor")
    w("SL <- a's mantissa", bsel=CONST, cb=EA0, alu=PASSB, xdst=X_SL)
    w("SH <- 0", asrc=A_ZERO, bsrc=B_SMALL, cb=0, alu=ADD, xdst=X_SH)
    w("19 bits", bsrc=B_SMALL, cb=19, alu=PASSB, xdst=X_CNT)
    w("")
    w("a * 2^27 as 64 bits", smd=SM_SHL64, seq=LOOP)
    from_sh(T7, c="high")
    w("low", asel=CONST, ca=T5, bsrc=B_SL, alu=PASSB, we=1)
    w("32 bits", bsrc=B_SMALL, cb=32, alu=PASSB, xdst=X_CNT)
    w("", seq=CALL, addr="UDIV64")
    w("the quotient", asel=CONST, ca=T6, bsrc=B_SL, alu=PASSB, we=1)
    from_sh(T7, c="the remainder")
    w("SH <- the quotient", bsel=CONST, cb=T6, alu=PASSB, xdst=X_SH)
    w("SL <- the remainder (below 2^24: the shifts up bring zeros)", bsel=CONST, cb=T7, alu=PASSB, xdst=X_SL)
    mov(T5, TA, c="the sign", seq=JUMP, addr="FA_RND")

    label("E_NEGF")
    w("", seq=CALL, addr="DEC_W_F2")
    mov(V1, V0)
    w("V1 <- the float, its sign turned", asel=CONST, ca=V1, bsel=CONST, cb=C_SIGN, alu=XOR, we=1)
    mov(T4, V1)
    w("its magnitude: zero?", asel=CONST, ca=T4, bsel=CONST, cb=C_SIGN, alu=ANDN, we=1)
    test(V1, c="negative?")
    w("", seq=BR, cond=C_UZ, addr="NEGF_Z")
    w("", seq=BR, cond=C_US, addr="NEGF_N")
    w("no flag", bsrc=B_SMALL, cb=0, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("NEGF_N")
    w("S CY", bsrc=B_SMALL, cb=10, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("NEGF_Z")
    w("", seq=BR, cond=C_US, addr="NEGF_ZN")
    w("Z", bsrc=B_SMALL, cb=1, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("NEGF_ZN")
    w("Z S", bsrc=B_SMALL, cb=3, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")

    label("E_ABSF")
    w("", seq=CALL, addr="DEC_W_F2")
    mov(V1, V0)
    w("V1 <- its magnitude: zero?", asel=CONST, ca=V1, bsel=CONST, cb=C_SIGN, alu=ANDN, we=1)
    w("")
    w("", seq=BR, cond=C_UZ, addr="ABSF_Z")
    w("no flag", bsrc=B_SMALL, cb=0, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")
    label("ABSF_Z")
    w("Z", bsrc=B_SMALL, cb=1, alu=PASSB, flg=F_LOAD, seq=JUMP, addr="STORE")

    # ROTC TO THE RIGHT (2026-12-04, behind the rest so that no other word moves). Wing War's memory test sums a
    # ROM with `rotc.h #FF, R5`; until now a count below zero went to the trap, and the test stood still on the
    # Pocket. The carry and the operand are one ring of bits + 1 places: c places to the right are bits + 1 - c
    # to the left, with E_ROTC's own word - the ring ends as MAME's loop leaves it (S Z of the result, OV = 0,
    # CY the last bit out). Built for 1 .. bits places; a whole turn or more (c > bits) still traps - no program
    # is known to ask for it. (T4 is the count, below zero; T6 is free in this instruction.)
    label("E_ROTC_R")
    w("T6 <- the operand's bytes", asel=CONST, ca=T6, asrc=A_ZERO, bsrc=B_SMALL, ksel=KS_SIZE, sz=S_CUR, alu=ADD,
      we=1)
    w("x 2", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, we=1)
    w("x 4", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, we=1)
    w("x 8: its bits", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, we=1)
    w("+ 1: the ring", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=ADD, we=1)
    w("T6 <- ring - c", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=ADD, we=1)
    w("CNT <- it", bsel=CONST, cb=T6, alu=PASSB, xdst=X_CNT)
    w("a whole turn? not built", seq=BR, cond=C_UZ, addr="E_TRAP")
    w("more than one? not built", seq=BR, cond=C_US, addr="E_TRAP")
    w("one bit left through the carry", asel=CONST, ca=V1, bsel=CONST, cb=V1, alu=ADC, sz=S_CUR, flg=F_ALL,
      we=1, smd=SM_SHL, seq=LOOP)
    w("Z S, OV = 0", asel=CONST, ca=V1, bsrc=B_SMALL, cb=0, alu=ADD, sz=S_CUR, flg=F_LOGIC, seq=JUMP,
      addr="STORE")
    assert a.loc <= 0x800, hex(a.loc)

    a.org(0x5a0)
    label("TAB_FP")                                        # sub-opcode [4:0] of 5C
    for k in range(32):
        a.org(0x5a0 + k)
        w("", seq=JUMP, addr={0: "E_CMPF", 8: "E_MOVF", 9: "E_NEGF", 10: "E_ABSF", 16: "E_SCLF", 24: "E_ADDF", 25: "E_SUBF",
                                   26: "E_MULF", 27: "E_DIVF"}.get(k, "E_TRAP"))
    label("TAB_FP5F")                                      # of 5F
    for k in range(32):
        a.org(0x5c0 + k)
        w("", seq=JUMP, addr={0: "E_CVTWS", 1: "E_CVTSW"}.get(k, "E_TRAP"))
    a.org(0x530)
    label("TAB_D")                                         # {m, mode byte [7:5]}, for AMD
    for k in range(16):
        a.org(0x530 + k)
        if k == 12:
            w("[Rn+]", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, misc=M_KMEM, seq=JUMP, addr="D_INC")
        elif k == 13:
            w("[-Rn]", asel=MODB, bsrc=B_SMALL, cb=8, alu=SUB, we=1, mar=1, misc=M_KMEM, seq=RET)
        else:
            w("as AMW", seq=DISP, key=K_MODE, addr="TAB_W")
    a.org(0x520)
    label("TAB_DB")                                        # C6: byte [7:5]
    for k in range(8):
        a.org(0x520 + k)
        w("Rn <- Rn - 1", asel=MODB, bsrc=B_SMALL, cb=1, alu=SUB, we=1, seq=JUMP, addr="DB_1")
    label("TAB_DB7")                                       # C7
    for k in range(8):
        a.org(0x528 + k)
        if k == 5:
            w("TB: Rn", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, seq=JUMP, addr="TB_1")
        else:
            w("Rn <- Rn - 1", asel=MODB, bsrc=B_SMALL, cb=1, alu=SUB, we=1, seq=JUMP, addr="DB_1")
    a.org(0x540)
    label("TAB_BF")                                        # sub-opcode [4:0] of 5D
    for k in range(32):
        a.org(0x540 + k)
        w("", seq=JUMP, addr={9: "E_EXTBFZ", 10: "E_EXTBFL", 24: "E_INSBFR"}.get(k, "E_TRAP"))
    a.org(0x560)
    label("TAB_BAM")                                       # {m, mode byte [7:5]} of a bit address
    for k, isf in enumerate((I_B, I_H, I_W)):
        a.org(0x560 + k)
        w("offset@[Rn]", isf=isf, asel=CONST, ca=T4, bsrc=B_ISD, alu=PASSB, we=1, seq=JUMP, addr="BAM_OFF")
    a.org(0x563)
    w("@[Rn]", asel=MODB, bsrc=B_SMALL, cb=0, alu=ADD, mar=1, mem=M_RD, msz=S_W, seq=JUMP, addr="BAM_0")
    a.org(0x567)
    w("group 7", seq=DISP, key=K_G7, addr="TAB_BAM7")
    # Rx@[Rn] (m = 1, group 6, then the base's mode byte with [7:5] = 3): the bit offset is a
    # register. Star Wars' EXTBFZ. The other group 6 forms are not built and not told apart.
    a.org(0x56e)
    w("group 6: the base's mode byte", isf=I_B, ild=L_MOD, seq=JUMP, addr="BAM_G6")
    a.org(0x580)
    label("TAB_BAM7")
    a.org(0x580 + 19)
    w("@address", isf=I_W, asrc=A_ZERO, bsrc=B_ISD, alu=ADD, mar=1, mem=M_RD, msz=S_W, seq=JUMP, addr="BAM_0")
    # ------------------------------------------------------------ decimal (format VII-c), 59
    # ADDDC, SUBDC, SUBRDC as MAME's opADDDC/opSUBDC/opSUBRDC: the bytes as two decimal digits
    # (hi * 10 + lo, also for digits above 9), r = dst + src + CY, dst - src - CY or src - dst
    # - CY; CY = r out of 0..99 (r then brought back by 100); Z cleared if r or CY, else kept;
    # S and OV kept; the pattern byte is skipped. Star Wars counts its score with ADDDC.
    a.org(0x600)
    label("TAB_DC")
    for k in range(32):
        a.org(0x600 + k)
        w("", seq=JUMP, addr={0: "E_ADDDC", 1: "E_SUBDC", 2: "E_SUBRDC"}.get(k, "E_TRAP"))
    a.org(0x620)
    label("E_DC")
    w("take the sub-opcode", isf=I_B, seq=DISP, key=K_SUB, addr="TAB_DC")

    def dc_in(name):                                       # TB <- src, T4 <- dst, both as numbers
        label(name)                                        # (inline: the microcode stack is 4 deep)
        w("", seq=CALL, addr="AMR")
        mov(TB, V0, c="TB <- operand 1; operand 2", misc=M_OSEL1, seq=CALL, addr="AMRW")
        w("the pattern byte (not used)", isf=I_B)
        mov(T4, TB, seq=CALL, addr="BCDBIN")
        mov(TB, T4)
        mov(T4, V1, seq=CALL, addr="BCDBIN")
    label("BCDBIN")                                        # T4 <- (T4 >> 4 & 15) * 10 + (T4 & 15)
    mov(T6, T4, c="T6 <- x")
    w("the low digit", asel=CONST, ca=T6, bsrc=B_SMALL, cb=15, alu=AND, we=1)
    w("SH <- x", bsel=CONST, cb=T4, alu=PASSB, xdst=X_SH)
    w("CNT <- 4", bsrc=B_SMALL, cb=4, alu=PASSB, xdst=X_CNT)
    w("")
    w(">> 4", smd=SM_SHR, seq=LOOP)
    w("T4 <- the high digit", asel=CONST, ca=T4, asrc=A_SH, bsrc=B_SMALL, cb=15, alu=AND, we=1)
    w("2 hi", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=ADD, we=1)
    w("lo + 2 hi", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=ADD, we=1)
    w("4 hi", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=ADD, we=1)
    w("8 hi", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=ADD, we=1)
    w("8 hi + lo + 2 hi", asel=CONST, ca=T4, bsel=CONST, cb=T6, alu=ADD, we=1, seq=RET)
    dc_in("E_ADDDC")
    w("r <- dst + src + CY", asel=CONST, ca=T4, bsel=CONST, cb=TB, alu=ADC, we=1)
    w("as MAME's uint8_t", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=ZEXT, sz=S_B, we=1)
    mov(T6, T4, c="T6 <- r")
    w("r - 100", asel=CONST, ca=T6, bsel=CONST, cb=C_100, alu=SUB, sz=S_W, we=1)
    w("")
    w("below 100?", seq=BR, cond=C_UC, addr="DC_C0")
    mov(T4, T6, c="r <- r - 100", seq=JUMP, addr="DC_C1")
    dc_in("E_SUBDC")
    w("r <- dst - src - CY", asel=CONST, ca=T4, bsel=CONST, cb=TB, alu=SBC, sz=S_W, we=1, seq=JUMP, addr="DC_SUB")
    dc_in("E_SUBRDC")
    w("r <- src - dst - CY", asel=CONST, ca=TB, bsel=CONST, cb=T4, alu=SBC, sz=S_W, we=1)
    mov(T4, TB)
    label("DC_SUB")
    w("as MAME's int8_t", asel=CONST, ca=T4, bsel=CONST, cb=T4, alu=SEXT, sz=S_B, we=1)
    test(T4, sz=S_W)
    w("")
    w("negative?", seq=BR, cond=C_US, inv=1, addr="DC_C0")
    w("r + 100", asel=CONST, ca=T4, bsel=CONST, cb=C_100, alu=ADD, we=1)
    label("DC_C1")
    w("CY = 1", asel=CONST, ca=T7, bsrc=B_SMALL, cb=8, alu=PASSB, we=1, seq=JUMP, addr="DC_OUT")
    label("DC_C0")
    w("CY = 0", asel=CONST, ca=T7, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    label("DC_OUT")                                        # T4 = r (-28..155), T7 = CY in bit 3
    w("TA <- the flags", asel=CONST, ca=TA, bsrc=B_SMALL, ksel=KS_STAT, cb=0, alu=PASSB, we=1)
    w("CY out", asel=CONST, ca=TA, bsrc=B_SMALL, cb=8, alu=ANDN, we=1)
    w("CY in", asel=CONST, ca=TA, bsel=CONST, cb=T7, alu=OR, we=1)
    w("r or CY", asel=CONST, ca=T7, bsel=CONST, cb=T4, alu=OR, sz=S_W)
    w("")
    w("both zero: Z stays", seq=BR, cond=C_UZ, addr="DC_Z")
    w("Z <- 0", asel=CONST, ca=TA, bsrc=B_SMALL, cb=1, alu=ANDN, we=1)
    label("DC_Z")
    w("the flags", asel=CONST, ca=TA, bsrc=B_SMALL, cb=0, alu=OR, flg=F_LOAD)
    # (r / 10) << 4 | r % 10 as C does it: for a negative r (SUBDC, SUBRDC after a byte
    # overflow) the quotient and the remainder are negative, ORed as 32-bit values
    test(T4, sz=S_W)
    w("")
    w("negative?", seq=BR, cond=C_US, addr="DC_NEG")
    w("", seq=CALL, addr="DIV10")
    label("DC_POS")
    for _ in range(4):
        w("q * 2", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, we=1)
    w("| m", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=OR, we=1)
    mov(V1, T6, c="V1 <- the result", seq=JUMP, addr="STORE")
    label("DC_NEG")
    neg(T4, c="r <- -r")
    w("", seq=CALL, addr="DIV10")
    for _ in range(4):
        w("q * 2", asel=CONST, ca=T6, bsel=CONST, cb=T6, alu=ADD, we=1)
    neg(T6, c="-(q * 16)")
    neg(T4, c="-m")
    w("| -m", asel=CONST, ca=T6, bsel=CONST, cb=T4, alu=OR, we=1)
    mov(V1, T6, c="V1 <- the result", seq=JUMP, addr="STORE")
    label("DIV10")                                         # T6 <- T4 / 10, T4 <- T4 % 10 (T4 >= 0); T5
    w("q <- 0", asel=CONST, ca=T6, bsrc=B_SMALL, cb=0, alu=PASSB, we=1)
    label("DC_DIV")
    mov(T5, T4)
    w("r - 10", asel=CONST, ca=T5, bsrc=B_SMALL, cb=10, alu=SUB, sz=S_W, we=1)
    w("")
    w("below 10?", seq=BR, cond=C_UC, addr="DC_DIVE")
    mov(T4, T5, c="r <- r - 10")
    w("q + 1", asel=CONST, ca=T6, bsrc=B_SMALL, cb=1, alu=ADD, we=1, seq=JUMP, addr="DC_DIV")
    label("DC_DIVE")
    w("", seq=RET)

    a.org(0x5e0)
    label("TAB_BS")                                        # sub-opcode [4:0] of 5B
    for k in range(32):
        a.org(0x5e0 + k)
        w("", seq=JUMP, addr={2: "E_SCH1BSU"}.get(k, "E_TRAP"))
    a.org(0x500)
    label("TAB_STR")                                       # sub-opcode [4:0] of 58, 5A
    for k in range(32):
        a.org(0x500 + k)
        w("", seq=JUMP, addr={0: "E_CMPC", 8: "E_MOVCU", 9: "E_MOVCD", 10: "E_MOVCFU", 24: "E_SCHCU"}.get(k, "E_TRAP"))
    return a


def opcode_table(a):
    """see the header of v60u.sv for the fields"""
    tab = [a.labels["E_TRAP"]] * 256

    def put(op, entry, isz=S_W, isz2=None, ialu=0, iflg=0, fmt3=0, fmt7=0):
        if isz2 is None:
            isz2 = isz
        tab[op] = (a.labels[entry] | isz << 11 | ialu << 13 | iflg << 17 | fmt3 << 20 | isz2 << 21
                   | fmt7 << 23)

    sizes = (S_B, S_H, S_W)
    for op, sz in ((0x09, S_B), (0x1b, S_H), (0x2d, S_W)):
        put(op, "E_MOV", sz)
    put(0x3f, "E_MOVD", S_W)
    for op, s1, s2, alu in ((0x0b, S_B, S_H, ZEXT), (0x0d, S_B, S_W, ZEXT), (0x1d, S_H, S_W, ZEXT),
                            (0x0a, S_B, S_H, SEXT), (0x0c, S_B, S_W, SEXT), (0x1c, S_H, S_W, SEXT)):
        put(op, "E_MOVX", s1, s2, ialu=alu)
    for k, sz in enumerate(sizes):
        put(0x40 + 2 * k, "E_MOVEA", sz, S_W)
        put(0x38 + 2 * k, "E_NOT", sz)
        put(0x39 + 2 * k, "E_NEG", sz)
        put(0xb8 + 2 * k, "E_CMP", sz)
        put(0x20 + 2 * k, "E_IN", sz)
        put(0x21 + 2 * k, "E_OUT", sz, S_W)
        for base, alu, flg in ((0x80, ADD, F_ALL), (0x90, ADC, F_ALL), (0xa8, SUB, F_ALL),
                               (0x98, SBC, F_ALL), (0xa0, AND, F_LOGIC), (0x88, OR, F_LOGIC),
                               (0xb0, XOR, F_LOGIC)):
            put(base + 2 * k, "E_ALU", sz, ialu=alu, iflg=flg)
        for m in (0, 1):
            put(0xd0 + 2 * k + m, "E_INCDEC", sz, ialu=SUB, fmt3=1)
            put(0xd8 + 2 * k + m, "E_INCDEC", sz, ialu=ADD, fmt3=1)
            put(0xf0 + 2 * k + m, "E_TEST", sz, fmt3=1)
    put(0x87, "E_TEST1")
    put(0x97, "E_BIT1", ialu=OR)
    put(0xa7, "E_BIT1", ialu=ANDN)
    put(0xb7, "E_BIT1", ialu=XOR)
    put(0x13, "E_UPDPSW", S_W)
    put(0x4a, "E_UPDPSW", S_H)
    for cc in range(16):
        if cc != 11:
            put(0x60 + cc, "E_BCC8")
            put(0x70 + cc, "E_BCC16")
    put(0x48, "E_BSR")
    put(0xca, "E_RSR")
    put(0xcd, "E_NOP")
    for m in (0, 1):
        put(0xd6 + m, "E_JMP", S_B, fmt3=1)
        put(0xe8 + m, "E_JSR", S_B, fmt3=1)
        put(0xee + m, "E_PUSH", S_W, fmt3=1)
        put(0xe6 + m, "E_POP", S_W, fmt3=1)
    put(0x58, "E_STR", S_B, fmt7=1)
    put(0x5a, "E_STR", S_H, fmt7=1)
    for k, sz in enumerate(sizes):
        put(0x81 + 2 * k, "E_MUL", sz, ialu=SEXT)
        put(0x91 + 2 * k, "E_MULU", sz, ialu=ZEXT)
        put(0xa1 + 2 * k, "E_DIVS", sz)
        put(0xb1 + 2 * k, "E_DIVU", sz)
        put(0x50 + 2 * k, "E_REMS", sz)
        put(0x51 + 2 * k, "E_REMU", sz)
        put(0xa9 + 2 * k, "E_SHL", S_B, sz)                # the count is a byte
        put(0xb9 + 2 * k, "E_SHA", S_B, sz)
        put(0x89 + 2 * k, "E_ROT", S_B, sz)
        put(0x99 + 2 * k, "E_ROTC", S_B, sz)
        put(0x41 + 2 * k, "E_XCH", sz)
    put(0x19, "E_MOVT", S_H, S_B)
    put(0x29, "E_MOVT", S_W, S_B)
    put(0x2b, "E_MOVT", S_W, S_H)
    put(0x86, "E_MULX", S_W)
    put(0x96, "E_MULUX", S_W)
    put(0xa6, "E_DIVX", S_W)
    put(0xb6, "E_DIVUX", S_W)
    put(0x12, "E_LDPR", S_W)
    put(0x02, "E_STPR", S_W)
    put(0x47, "E_SETF", S_B)
    put(0x49, "E_CALL", S_B, S_W)
    put(0xc6, "E_DB")
    put(0xc7, "E_DB7")
    put(0xcc, "E_DISPOSE")
    put(0x5d, "E_BF", S_W, fmt7=1)
    put(0x59, "E_DC", S_B, fmt7=1)
    put(0x5b, "E_BS", S_W, fmt7=1)
    put(0x5c, "E_FP", S_W, fmt7=1)
    put(0x5f, "E_FP5F", S_W, fmt7=1)
    for m in (0, 1):
        put(0xe2 + m, "E_RET", S_W, fmt3=1)
        put(0xfa + m, "E_RETIS", S_H, fmt3=1)
        put(0xec + m, "E_PUSHM", S_W, fmt3=1)
        put(0xe4 + m, "E_POPM", S_W, fmt3=1)
        put(0xf6 + m, "E_GETPSW", S_W, fmt3=1)
        put(0xde + m, "E_PREPARE", S_W, fmt3=1)
    return tab


def main():
    a = program()
    os.makedirs(OUT, exist_ok=True)
    trap = a.encode({"seq": TRAP})
    words = [trap] * (1 << UA)
    for adr, (f, _) in a.words.items():
        words[adr] = a.encode(f)
    for lane in range(4):
        with open(os.path.join(MEM, f"um{lane}.mem"), "w") as f:
            for v in words:
                f.write(f"{(v >> (20 * lane)) & 0xfffff:05x}\n")
    with open(os.path.join(MEM, "optab.mem"), "w") as f:
        for v in opcode_table(a):
            f.write(f"{v:08x}\n")
    with open(os.path.join(MEM, "rf.mem"), "w") as f:
        assert not any(a.rf[96:]), "a register file word above 5F is used: v60u.sv has 96"
        for v in a.rf[:96]:
            f.write(f"{v:08x}\n")
    names = {}
    for name, adr in a.labels.items():
        names.setdefault(adr, []).append(name)
    with open(os.path.join(OUT, "listing.txt"), "w") as f:
        for adr in sorted(a.words):
            for name in names.get(adr, []):
                f.write(f"{name}:\n")
            flds, comment = a.words[adr]
            f.write(f"  {adr:03x}  {words[adr]:020x}  {comment}\n")
    print(f"{len(a.words)} microwords, {len(a.consts)} constants, {MEM}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
