#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The microprogram of z80u (rtl/z80u/z80u.sv), the small Z80 of the I/O board.

    tools/z80u_ucode.py            writes rtl/z80u/z80u_urom.sv
    tools/z80u_ucode.py --list     prints the program with its addresses

The output holds three things, all as plain logic (no block RAM, no .mem file):
  z80u_upkg   the addresses the sequencer needs by name, and the field codes
  z80u_urom   microword of an address
  z80u_disp   entry of an opcode: {prefix set, opcode} -> {pre-routine, entry address}
  z80u_tgt    the table of jump targets (a microword names its target by a 5-bit index)

A microword is one micro-operation. One with W waits for the Z80's clock enable and is what
happens ON that clock edge (so a W word is one T-state boundary); words without W run on the
clocks in between, at most three between two enables (checked in simulation by z80u itself).
See z80u.sv for what the fields do.

A rule the program keeps (z80u checks it in simulation, `rwhaz`): the register file is a LUT RAM
whose output is not defined in the clock after a write to the address it reads, so no word reads
a register in the clock after a word wrote it. A W word counts only if three words without W
precede it (then it can fall on the next clock).
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# --twolevel writes the microprogram as two tables (a word = the number of its action and of
# its sequencing). It was tried to save logic and costs more: 406 ALUTs against 191 for the one
# table of whole words, which Quartus minimizes well. Kept for the record.
FLAT = "--twolevel" not in sys.argv

RA = ["KEEP", "PCH", "PCL", "SP", "WZH", "WZL", "AF", "AFH", "SSS", "DDD", "RPH", "RPL",
      "RP2H", "RP2L", "HLH", "HLL", "BCH", "DE", "IREG"]
TS = ["NONE", "RFB", "DI", "SPEC"]
SPEC = ["F", "ZERO", "IR38"]
WR = ["NONE", "RFB", "DOUT", "FONLY", "RF16", "PC", "SP", "WZ"]
ALU = ["PASS", "PASS16", "IRALU", "UN", "ACCOP", "A16L", "A16H", "DECF", "DECN", "BT", "CPB",
       "INF", "LDAI", "RXDM", "RXDA"]
KK = ["K0", "INC", "DEC", "SX", "PM", "FINC", "XYI", "DEC2"]
WT = ["IMM", "W", "WA", "WIR"]
NK = ["NONE", "RD", "WR", "IOR", "IOW", "INTA", "MEMX", "XY6"]
SPC = ["NONE", "AFX", "EXX", "EXDH", "HALT", "DI", "RETN", "IM"]
SEQ = ["NEXT", "JMP", "CJ", "CE", "END", "RET", "RET1", "DISP"]

words = []          # dicts
labels = {}


def lab(name):
    assert name not in labels, name
    labels[name] = len(words)


def u(text=""):
    """One microword from a short text: tokens separated by blanks.
       W / WA / WIR      wait kind (W2, WA2, WIR2: let one enable pass first)
                                            ra=X      register file read address
       t=rfb|di|f|0|ir38 load T             wr=X:Y    write X (rfb,dout,fonly: Y = ALU code;
                                                      rf16,pc,sp,wz: Y = K code)
       nk=X              next T-state is a T1 of kind X (W words)
       spc=X             special action (words without W)
       ->L  jump, cj>L  jump if the condition is false, ce  end if false, end, ret, ret1, disp
    """
    w = dict(ra="KEEP", ts="NONE", wr="NONE", aux=None, wt="IMM", nk=None, spc=None, seq="NEXT",
             to=None, text=text, skip=False)
    for tok in text.split():
        if tok in ("W", "WA", "WIR", "W2", "WA2", "WIR2"):
            w["wt"] = tok.rstrip("2")
            w["skip"] = tok.endswith("2")
        elif tok.startswith("ra="):
            w["ra"] = tok[3:]
            assert w["ra"] in RA, tok
        elif tok.startswith("t="):
            v = tok[2:]
            if v == "rfb":
                w["ts"] = "RFB"
            elif v == "di":
                w["ts"] = "DI"
            else:
                w["ts"] = "SPEC"
                assert w["aux"] is None, text
                w["aux"] = ("spec", {"f": "F", "0": "ZERO", "ir38": "IR38"}[v])
        elif tok.startswith("wr="):
            d, x = tok[3:].split(":")
            w["wr"] = d.upper()
            assert w["wr"] in WR, tok
            assert w["aux"] is None, text
            if w["wr"] in ("RFB", "DOUT", "FONLY"):
                assert x in ALU, tok
                w["aux"] = ("alu", x)
            else:
                assert x in KK, tok
                w["aux"] = ("k", x)
        elif tok.startswith("nk="):
            w["nk"] = tok[3:]
            assert w["nk"] in NK, tok
        elif tok.startswith("spc="):
            w["spc"] = tok[4:]
            assert w["spc"] in SPC, tok
        elif tok.startswith("->"):
            w["seq"] = "JMP"
            w["to"] = tok[2:]
        elif tok.startswith("cj>"):
            w["seq"] = "CJ"
            w["to"] = tok[3:]
        elif tok in ("ce", "end", "ret", "ret1", "disp"):
            w["seq"] = tok.upper()
        else:
            raise ValueError(tok + " in " + text)
    if w["wt"] == "IMM":
        assert w["nk"] is None, text
        assert w["seq"] not in ("CE", "END", "DISP"), text
    else:
        assert w["spc"] is None, text
    words.append(w)


def prog(name, *lines):
    lab(name)
    for ln in lines:
        if ln.startswith(":"):
            lab(ln[1:])
        else:
            u(ln)


# ----------------------------------------------------------------------------------------------
# reset: the register file's reset values (SP, A, A' = FF as tv80's; PC and I = 0). Runs while
# reset_n is low; the sequencer then waits at RWAIT.
prog("RESET",
     "t=f ra=SP",
     "wr=rfb:PASS16 ra=AF",
     "wr=rfb:PASS16 spc=AFX",
     "ra=AF",
     "wr=rfb:PASS16 spc=AFX",
     "t=0 ra=PCH",
     "wr=rfb:PASS16 ra=IREG",
     "wr=rfb:PASS16",
     ":RWAIT",
     "W end")                         # T0 of tv80's first cycle

# M1 up to T3: every instruction's first three T-states. The opcode is taken at the end of T2
# and the instruction's own words start at the end of T3 (the entry table is registered).
prog("FETCH",
     "ra=PCH",
     "wr=pc:FINC",
     ":FETCH2",
     "WIR2 t=di",
     "W disp")
prog("INTA",                          # T1 lasts three enables in an acknowledge
     "W nk=INTA",
     "W nk=INTA ->FETCH2")

# the ends: n more T-states, then A <- PC and the next instruction. ra must be PC already.
prog("T6W", "W2", ":T4W", "W2", ":T2W", "WA2 end")
prog("T5W", "W ->T4W")
prog("T3W", "W ->T2W")
prog("T1W", "WA end")
# the turn of the other program (z80u DUAL): the sequencer comes here instead of to FETCH at the end of an
# instruction; the first word changes the context (z80u does that on the address U_CTX), then A <- PC
# of the program that goes on and the next instruction as after any end
prog("CTX", "", "", "ra=PCH", "WA end")

# the pre-routines: the rest of M1 and what follows it for a whole class of instructions
prog("MEMHL",
     "ra=HLH",
     "WA nk=MEMX ret")
prog("IMM36",                         # LD (HL),n
     "WA nk=RD",
     "wr=pc:INC ra=HLH",
     "W2 t=di",
     "WA nk=WR ret")
prog("XYD",                           # (IX+d), (IY+d): M1's rest, M6 reads d, M7
     "WA nk=RD",
     "wr=pc:INC ra=HLH",
     "W2 t=di",
     "wr=wz:SX",
     "ra=PCH",
     "WA nk=XY6",
     "wr=pc:XYI",
     "W2 t=di",                       # n of LD (IX+d),n; the opcode after DD CB d
     "ra=WZH",
     "W2",
     "WA nk=MEMX ret")
prog("IMM",                           # one or two immediate bytes: T, or WZ
     "WA nk=RD",
     ":IMMB",
     "wr=pc:INC ra=WZL",
     "W2 t=di ret1",
     "wr=rfb:PASS ra=PCH",
     "WA nk=RD",
     "wr=pc:INC ra=WZH",
     "W2 t=di",
     "wr=rfb:PASS ret")

# ----------------------------------------------------------------------------------------------
prog("LDRR",
     "ra=SSS",
     "t=rfb ra=DDD",
     ":WRP1",
     "wr=rfb:PASS ra=PCH ->T1W")
prog("HALT", "spc=HALT ->T1W")
prog("LDRM",
     "ra=DDD",
     ":RDM",
     "W2 t=di ->WRP1")
prog("LDMR",
     "ra=SSS",
     "t=rfb",
     ":WRM",
     "W wr=dout:PASS ra=PCH ->T2W")
prog("ALUR",
     "ra=SSS",
     "t=rfb ra=AF",
     ":ALU1",
     "wr=rfb:IRALU ra=PCH ->T1W")
prog("ALUM",
     "ra=AF",
     "W2 t=di ->ALU1")
prog("ALUN",
     "ra=AF ->ALU1")
prog("LDRN",
     "ra=DDD ->WRP1")
prog("INCR",
     "ra=DDD",
     ":UNR",
     "t=rfb",
     "wr=rfb:UN ra=PCH ->T1W")
prog("CBR",
     "ra=SSS ->UNR")
prog("UNM",                           # INC/DEC (HL), CB rotates, RES, SET on (HL)
     "W2 t=di",
     "W2 nk=WR",
     "W wr=dout:UN ra=PCH ->T2W")
prog("BITM",
     "W2 t=di",
     "wr=fonly:UN ra=PCH ->T2W")
prog("ACCOP",                         # RLCA RRCA RLA RRA DAA CPL SCF CCF, and NEG
     "ra=AF",
     "t=rfb",
     "wr=rfb:ACCOP ra=PCH ->T1W")
prog("INCRP",
     "ra=RPH",
     "wr=rf16:PM ra=PCH ->T3W")
prog("LDRPN",
     "ra=RPL",
     "wr=rfb:PASS ra=PCH",
     "WA nk=RD",
     "wr=pc:INC ra=RPH",
     "W2 t=di ->WRP1")
prog("ADDHL",                         # ADD HL,rp; ADC HL,rp; SBC HL,rp
     "WA",
     "ra=RPL",
     "t=rfb ra=HLL",
     "wr=rfb:A16L ra=RPH",
     "W",
     "t=rfb ra=HLH",
     "wr=rfb:A16H ra=PCH ->T6W")
prog("LDPA",                          # LD (BC),A  LD (DE),A
     "ra=AF",
     "t=rfb ra=RPH",
     ":WRA",
     "WA nk=WR ->WRM")
prog("LDAP",                          # LD A,(BC)  LD A,(DE)
     "ra=RPH",
     ":RDA",
     "WA nk=RD",
     "ra=AF ->RDM")
prog("LDNRP",                         # LD (nn),HL and ED LD (nn),rp
     "ra=RPL",
     "t=rfb ra=WZH",
     "WA nk=WR",
     "wr=rf16:INC ra=RPH",
     "W wr=dout:PASS",
     "t=rfb ra=WZH",
     "W ->WRA")
prog("LDRPNN",                        # LD HL,(nn) and ED LD rp,(nn)
     "WA nk=RD",
     "wr=rf16:INC ra=RPL",
     "W2 t=di",
     "wr=rfb:PASS ra=WZH",
     "WA nk=RD",
     "ra=RPH ->RDM")
prog("LDNA",
     "ra=AF",
     "t=rfb ra=WZH ->WRA")
prog("JPCC",                          # JP nn, JP cc,nn; the end of an IM 2 acknowledge
     "cj>CALLNT",
     "wr=pc:K0 ->T1W")
prog("CALLCC",
     "cj>CALLNT ra=SP",
     "wr=sp:DEC ra=PCH",
     "W",
     "t=rfb ra=SP",
     ":PUSHPC",
     "WA nk=WR",
     "wr=sp:DEC ra=PCL",
     "W wr=dout:PASS",
     "t=rfb ra=SP",
     "WA2 nk=WR",
     "ra=WZH",
     "W wr=dout:PASS",
     "wr=pc:K0 ->T2W",
     ":CALLNT",
     "ra=PCH ->T1W")
prog("RSTP",
     "t=0 ra=WZH",
     "wr=rfb:PASS ra=WZL",
     "t=ir38",
     "W",
     "wr=rfb:PASS ra=SP",
     "wr=sp:DEC ra=PCH",
     "t=rfb ra=SP ->PUSHPC")
prog("RETCC",
     "cj>T2W",
     "W",
     ":RET",
     "ra=SP",
     "WA nk=RD",
     "wr=sp:INC ra=WZL",
     "W2 t=di",
     "wr=rfb:PASS ra=SP",
     "WA nk=RD",
     "wr=sp:INC ra=WZH",
     "W2 t=di",
     "wr=rfb:PASS",
     "ra=WZH",                        # (a word between the write of WZ and its use)
     "wr=pc:K0 ->T1W")
prog("RETN", "spc=RETN ->RET")
prog("POP",
     "ra=SP",
     "WA nk=RD",
     "wr=sp:INC ra=RP2L",
     "W2 t=di",
     "wr=rfb:PASS ra=SP",
     "WA nk=RD",
     "wr=sp:INC ra=RP2H ->RDM")
prog("PUSH",
     "ra=SP",
     "wr=sp:DEC ra=RP2H",
     "t=rfb ra=SP",
     "WA2 nk=WR",
     "wr=sp:DEC ra=RP2L",
     "W wr=dout:PASS",
     "t=rfb ra=SP",
     "W ->WRA")
prog("EXAF", "spc=AFX ->T1W")
prog("EXX", "spc=EXX ->T1W")
prog("EXDH", "spc=EXDH ->T1W")
prog("DI", "spc=DI ->T1W")
prog("JPHL",
     "ra=HLH",
     "wr=pc:K0 ->T1W")
prog("LDSPHL",
     "ra=HLH",
     "wr=sp:K0 ra=PCH ->T3W")
prog("OUTNA",                         # OUT (n),A: the port address {A, n} is made in WZ
     "ra=AF",
     "t=rfb ra=WZH",
     "wr=rfb:PASS ra=PCH",
     "WA nk=RD",
     "wr=pc:INC ra=WZL",
     "W2 t=di",
     "wr=rfb:PASS ra=AF",
     "t=rfb ra=WZH",
     "WA nk=IOW",
     ":IOWR",
     "W nk=IOW wr=dout:PASS ra=PCH ->T3W")
prog("INAN",
     "ra=AF",
     "t=rfb ra=WZH",
     "wr=rfb:PASS ra=PCH",
     "WA nk=RD",
     "wr=pc:INC ra=WZL",
     "W2 t=di",
     "wr=rfb:PASS ra=WZH",
     "WA nk=IOR",
     "W nk=IOR ra=AF ->RDM")
prog("EXSP",
     "ra=SP",
     "WA nk=RD",
     "ra=WZL",
     "W2 t=di",
     "wr=rfb:PASS ra=HLL",
     "t=rfb",
     "W nk=WR",
     "ra=WZL",
     "W wr=dout:PASS",
     "t=rfb ra=HLL",
     "wr=rfb:PASS ra=SP",
     "wr=sp:INC",
     "W2",
     "WA nk=RD",
     "ra=WZL",
     "W2 t=di",
     "wr=rfb:PASS ra=HLH",
     "t=rfb",
     "W nk=WR",
     "ra=WZL",
     "W wr=dout:PASS",
     "t=rfb ra=HLH",
     "wr=rfb:PASS ra=SP",
     "wr=sp:DEC ra=PCH ->T4W")
prog("DJNZ",
     "ra=BCH",
     "t=rfb",
     "wr=rfb:DECN ra=PCH",
     "WA2 nk=RD",
     "wr=pc:INC",
     "W2 t=di",
     ":JRX",                          # JR, JR cc after IMM
     "ra=PCH",
     "WA ce",
     "wr=pc:SX ->T5W")

# ---------------------------------------------------------------------------------- ED
prog("INRC",
     "ra=BCH",
     "WA nk=IOR",
     "W nk=IOR ra=DDD",
     "W2 t=di",
     "wr=rfb:INF ra=PCH ->T1W")
prog("OUTCR",
     "ra=DDD",
     "t=rfb ra=BCH",
     "WA nk=IOW ->IOWR")
prog("IM", "spc=IM ->T1W")
prog("LDIA",
     "ra=AF",
     "t=rfb ra=IREG",
     "wr=rfb:PASS ra=PCH ->T2W")
prog("LDAI",
     "ra=IREG",
     "t=rfb ra=AF",
     "wr=rfb:LDAI ra=PCH ->T2W")
prog("LDAR",                          # flags as LD A,I (tv80), A = 0
     "ra=IREG",
     "t=rfb ra=AF",
     "wr=fonly:LDAI",
     "W",
     "t=0",
     "wr=rfb:PASS ra=PCH ->T1W")
prog("RRD",                           # tv80 makes RRD's M2 a read cycle, RLD's not
     "WA nk=RD ->RXD")
prog("RLD",
     "WA",
     ":RXD",
     "ra=HLH",
     "W2",
     "WA nk=RD",
     "ra=AF",
     "W2 t=di",
     "W2 nk=WR",
     "W wr=dout:RXDM",
     "wr=rfb:RXDA ra=PCH ->T2W")
prog("LDX",                           # LDI LDD LDIR LDDR
     "ra=BCH",
     "wr=rf16:DEC ra=HLH",
     "WA nk=RD",
     "wr=rf16:PM ra=AF",
     "W2 t=di",
     "wr=fonly:BT ra=DE",
     "WA nk=WR",
     "wr=rf16:PM",
     "W wr=dout:PASS ra=PCH",
     ":BLK4", "W2",
     ":BLK2", "WA2 ce",
     "wr=pc:DEC2 ->T5W")
prog("BLK3", "W ->BLK2")
prog("CPX",                           # CPI CPD CPIR CPDR
     "ra=BCH",
     "wr=rf16:DEC ra=HLH",
     "WA nk=RD",
     "wr=rf16:PM ra=AF",
     "W2 t=di",
     "wr=fonly:CPB ra=PCH",
     "WA",
     "W ->BLK4")
prog("INX",                           # INI IND INIR INDR
     "ra=BCH",
     "WA nk=IOR",
     "t=rfb",
     "wr=rfb:DECF ra=HLH",
     "W nk=IOR",
     "W2 t=di",
     "WA nk=WR",
     "wr=rf16:PM",
     "W wr=dout:PASS ra=PCH ->BLK3")
prog("OUTX",                          # OUTI OUTD OTIR OTDR
     "ra=BCH",
     "t=rfb",
     "wr=rfb:DECF ra=HLH",
     "WA2 nk=RD",
     "wr=rf16:PM ra=BCH",
     "W2 t=di",
     "WA nk=IOW",
     "W nk=IOW wr=dout:PASS ra=PCH ->BLK3")

# IM 2 acknowledge: T holds the vector's low byte, IR is JP's opcode (the sequencer's doing)
prog("INT2",
     "ra=WZL",
     "wr=rfb:PASS ra=IREG",
     "t=rfb ra=WZH",
     "W",
     "wr=rfb:PASS ra=SP",
     "wr=sp:DEC ra=PCH",
     "t=rfb ra=SP",
     "WA nk=WR",
     "wr=sp:DEC ra=PCL",
     "W wr=dout:PASS",
     "t=rfb ra=WZH",
     "wr=pc:K0",
     "ra=SP",
     "W2",
     "WA nk=WR",
     "ra=PCH",
     "W wr=dout:PASS",
     "W2",
     "WA nk=RD ->IMMB")


# ----------------------------------------------------------------------------------------------
# dispatch: (set, opcode) -> (pre, entry label). pre: 0 none, 1 MEMHL, 2 one immediate, 3 two.
def entry(iset, op):
    x, y, z = op >> 6, (op >> 3) & 7, op & 7
    p, q = y >> 1, y & 1
    if iset == 0:
        if x == 1:
            if op == 0x76:
                return 0, "HALT"
            if z == 6:
                return 1, "LDRM"
            if y == 6:
                return 1, "LDMR"
            return 0, "LDRR"
        if x == 2:
            return (1, "ALUM") if z == 6 else (0, "ALUR")
        if x == 0:
            if z == 0:
                return [(0, "T1W"), (0, "EXAF"), (0, "DJNZ"), (2, "JRX")][y] if y < 4 else (2, "JRX")
            if z == 1:
                return (0, "ADDHL") if q else (2, "LDRPN")
            if z == 2:
                return {0: (0, "LDPA"), 2: (0, "LDPA"), 1: (0, "LDAP"), 3: (0, "LDAP"),
                        4: (3, "LDNRP"), 5: (3, "LDRPNN"), 6: (3, "LDNA"), 7: (3, "RDA")}[y]
            if z == 3:
                return 0, "INCRP"
            if z in (4, 5):
                return (1, "UNM") if y == 6 else (0, "INCR")
            if z == 6:
                return (1, "WRM") if y == 6 else (2, "LDRN")
            return 0, "ACCOP"
        # x == 3
        if z == 0:
            return 0, "RETCC"
        if z == 1:
            if q == 0:
                return 0, "POP"
            return [(0, "RET"), (0, "EXX"), (0, "JPHL"), (0, "LDSPHL")][p]
        if z == 2:
            return 3, "JPCC"
        if z == 3:
            return [(3, "JPCC"), (0, "T1W"), (0, "OUTNA"), (0, "INAN"), (0, "EXSP"), (0, "EXDH"),
                    (0, "DI"), (0, "T1W")][y]
        if z == 4:
            return 3, "CALLCC"
        if z == 5:
            if q == 0:
                return 0, "PUSH"
            return (3, "CALLCC") if p == 0 else (0, "T1W")
        if z == 6:
            return 2, "ALUN"
        return 0, "RSTP"
    if iset == 1:
        if z == 6:
            return (1, "BITM") if x == 1 else (1, "UNM")
        return 0, "CBR"
    # ED
    if x == 1:
        if z == 0:
            return 0, "INRC"
        if z == 1:
            return 0, "OUTCR"
        if z == 2:
            return 0, "ADDHL"
        if z == 3:
            return (3, "LDRPNN") if q else (3, "LDNRP")
        if z == 4:
            return 0, "ACCOP"
        if z == 5:
            return 0, "RETN"
        if z == 6:
            return (0, "T1W") if op == 0x7E else (0, "IM")
        return {0x47: (0, "LDIA"), 0x4F: (0, "T2W"), 0x57: (0, "LDAI"), 0x5F: (0, "LDAR"),
                0x67: (0, "RRD"), 0x6F: (0, "RLD"), 0x77: (0, "IM"), 0x7F: (0, "T1W")}[op]
    if x == 2 and y >= 4 and z <= 3:
        return 0, ["LDX", "CPX", "INX", "OUTX"][z]
    return 0, "T1W"


def bits(v, n):
    return format(v, "0%db" % n)


def main():
    targets = []
    for w in words:
        if w["to"] is not None:
            assert w["to"] in labels, w["to"]
            if w["to"] not in targets:
                targets.append(w["to"])
    assert len(targets) <= 32, len(targets)
    aw = max(1, (len(words) - 1).bit_length())

    if "--list" in sys.argv:
        inv = {}
        for k, v in labels.items():
            inv.setdefault(v, []).append(k)
        for i, w in enumerate(words):
            for l in inv.get(i, []):
                print("%s:" % l)
            print("  %3d  %s" % (i, w["text"]))
        print(len(words), "words,", len(targets), "targets")
        return

    out = []
    out.append("// SPDX-License-Identifier: GPL-3.0-or-later")
    out.append("// Written by tools/z80u_ucode.py: the microprogram of z80u. Do not edit.")
    out.append("package z80u_upkg;")
    out.append("  localparam int UAW = %d;" % aw)
    for name in ("RESET", "RWAIT", "FETCH", "INTA", "MEMHL", "IMM36", "XYD", "IMM", "INT2", "CTX"):
        out.append("  localparam logic [UAW-1:0] U_%s = %d'd%d;" % (name, aw, labels[name]))
    for pre, lst in (("RA", RA), ("TS", TS), ("SPEC", SPEC), ("WR", WR), ("ALU", ALU), ("K", KK),
                     ("WT", WT), ("NK", NK), ("SPC", SPC), ("SEQ", SEQ)):
        n = max(1, (len(lst) - 1).bit_length())
        for i, s in enumerate(lst):
            nm = s if not s.startswith("K") or pre != "K" else s
            out.append("  localparam logic [%d:0] %s_%s = %d'd%d;" % (n - 1, pre, nm, n, i))
    out.append("endpackage")
    out.append("")
    out.append("// {t[4:0], seq[2:0], nk/spc[2:0], skip, wt[1:0], aux[3:0], wr[2:0], ts[1:0], ra[4:0]}")
    out.append("(* altera_attribute = \"-name AUTO_ROM_RECOGNITION OFF\" *)")
    out.append("module z80u_urom (input logic [%d:0] a, output logic [27:0] q);" % (aw - 1))
    acts, seqs, rows = [], [], []
    for w in words:
        assert not (w["ts"] == "SPEC" and w["wr"] != "NONE"), w["text"]
    for i, w in enumerate(words):
        t = bits(targets.index(w["to"]), 5) if w["to"] is not None else "xxxxx"
        seq = bits(SEQ.index(w["seq"]), 3)
        if w["wt"] == "IMM":
            ns = bits(SPC.index(w["spc"] or "NONE"), 3)
        else:
            ns = bits(NK.index(w["nk"] or "NONE"), 3)
        wt = bits(WT.index(w["wt"]), 2)
        if w["aux"] is None:
            aux = "xxxx"
        elif w["aux"][0] == "alu":
            aux = bits(ALU.index(w["aux"][1]), 4)
        elif w["aux"][0] == "k":
            aux = bits(KK.index(w["aux"][1]), 4)
        else:
            aux = bits(SPEC.index(w["aux"][1]), 4)
        wr = bits(WR.index(w["wr"]), 3)
        ts = bits(TS.index(w["ts"]), 2)
        ra = bits(RA.index(w["ra"]), 5)
        sk = ("1" if w["skip"] else "0") if w["wt"] != "IMM" else "x"
        act = "%s_%s_%s_%s_%s_%s_%s" % (ns, sk, wt, aux, wr, ts, ra)
        sq = "%s_%s" % (t, seq)
        rows.append((act, sq, w["text"]))
    if FLAT:
        out.append("  always_comb begin")
        out.append("    case (a)")
        for i, (act, sq, text) in enumerate(rows):
            out.append("      %d'd%d: q = 28'b%s_%s;  // %s" % (aw, i, sq, act, text))
        out.append("      default: q = 28'bxxxxx_xxx_xxx_x_xx_xxxx_xxx_xx_xxxxx;")
        out.append("    endcase")
        out.append("  end")
    else:
        # two levels: a word is the number of its action and the number of its sequencing
        for act, sq, text in rows:
            if act not in acts:
                acts.append(act)
            if sq not in seqs:
                seqs.append(sq)
        na = max(1, (len(acts) - 1).bit_length())
        nq = max(1, (len(seqs) - 1).bit_length())
        out.append("  logic [%d:0] ai;" % (na - 1))
        out.append("  logic [%d:0] si;" % (nq - 1))
        out.append("  always_comb begin")
        out.append("    case (a)")
        for i, (act, sq, text) in enumerate(rows):
            out.append("      %d'd%d: begin ai = %d'd%d; si = %d'd%d; end  // %s" %
                       (aw, i, na, acts.index(act), nq, seqs.index(sq), text))
        out.append("      default: begin ai = %d'bx; si = %d'bx; end" % (na, nq))
        out.append("    endcase")
        out.append("    case (ai)")
        for i, act in enumerate(acts):
            out.append("      %d'd%d: q[19:0] = 20'b%s;" % (na, i, act))
        out.append("      default: q[19:0] = 20'bx;")
        out.append("    endcase")
        out.append("    case (si)")
        for i, sq in enumerate(seqs):
            out.append("      %d'd%d: q[27:20] = 8'b%s;" % (nq, i, sq))
        out.append("      default: q[27:20] = 8'bx;")
        out.append("    endcase")
        out.append("  end")
    out.append("endmodule")
    out.append("")
    out.append("module z80u_tgt (input logic [4:0] t, output logic [%d:0] a);" % (aw - 1))
    out.append("  always_comb begin")
    out.append("    case (t)")
    for i, t in enumerate(targets):
        out.append("      5'd%d: a = %d'd%d;  // %s" % (i, aw, labels[t], t))
    out.append("      default: a = %d'bx;" % aw)
    out.append("    endcase")
    out.append("  end")
    out.append("endmodule")
    out.append("")
    out.append("// pre: 0 none, 1 an instruction with (HL), 2 one immediate byte, 3 two")
    out.append("(* altera_attribute = \"-name AUTO_ROM_RECOGNITION OFF\" *)")
    out.append("module z80u_disp (input logic [1:0] iset, input logic [7:0] ir,")
    out.append("                  output logic [1:0] pre, output logic [%d:0] ent);" % (aw - 1))
    out.append("  always_comb begin")
    out.append("    case ({iset, ir})")
    for iset in range(3):
        for op in range(256):
            pre, l = entry(iset, op)
            out.append("      10'h%03x: begin pre = 2'd%d; ent = %d'd%d; end  // %s" %
                       (iset * 256 + op, pre, aw, labels[l], l))
    out.append("      default: begin pre = 2'bx; ent = %d'bx; end" % aw)
    out.append("    endcase")
    out.append("  end")
    out.append("endmodule")
    # z80u_urom_r: the same words behind a register with an enable, in the form the synthesis turns into a
    # block ROM (2 M10K instead of ~200 ALM; since 2026-11-22 there are free blocks); don't-care bits are 0
    i0 = next(k for k, l in enumerate(out) if l.startswith("module z80u_urom "))
    i1 = next(k for k in range(i0, len(out)) if out[k] == "endmodule")
    out.append("")
    out.append("module z80u_urom_r (input logic clk, input logic en, input logic [%d:0] a, output logic [27:0] q);" % (aw - 1))
    out.append("  (* ramstyle = \"M10K\" *) logic [27:0] m [0:%d];" % ((1 << aw) - 1))
    out.append("  initial begin")
    seen = set()
    for l in out[i0 + 1:i1]:
        if ": q = " in l and "default" not in l:
            head, rest = l.split(": q = ", 1)
            val, _, cmt = rest.partition(";")
            n = int(head.strip().split("'d")[1])
            seen.add(n)
            out.append("    m[%d] = %s;%s" % (n, val.replace("x", "0"), cmt))
    for n in range(1 << aw):
        if n not in seen:
            out.append("    m[%d] = 28'd0;" % n)
    out.append("  end")
    out.append("  always_ff @(posedge clk) if (en) q <= m[a];")
    out.append("endmodule")
    path = os.path.join(ROOT, "rtl", "z80u", "z80u_urom.sv")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", newline="\n") as f:
        f.write("\n".join(out) + "\n")
    print("%d words, %d jump targets -> %s" % (len(words), len(targets), path))


main()
