#!/usr/bin/env python3
"""The geometry microprogram of the 3D layer for the float engine fpe (rtl/fpe/fpe.sv): stage A
of docs/stage4.md, what MAME's push_object does for one object (model1_v.cpp), up to the quad
records that the sort (B) and the edge walk (C) take.

    tools/geo_ucode.py             writes build/geo/um0.mem .. um3.mem, rf.mem, listing.txt

The assembler and its rules are those of tools/fpe_ucode.py (the geometry probe); this file
only holds the program. The specification is tools/render_ref.py.

A job (32 words, written by the list walker) is one object of command 1 or 0x41, or one
direct list of command 2, with the view state it is drawn under, as the list gave it:
   0 command (0 none yet: the engine waits, 1 object, 2 direct list, 3 stop: for tests)
   1..12 the matrix          13..18 centre x, y and the view's x1, x2, y1, y2 (integers, as
   19, 20 zoom x, y (the list's floats; MAME keeps four times them)   set_viewport keeps them)
   21, 22 view shift x, y    23..25 light direction (not normalized)
   26 flags: 0 specular enabled, 1 odd frame (blinking colours), 2 the 0x41 pass; 31:16 for an
      object: the records to pass over first (a later piece of an object that the walker has
      cut up for the two engines: only their flags are read, for the colour address and for
      where the strip's two points are; the size counts them as well)
   27 colour address         28 polygon address (bit 23: polygon RAM) / direct: the list's
   29 size / direct: the     30 where the records go (0: after the job before)    base
      command's word offset
The engine answers in the same job: 28 <- the address of its first record, 30 <- record
count | bit 31 "the object left a key for the quads after it" (z rule 0), 31 <- that key, and
last 0 <- 0, which frees the slot. Then it takes the next job: in the system the other of its
two slots (job_mask 0x3F), in the test of sim/geo the next 32 words (build/geo_test/).

A quad record is 8 words: the sort key (float bits), {above 31, inherit 30, moire 16,
colour 14:0}, the four points {y[15:0], x[15:0]}, the colour's inputs {object 31, brightness
30:24, the colour word 15:0} (for the edge walk's recolouring), a zero word.
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fpe_ucode import (Asm, P, HALT, ADD, SUB, AND, OR, XOR, PASS, SHR, SHL,  # noqa: E402
                       IZ, FLT, IF_LT, IF_NLT, IF_NEG, IF_NNEG, IF_Z, IF_NZ)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.environ.get("GEO_OUT") or os.path.join(ROOT, "build", "geo")
# GEO_EXP=nocolour: a MEASUREMENT variant, not a picture: the colour word is still read (it goes into the record's
# colour inputs), but the palette, blinking and the colour table are left out (COL = 0) - what a colour unit outside
# stage A would save (2026-11-22)
EXP = os.environ.get("GEO_EXP", "")
# COLUNIT: the records' colours are made by rtl/g3d/g3d_colour.sv beside the engines (2026-11-22): the engine
# writes w1 without a colour and w6 = {object, brightness, the colour RAM entry (colour address - 40000)}; the
# colour word, the palette, blinking, the colour table and direct polygons' backdrop pen are the unit's.
# The hardware needs it (g3d_colour reads w6's entry); GEO_COLUNIT=0 only for tests of the old program.
COLUNIT = os.environ.get("GEO_COLUNIT", "1") == "1"
# RECIP: a point's projection divides once, 1 / z, and multiplies x and y by it (MAME divides x / z and y / z): half
# the divisions, which wait for the one divider (34 clocks each, four a record). Not MAME's rounding: a screen
# coordinate can differ where the quotient's last bit decides it (2026-11-22, measured on the test frames)
RECIP = os.environ.get("GEO_RECIP", "1") == "1"
# Two speed-ups of the quads' light (2026-11-21; together ~7 % of the 3D chain, the same results);
# GEO_LC=0 / GEO_ORD=0 switch them off (the program before them):
# LC: the light parameters are read only when a quad's light mode differs from that of the quad
# lit before it in the same job (commands 4-6, which write them, wait for both engines to be
# idle, so within a job they cannot change); saves four memory reads for most quads
LC = os.environ.get("GEO_LC", "1") == "1"
# ORD: the sort key and the first half of the colour (colour RAM, palette, blinking), which do
# not depend on the light, are written before it, so that the assembler places them in the wait
# for 1 / sqrt (flag-setting operations keep their order)
ORD = os.environ.get("GEO_ORD", "1") == "1"

# the engine's bus: 32-bit words, addresses = SDRAM byte address / 4, except the on-chip ones
ROM_BASE = 0x1C00000 >> 2          # polygon ROM (mpr-14890 .. 14897), 16 MB
TGPRAM_BASE = 0x2C00000 >> 2       # colour RAM (MAME's tgp_ram, command 4), two entries a word
LP_BASE = 0x2E00000 >> 2           # light parameters, four words a mode: a, d, s, power
REC_BASE = 0x2E80000 >> 2          # quad records (the test's; the walker gives each engine its own)
PRAM_BASE = 0x3000000 >> 2         # polygon RAM (command 5), 16 MB
XLAT_BASE = 0x910000 >> 2          # colour table, two entries a word
LIST_BASE = 0x600000 >> 2          # display lists
PAL_BASE = 0xFFF000                # on chip: palette entries 1000-13FF, entry 0 at +400
JOB_BASE = 0xFF0000                # on chip: the jobs
JOB_WORDS = 32
REC_WORDS = 8

OLD0, OLD1, NEW0, NEW1 = 0, 1, 2, 3     # the strip's points (X0-X3)
PX, PY, PZ, SX, SY, OC = 0, 1, 2, 3, 4, 5   # words of a point; OC: the planes it is outside of


def f32bits(x):
    return struct.unpack("<I", struct.pack("<f", x))[0]


def program(job_mask=0x3F):
    a = Asm()
    M = [a.slot(f"M{k}") for k in range(12)]
    JXC, JYC, JX1, JX2, JY1, JY2 = (a.slot(n) for n in ("JXC", "JYC", "JX1", "JX2", "JY1", "JY2"))
    ZXR, ZYR, VX, VY = (a.slot(n) for n in ("ZXR", "ZYR", "VIEWX", "VIEWY"))
    LR = [a.slot(f"LR{k}") for k in range(3)]
    CMD, JFL, TEX, PADR, SIZE, OUTP = (a.slot(n) for n in ("CMD", "JFL", "TEX", "PADR", "SIZE", "OUTP"))
    job = [CMD] + M + [JXC, JYC, JX1, JX2, JY1, JY2, ZXR, ZYR, VX, VY] + LR + [JFL, TEX, PADR, SIZE, OUTP]
    assert len(job) == JOB_WORDS - 1

    # the view as the job derives it
    ZX, ZY, XCF, YCF = (a.slot(n) for n in ("ZOOMX", "ZOOMY", "XCF", "YCF"))
    AB, AT, AL, AR = (a.slot(n) for n in ("A_BOTTOM", "A_TOP", "A_LEFT", "A_RIGHT"))
    LIGHT = [a.slot(f"L{k}") for k in range(3)]
    SPEC_EN, NODD, ATTR0 = (a.slot(n) for n in ("SPEC_EN", "NODD", "ATTR0"))
    # the job's bookkeeping
    JOBP, OUTPTR, COUNT, KNOWN, LASTK, OLDZ, PBASE, JSTART = (
        a.slot(n) for n in ("JOBP", "OUTPTR", "COUNT", "KNOWN", "LASTK", "OLDZ", "PBASE", "JSTART"))
    SKIPN, PA0, PA1, SA0, SA1 = (a.slot(n) for n in ("SKIPN", "PA0", "PA1", "SA0", "SA1"))
    # a record
    FLAGS, TYPE, LINK = (a.slot(n) for n in ("FLAGS", "TYPE", "LINK"))
    RN = [a.slot(f"RN{k}") for k in range(3)]
    R0 = [a.slot(f"R0{k}") for k in range(3)]
    R1 = [a.slot(f"R1{k}") for k in range(3)]
    TN = [a.slot(f"TN{k}") for k in range(3)]
    NN = [a.slot(f"NN{k}") for k in range(3)]
    Q = [a.slot(f"Q{k}") for k in range(4)]
    RZ = [a.slot("RZ0"), a.slot("RZ1")] if RECIP else None   # (RECIP) 1 / z of the strip's two new points
    DET, N2, SQ, RS = (a.slot(n) for n in ("DET", "N2", "SQ", "RS"))
    LA, LD, LS, LPW = (a.slot(n) for n in ("LA", "LD", "LS", "LPOWER"))
    LASTLM = a.slot("LASTLM") if LC else None   # the light mode of LA..LPW, all ones: none yet
    DIF, DIFP, SPEC, SV, LN, LUM = (a.slot(n) for n in ("DIF", "DIFP", "SPEC", "SV", "LN", "LUM"))
    ZK, ZMIN, ZMAX, INH, ATTR, COL = (a.slot(n) for n in ("ZK", "ZMIN", "ZMAX", "INH", "ATTR", "COL"))
    CINF = a.slot("CINF")           # the colour's inputs, record word 6 (the edge walk recolours with them)
    CTMP = a.slot("CTMP")
    PK = [a.slot(f"PK{k}") for k in range(4)]
    # the clipper
    ITEM, LVL, MASK, SP, NEWI, CA, SLA, SLB, CASEN = (
        a.slot(n) for n in ("ITEM", "LVL", "MASK", "SP", "NEWI", "CA", "SLA", "SLB", "CASEN"))
    STK = [a.slot(f"STK{k}") for k in range(4)]
    XT = [a.slot(f"XT{k}") for k in range(27)]      # the transform's products
    T = [a.slot(f"T{k}") for k in range(48)]
    U = [a.slot(f"U{k}") for k in range(24)]        # the clipper's own temporaries

    C0, C1, CHALF, C2, C4, C255 = (a.cf(x) for x in (0.0, 1.0, 0.5, 2.0, 4.0, 255.0))
    CMAG = a.cu(0x4B400000)                          # 1.5 * 2^23: integer <-> float
    CFFFF, C3FFFFF, C800000, C40000, C3FF, C400 = (a.cu(x) for x in (0xFFFF, 0x3FFFFF, 0x800000, 0x40000, 0x3FF, 0x400))
    C1000, C4000, C10000, CFFFFFFFF = (a.cu(x) for x in (0x1000, 0x4000, 0x10000, 0xFFFFFFFF))
    CVALID, CINH = a.cu(0x80000000), a.cu(0x40000000)
    CJOB, CROM, CPRAM, CTGP, CPAL, CLP = (a.cu(x) for x in (JOB_BASE, ROM_BASE, PRAM_BASE, TGPRAM_BASE, PAL_BASE, LP_BASE))
    CXLR, CXLG, CXLB = (a.cu(XLAT_BASE + k * 0x1000) for k in range(3))
    CITEM0 = a.cu(4 << 4 | 5 << 8 | 6 << 12 | 7 << 16)

    def i2f(d, n):
        """d <- float(n) for an integer |n| < 2^22: the integer in a float's mantissa"""
        a.iop("add", ADD, d=d, a=n, b=CMAG)
        a.fsub(d, d, CMAG)

    def transform(raw_points, roles, normal):
        """M * point + translation for the points, M * normal; written level by level"""
        t = iter(XT)
        prod = []
        for raw in raw_points:
            prod.append([[next(t) for _ in range(3)] for _ in range(3)])
        nprod = [[next(t) for _ in range(3)] for _ in range(3)] if normal else None
        for raw, pr in zip(raw_points, prod):
            for row in range(3):
                for col in range(3):
                    a.fmul(pr[row][col], M[row + 3 * col], raw[col])
        if normal:
            for row in range(3):
                for col in range(3):
                    a.fmul(nprod[row][col], RN[col], M[row + 3 * col])
        groups = prod + ([nprod] if normal else [])
        for pr in groups:
            for row in range(3):
                a.fadd(pr[row][0], pr[row][0], pr[row][1])
        for pr in prod:
            for row in range(3):
                a.fadd(pr[row][0], pr[row][0], pr[row][2])
        if normal:
            for row in range(3):
                a.fadd(TN[row], nprod[row][0], nprod[row][2])
        for pr, role in zip(prod, roles):
            for row in range(3):
                a.fadd(P(role, row), pr[row][0], M[9 + row])

    def screen(role, qx, qy, tmp, always=False):
        """pixel of a projected point; project() gives a point behind the eye 0, 0"""
        a.fmul(tmp[0], qx, ZX)
        a.fmul(tmp[1], qy, ZY)
        a.fadd(tmp[0], tmp[0], VX)
        a.fadd(tmp[1], tmp[1], VY)
        a.fadd(tmp[0], XCF, tmp[0])
        a.fsub(tmp[1], YCF, tmp[1])
        a.f2i(P(role, SX), tmp[0])
        a.f2i(P(role, SY), tmp[1])
        if not always:
            a.cmpf(C0, P(role, PZ))                       # 0 < z ?
            a.cmov(IF_NLT, P(role, SX), C0)
            a.cmov(IF_NLT, P(role, SY), C0)

    def div_start(k, role):
        if RECIP:
            a.fdiv(RZ[k], C1, P(role, PZ))
            return
        a.fdiv(Q[2 * k], P(role, PX), P(role, PZ))
        a.fdiv(Q[2 * k + 1], P(role, PY), P(role, PZ))

    def div_finish(k, role, tmp):
        if RECIP:
            a.fmul(Q[2 * k], P(role, PX), RZ[k])
            a.fmul(Q[2 * k + 1], P(role, PY), RZ[k])
        screen(role, Q[2 * k], Q[2 * k + 1], tmp)

    planes = ((AB, PY, True), (AT, PY, False), (AL, PX, False), (AR, PX, True))

    def out_test(role, tmp, d):
        """d <- the planes (bit 0 bottom, 1 top, 2 left, 3 right) the point is outside of"""
        for k, (A, _, _) in enumerate(planes):
            a.fmul(tmp[k], P(role, PZ), A)
        a.mov(d, C0)
        for k, (_, c, greater) in enumerate(planes):
            if greater:
                a.cmpf(tmp[k], P(role, c))                # c > z * a
            else:
                a.cmpf(P(role, c), tmp[k])                # c < z * a
            a.iop("or #", OR, d=d, a=d, const=1 << k, cw=IF_LT)

    def pack(d, role, tmp):
        """{y[15:0], x[15:0]} of a point's pixel"""
        a.iop("shl", SHL, d=d, b=P(role, SY), sh=16)
        a.iop("and", AND, d=tmp, a=P(role, SX), b=CFFFF)
        a.iop("or", OR, d=d, a=d, b=tmp)

    def emit(roles, tmp):
        """the quad record, its points as the four roles name them"""
        for k, role in enumerate(roles):
            pack(PK[k], role, tmp[k])
        a.setmar(OUTPTR)
        a.wr(ZK)
        a.wr(ATTR)
        for k in range(4):
            a.wr(PK[k])
        a.wr(CINF)
        a.wr(C0)
        a.mov(OUTPTR, "MAR")
        a.iop("add #", ADD, d=COUNT, a=COUNT, const=1)

    # colour: the colour RAM's word at the colour address, its palette entry 1000 | bits 9:0,
    # each channel through the colour table at (channel << 8) | brightness
    def colour(lum, objects, part=0):
        """COL <- the colour of the quad at colour address TEX with brightness `lum`; objects
        also blink and have the unlit bit, direct polygons have neither. part 1: only the colour
        word and the palette entry (not using lum), part 2: the rest, 0: all"""
        ta, tx, th, tw = T[34], T[35], T[36], T[37]
        cl, ci, cr, lu = T[38], T[39], T[40], T[41]
        if COLUNIT:
            # the colour RAM entry: the colour unit reads the colour word itself
            if part != 2:
                a.iop("sub", SUB, d=tx, a=TEX, b=C40000)
            return tx
        if part == 2:
            if COLUNIT:
                return tx
            if EXP == "nocolour":
                a.mov(COL, C0)
                return tx
            return colour_rest(lum, objects, tx, cl, cr, lu)
        a.iop("sub", SUB, d=ta, a=TEX, b=C40000)
        a.iop("shr", SHR, d=tw, b=ta, sh=1)
        a.iop("add", ADD, a=tw, b=CTGP, mar=1)
        a.rd()
        a.store(tx)
        a.iop("shr", SHR, d=th, b="MDR", sh=16)
        a.iop("and #", AND, a=ta, const=1, cmp=1)
        a.cmov(IF_NZ, tx, th)
        a.iop("and", AND, d=tx, a=tx, b=CFFFF)                   # the colour word
        if COLUNIT:
            return tx
        if EXP == "nocolour":
            if part != 1:
                a.mov(COL, C0)
            return tx
        a.iop("and", AND, d=ci, a=tx, b=C3FF)
        a.iop("add", ADD, a=ci, b=CPAL, mar=1)
        a.rd()
        a.store(cl)                                               # the palette entry
        if objects:
            # blinking (bits 11:10 = 1) on odd frames: red, green, blue <- green, blue, red
            r1, r2, r3 = T[42], T[43], T[44]
            a.iop("shr", SHR, d=r1, b=cl, sh=5)
            a.iop("and #", AND, d=r1, a=r1, const=0x1F)
            a.iop("shr", SHR, d=r2, b=cl, sh=5)
            a.iop("and", AND, d=r2, a=r2, b=C3FF)
            a.iop("and #", AND, d=r2, a=r2, const=0xE0)              # (c >> 10) << 5
            a.iop("or", OR, d=r1, a=r1, b=r2)
            a.iop("and #", AND, d=r3, a=cl, const=0x1F)
            a.iop("shl", SHL, d=r3, b=r3, sh=10)
            a.iop("or", OR, d=r1, a=r1, b=r3)
            a.iop("shr", SHR, d=r2, b=tx, sh=10)
            a.iop("and #", AND, d=r2, a=r2, const=3)
            a.iop("xor #", XOR, d=r2, a=r2, const=1)
            a.iop("or", OR, a=r2, b=NODD, cmp=1)
            a.cmov(IF_Z, cl, r1)
        if part == 1:
            return tx
        return colour_rest(lum, objects, tx, cl, cr, lu)

    def colour_rest(lum, objects, tx, cl, cr, lu):
        if objects:                                           # bit 10 (also when blinking): full brightness
            a.mov(lu, lum)
            a.iop("and", AND, a=tx, b=C400, cmp=1)
            a.cmov(IF_NZ, lu, a.cu(63))
        else:
            a.mov(lu, lum)
        lh, ch, v = T[45], T[46], T[47]
        a.iop("shr", SHR, d=lh, b=lu, sh=1)                       # the table's word: entry >> 1
        for k, base in enumerate((CXLR, CXLG, CXLB)):
            if k:
                a.iop("shr", SHR, d=ch, b=cl, sh=5 * k)
                a.iop("and #", AND, d=ch, a=ch, const=0x1F)
            else:
                a.iop("and #", AND, d=ch, a=cl, const=0x1F)
            a.iop("shl", SHL, d=ch, b=ch, sh=7)
            a.iop("or", OR, d=ch, a=ch, b=lh)
            a.iop("add", ADD, a=ch, b=base, mar=1)
            a.rd()
            a.iop("shr", SHR, d=v, b="MDR", sh=3)
            a.iop("shr", SHR, d=cr, b="MDR", sh=19)
            a.iop("and #", AND, a=lu, const=1, cmp=1)
            a.cmov(IF_NZ, v, cr)
            a.iop("and #", AND, d=v, a=v, const=0x1F)
            if k == 0:
                a.iop("shl", SHL, d=COL, b=v, sh=10)
            elif k == 1:
                a.iop("shl", SHL, d=v, b=v, sh=5)
                a.iop("or", OR, d=COL, a=COL, b=v)
            else:
                a.iop("or", OR, d=COL, a=COL, b=v)
        return tx

    def zkey():
        """ZK, INH and the key the object leaves (OLDZ, LASTK, KNOWN) of the quad"""
        # the sort key: the least or the greatest z of the four points (rules 1, 2), the key of
        # the quad before it (rule 0), or zero (rule 3)
        a.mov(ZMIN, P(OLD1, PZ))
        a.mov(ZMAX, P(OLD1, PZ))
        for role in (OLD0, NEW0, NEW1):
            a.cmpf(P(role, PZ), ZMIN)
            a.cmov(IF_LT, ZMIN, P(role, PZ))
            a.cmpf(ZMAX, P(role, PZ))
            a.cmov(IF_LT, ZMAX, P(role, PZ))
        zm, zt = U[0], U[1]
        a.iop("shr", SHR, d=zm, b=FLAGS, sh=10)
        a.iop("and #", AND, d=zm, a=zm, const=3)
        a.mov(ZK, OLDZ)
        a.iop("xor #", XOR, a=zm, const=1, cmp=1)
        a.cmov(IF_Z, ZK, ZMIN)
        a.iop("xor #", XOR, a=zm, const=2, cmp=1)
        a.cmov(IF_Z, ZK, ZMAX)
        a.iop("xor #", XOR, a=zm, const=3, cmp=1)
        a.cmov(IF_Z, ZK, C0)
        # rule 0 before this object's own first key: the sort takes the key of the quad before
        # it in list order, which another engine may have made
        a.mov(INH, C0)
        a.iop("or", OR, a=zm, b=KNOWN, cmp=1)
        a.cmov(IF_Z, INH, CINH)
        # rules 1 and 2 set the key that rule 0 takes
        a.iop("shr", SHR, d=zt, b=zm, sh=1)
        a.iop("xor", XOR, d=zt, a=zt, b=zm)
        a.iop("and #", AND, a=zt, const=1, cmp=1)
        a.cmov(IF_NZ, OLDZ, ZK)
        a.cmov(IF_NZ, LASTK, ZK)
        a.cmov(IF_NZ, KNOWN, CVALID)

    def cinf(lum, tx, objects):
        """CINF <- {object 31, brightness 30:24, the colour word 15:0}: what the colour is made of,
        except the palette and the colour table, which may change before the picture's repeat"""
        t = CTMP
        a.iop("and #", AND, d=t, a=lum, const=0x7F)
        a.iop("shl", SHL, d=t, b=t, sh=24)
        a.iop("or", OR, d=CINF, a=t, b=tx)
        if objects:
            a.iop("or", OR, d=CINF, a=CINF, b=a.cu(0x80000000))

    # ------------------------------------------------------------ start, next job
    a.mov(JOBP, CJOB)
    a.mov(OUTPTR, C0)
    a.label("JOB")
    a.setmar(JOBP)                                            # the command word: 0, wait
    a.rd()
    a.store(CMD)
    a.tst(CMD)
    a.br(IZ, "JOB")
    a.iop("add #", ADD, a=JOBP, const=1, mar=1)
    a.rd()
    for d in job[1:-1]:
        a.rd_store(d)
    a.store(job[-1])
    a.tst(OUTP)
    a.cmov(IF_NZ, OUTPTR, OUTP)
    a.mov(JSTART, OUTPTR)
    # the view: zoom as MAME keeps it, the centre as a float, the frustum's four slopes
    a.fmul(ZX, ZXR, C4)
    a.fmul(ZY, ZYR, C4)
    i2f(XCF, JXC)
    i2f(YCF, JYC)
    for d, x, c, v, z in ((AL, JX1, JXC, VX, ZX), (AR, JX2, JXC, VX, ZX)):
        t = T[len(a.block) % 8]
        a.iop("sub", SUB, d=t, a=x, b=c)                    # float(x1 - xc) - viewx
        i2f(t, t)
        a.fsub(t, t, v)
        a.fdiv(d, t, z)
    for d, y, k in ((AB, JY1, 8), (AT, JY2, 9)):
        t = T[k]
        a.iop("sub", SUB, d=t, a=JYC, b=y)                  # float(-y1 + yc) - viewy
        i2f(t, t)
        a.fsub(t, t, VY)
        a.fdiv(d, t, ZY)
    # the light, normalized as glm::normalize does: v * (1 / sqrt(v . v))
    sq = T[10:13]
    for k in range(3):
        a.fmul(sq[k], LR[k], LR[k])
    a.fadd(N2, sq[0], sq[1])
    a.fadd(N2, N2, sq[2])
    a.fsqrt(SQ, N2)
    a.wait_div()
    a.fdiv(RS, C1, SQ)
    a.wait_div()
    for k in range(3):
        a.fmul(LIGHT[k], LR[k], RS)
    # the job's flags
    a.iop("and #", AND, d=SPEC_EN, a=JFL, const=1)
    a.iop("shr", SHR, d=NODD, b=JFL, sh=1)
    a.iop("and #", AND, d=NODD, a=NODD, const=1)
    a.iop("xor #", XOR, d=NODD, a=NODD, const=1)
    a.iop("shl", SHL, d=ATTR0, b=JFL, sh=29)
    a.iop("and", AND, d=ATTR0, a=ATTR0, b=CVALID)
    a.mov(COUNT, C0)
    a.mov(KNOWN, C0)
    a.mov(LASTK, C0)
    a.mov(OLDZ, C0)
    if LC:
        a.mov(LASTLM, CFFFFFFFF)
    a.iop("pass", PASS, b=CMD, key=1)
    a.dispatch([None, "OBJ", "DIRECT", "END"])

    # ------------------------------------------------------------ an object
    a.label("OBJ")
    a.tst(SIZE)
    a.cmov(IF_Z, SIZE, CFFFFFFFF)                           # size 0: no limit
    a.iop("and", AND, a=PADR, b=C800000, cmp=1)
    a.mov(PBASE, CROM)
    a.cmov(IF_NZ, PBASE, CPRAM)
    a.iop("and", AND, d=PADR, a=PADR, b=C3FFFFF)
    a.iop("add", ADD, d=PADR, a=PADR, b=PBASE)
    # where the strip's two points are: the object's first two, or, after the records a later
    # piece passes over, what their links leave (push_object's old_p0 and old_p1)
    a.iop("shr", SHR, d=SKIPN, b=JFL, sh=16)
    a.mov(PA0, PADR)
    a.iop("add #", ADD, d=PA1, a=PADR, const=3)
    a.iop("add #", ADD, d=PADR, a=PADR, const=6)
    a.label("SKIP")
    a.tst(SKIPN)
    a.br(IZ, "OBJP")
    a.iop("sub #", SUB, d=SIZE, a=SIZE, const=1)              # (the walker passes over less than the size)
    a.iop("sub #", SUB, d=SKIPN, a=SKIPN, const=1)
    a.setmar(PADR)
    a.rd()
    a.store(FLAGS)
    a.iop("and #", AND, d=TYPE, a=FLAGS, const=3, cmp=1)      # type 0 ends the object
    a.br(IZ, "JOBEND")
    a.iop("add #", ADD, d=T[30], a=TEX, const=1)
    a.iop("and", AND, a=FLAGS, b=C1000, cmp=1)
    a.cmov(IF_NZ, TEX, T[30])
    a.iop("add #", ADD, d=SA0, a=PADR, const=4)
    a.iop("add #", ADD, d=SA1, a=PADR, const=7)
    a.iop("xor #", XOR, a=TYPE, const=2, cmp=1)               # type 2: one point, twice
    a.cmov(IF_Z, SA1, SA0)
    a.iop("add #", ADD, d=PADR, a=PADR, const=10)
    a.iop("shr", SHR, d=LINK, b=FLAGS, sh=8)
    a.iop("and #", AND, d=LINK, a=LINK, const=3)
    a.iop("pass", PASS, b=LINK, key=1)
    a.dispatch(["S_link_02", "S_link_1", "S_link_02", "S_link_3"])
    a.label("S_link_02")
    a.mov(PA0, SA0)
    a.mov(PA1, SA1)
    a.jmp("SKIP")
    a.label("S_link_1")
    a.mov(PA1, SA0)
    a.jmp("SKIP")
    a.label("S_link_3")
    a.mov(PA0, SA1)
    a.jmp("SKIP")
    a.label("OBJP")
    a.setmar(PA0)
    a.rd()
    for d in R0[:2]:
        a.rd_store(d)
    a.store(R0[2])
    a.setmar(PA1)
    a.rd()
    for d in R1[:2]:
        a.rd_store(d)
    a.store(R1[2])
    transform([R0, R1], [NEW0, NEW1], normal=False)
    div_start(0, NEW0)
    div_start(1, NEW1)
    out_test(NEW0, T[16:20], P(NEW0, OC))
    out_test(NEW1, T[20:24], P(NEW1, OC))
    a.wait_div()
    div_finish(0, NEW0, T[0:2])
    div_finish(1, NEW1, T[2:4])
    a.sync()
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)

    # ------------------------------------------------------------ one polygon record
    a.label("REC")
    a.tst(SIZE)
    a.br(IZ, "JOBEND")
    a.iop("sub #", SUB, d=SIZE, a=SIZE, const=1)
    a.setmar(PADR)
    a.rd()
    for d in [FLAGS] + RN + R0 + R1[:2]:
        a.rd_store(d)
    a.store(R1[2])
    a.iop("and #", AND, d=TYPE, a=FLAGS, const=3, cmp=1)      # type 0 ends the object
    a.br(IZ, "JOBEND")
    a.iop("add #", ADD, d=T[30], a=TEX, const=1)
    a.iop("and", AND, a=FLAGS, b=C1000, cmp=1)
    a.cmov(IF_NZ, TEX, T[30])
    a.iop("xor #", XOR, a=TYPE, const=2, cmp=1)               # type 2: one point, twice
    for k in range(3):
        a.cmov(IF_Z, R1[k], R0[k])

    transform([R0, R1], [NEW0, NEW1], normal=True)
    div_start(0, NEW0)
    # in the divider's shadow: the back-face test's determinant of old 1, old 0, new 0, the
    # new points' planes, the normal's square
    p1, p2, p3 = OLD1, OLD0, NEW0
    d1 = T[0:3]
    d2 = T[3:6]
    for k in range(3):
        a.fsub(d1[k], P(p2, k), P(p1, k))
    for k in range(3):
        a.fsub(d2[k], P(p3, k), P(p1, k))
    m = T[6:12]
    a.fmul(m[0], d1[1], d2[2])
    a.fmul(m[1], d2[1], d1[2])
    a.fmul(m[2], d1[2], d2[0])
    a.fmul(m[3], d2[2], d1[0])
    a.fmul(m[4], d1[0], d2[1])
    a.fmul(m[5], d2[0], d1[1])
    for k in range(3):
        a.fsub(m[2 * k], m[2 * k], m[2 * k + 1])
    for k in range(3):
        a.fmul(m[2 * k], P(p1, k), m[2 * k])
    a.fadd(DET, m[0], m[2])
    a.fadd(DET, DET, m[4])
    out_test(NEW0, T[16:20], P(NEW0, OC))
    out_test(NEW1, T[20:24], P(NEW1, OC))
    sq = T[12:15]
    for k in range(3):
        a.fmul(sq[k], TN[k], TN[k])
    a.fadd(N2, sq[0], sq[1])
    a.fadd(N2, N2, sq[2])

    # does the record give a quad? Not without a link, and not a back face.
    a.iop("shr", SHR, d=LINK, b=FLAGS, sh=8)
    a.iop("and #", AND, d=LINK, a=LINK, const=3, cmp=1)
    a.br(IZ, "SHORT")
    a.iop("and", AND, a=FLAGS, b=C4000, cmp=1)
    a.br(IZ, "LIT", inv=1)
    a.cmpf(C0, DET)                                           # 0 < determinant: a back face
    a.br(FLT, "SHORT")

    a.label("LIT")
    # the normal to length one, exactly: n * (1 / sqrt(n . n))
    a.fsqrt(SQ, N2)
    lm, lt = T[26], T[27]

    def light_mode():
        # the light mode is bits 20:17 of the flags and bit 22 as bit 7
        a.iop("shr", SHR, d=lm, b=FLAGS, sh=17)
        a.iop("and #", AND, d=lm, a=lm, const=15)
        a.iop("shr", SHR, d=lt, b=FLAGS, sh=15)
        a.iop("and #", AND, d=lt, a=lt, const=0x80)
        a.iop("or", OR, d=lm, a=lm, b=lt)

    def light_params():
        a.iop("shl", SHL, d=lm, b=lm, sh=2)
        a.iop("add", ADD, a=lm, b=CLP, mar=1)
        a.rd()
        for d in (LA, LD, LS):
            a.rd_store(d)
        a.store(LPW)

    if LC:
        # (while the root is under way) the parameters of the quad lit before, if its mode
        light_mode()
        a.iop("xor", XOR, a=lm, b=LASTLM, cmp=1)
        a.br(IZ, "LIT_LP")
        a.mov(LASTLM, lm)
        light_params()
        a.label("LIT_LP")
    a.wait_div()
    a.fdiv(RS, C1, SQ)
    div_finish(0, NEW0, T[24:26])
    if ORD:
        # (while 1 / sqrt is under way) what does not need the light
        zkey()
        colour(LUM, True, part=1)
    a.wait_div()
    div_start(1, NEW1)
    for k in range(3):
        a.fmul(NN[k], TN[k], RS)

    # light: ambient + diffuse * max(0, N.L) + specular, as brightness 0..63
    if not LC:
        light_mode()
        light_params()
    dl = T[28:31]
    for k in range(3):
        a.fmul(dl[k], NN[k], LIGHT[k])
    a.fadd(DIF, dl[0], dl[1])
    a.fadd(DIF, DIF, dl[2])
    a.mov(DIFP, DIF)
    a.cmpf(DIF, C0)
    a.cmov(IF_LT, DIFP, C0)                                   # max(0, N.L)
    s1, s2 = T[31], T[32]
    a.fmul(SV, C2, DIF)
    a.fmul(SV, SV, NN[2])
    a.fsub(SV, SV, LIGHT[2])
    a.mov(s1, SV)
    for power in (2, 4, 7):
        a.fmul(s2, s1, s1)
        a.iop("sub #", SUB, a=LPW, const=power, cmp=1)
        a.cmov(IF_NNEG, s1, s2)
    a.fmul(SPEC, s1, LS)
    a.cmpf(C1, SPEC)
    a.cmov(IF_LT, SPEC, C1)
    a.tst(SPEC_EN)
    a.cmov(IF_Z, SPEC, C0)
    a.tst(LPW)
    a.cmov(IF_Z, SPEC, C0)
    a.cmpf(C0, LS)
    a.cmov(IF_NLT, SPEC, C0)
    a.cmpf(C0, SV)
    a.cmov(IF_NLT, SPEC, C0)
    a.fmul(LN, LD, DIFP)
    a.fadd(LN, LA, LN)
    a.fadd(LN, LN, SPEC)
    a.cmpf(C1, LN)
    a.cmov(IF_LT, LN, C1)                                     # min(1, light)
    li = T[33]
    a.fmul(li, C255, LN)
    a.f2i(li, li)
    a.iop("shr", SHR, d=LUM, b=li, sh=2)
    a.tst(li)
    a.cmov(IF_NEG, LUM, C0)

    if ORD:
        colour(LUM, True, part=2)
        tx_o = T[35]
    else:
        tx_o = colour(LUM, True)
    cinf(LUM, tx_o, True)
    if not ORD:
        zkey()
    mo = U[2]
    a.iop("shl", SHL, d=mo, b=FLAGS, sh=3)                   # moire, bit 13 -> 16
    a.iop("and", AND, d=mo, a=mo, b=C10000)
    a.iop("or", OR, d=ATTR, a=ATTR0, b=INH)
    a.iop("or", OR, d=ATTR, a=ATTR, b=mo)
    if not COLUNIT:
        a.iop("or", OR, d=ATTR, a=ATTR, b=COL)

    a.wait_div()
    div_finish(1, NEW1, T[24:26])
    # a quad inside all four planes goes out as it is; the others go through the clipper
    oc = U[3]
    a.iop("or", OR, d=oc, a=P(OLD1, OC), b=P(OLD0, OC))
    a.iop("or", OR, d=oc, a=oc, b=P(NEW0, OC))
    a.iop("or", OR, a=oc, b=P(NEW1, OC), cmp=1)
    a.br(IZ, "CLIP", inv=1)
    emit((OLD1, OLD0, NEW0, NEW1), U[4:8])
    a.jmp("NEXT")

    # no quad: only the points are finished, the strip needs them
    a.label("SHORT")
    div_start(1, NEW1)
    div_finish(0, NEW0, T[24:26])
    a.wait_div()
    div_finish(1, NEW1, T[26:28])

    # the strip moves on
    a.label("NEXT")
    a.iop("add #", ADD, d=PADR, a=PADR, const=10)
    a.iop("pass", PASS, b=LINK, key=1)
    a.dispatch(["link_02", "link_1", "link_02", "link_3"])
    a.label("link_02")
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)
    a.jmp("REC")
    a.label("link_1")
    a.xswap(OLD1, NEW0)
    a.jmp("REC")
    a.label("link_3")
    a.xswap(OLD0, NEW1)
    a.jmp("REC")

    # ------------------------------------------------------------ the end of a job
    a.label("JOBEND")
    a.iop("add #", ADD, a=JOBP, const=28, mar=1)
    a.iop("or", OR, d=U[8], a=COUNT, b=KNOWN)
    a.wr(JSTART)
    a.wr(SIZE)                                                # (word 29 is not read)
    a.wr(U[8])
    a.wr(LASTK)
    a.setmar(JOBP)
    a.wr(C0)                                                  # the slot is free
    a.iop("add #", ADD, d=JOBP, a=JOBP, const=JOB_WORDS)
    a.iop("and", AND, d=JOBP, a=JOBP, b=a.cu(job_mask))
    a.iop("or", OR, d=JOBP, a=JOBP, b=CJOB)
    a.jmp("JOB")

    # ------------------------------------------------------------ the frustum clipper
    # MAME's fclip, depth first, without recursion: a piece is an item {points p3 p2 p1 p0
    # (four bits each, from bit 4), kind (bit 3), level (bits 2:0)}; the piece still to do
    # waits on a stack of four. The quad's points are copied to points 4-7; level L makes its
    # cut points in points 8 + 2L and 9 + 2L, which stay valid while the levels below it work.
    a.label("CLIP")
    for k, role in enumerate((OLD1, OLD0, NEW0, NEW1)):
        a.xset(4 + k, 4 + k)
        for f in (PX, PY, PZ, SX, SY):
            a.mov(P(4 + k, f), P(role, f))
    a.mov(ITEM, CITEM0)
    a.mov(SP, C0)

    a.label("C_LOOP")
    for k in range(4):
        a.xload(4 + k, ITEM, 4 + 4 * k)
    a.iop("and #", AND, d=LVL, a=ITEM, const=7)
    a.iop("and #", AND, a=ITEM, const=8, cmp=1)
    a.br(IZ, "C_OPP2", inv=1)
    a.iop("xor #", XOR, a=LVL, const=4, cmp=1)
    a.br(IZ, "C_EMIT")
    a.iop("pass", PASS, b=LVL, key=1)
    a.dispatch([f"C_T{k}" for k in range(4)])

    # the points of the piece against plane k: which are outside
    for k, (A, c, greater) in enumerate(planes):
        a.label(f"C_T{k}")
        tp = U[4:8]
        for i in range(4):
            a.fmul(tp[i], P(4 + i, PZ), A)
        a.mov(MASK, C0)
        for i in range(4):
            if greater:
                a.cmpf(tp[i], P(4 + i, c))
            else:
                a.cmpf(P(4 + i, c), tp[i])
            a.iop("or #", OR, d=MASK, a=MASK, const=1 << i, cw=IF_LT)
        a.jmp("C_CASE")

    a.label("C_CASE")
    a.tst(MASK)
    a.br(IZ, "C_NEXTLVL")                                     # none outside: the next plane
    a.iop("xor #", XOR, a=MASK, const=15, cmp=1)
    a.br(IZ, "C_POP")                                         # all outside: the piece is gone
    a.iop("pass", PASS, b=MASK, key=1)
    # the point i that is outside while its predecessor is not; the points are turned so
    # that it comes first, and the case depends on whether points 1 and 2 are outside too
    cases = {(False, False): "C_ONE", (True, False): "C_TWO", (True, True): "C_THREE", (False, True): "C_OPP"}
    entries = [None] * 16
    for mask in range(1, 15):
        out = [bool(mask >> j & 1) for j in range(4)]
        i = next(i for i in range(4) if out[i] and not out[(i - 1) & 3])
        o2 = [out[(i + j) & 3] for j in range(4)]
        entries[mask] = f"C_M{mask}"
    a.dispatch(entries)
    case_ids = {"C_ONE": 0, "C_TWO": 1, "C_THREE": 2, "C_OPP": 3}
    for mask in range(1, 15):
        out = [bool(mask >> j & 1) for j in range(4)]
        i = next(i for i in range(4) if out[i] and not out[(i - 1) & 3])
        o2 = [out[(i + j) & 3] for j in range(4)]
        a.label(f"C_M{mask}")
        a.mov(CASEN, a.cu(case_ids[cases[(o2[1], o2[2])]]))
        a.jmp(f"C_ROT{i}")
    for i in range(4):
        a.label(f"C_ROT{i}")
        if i:
            f, lo, hi = U[8], U[9], U[10]
            a.iop("and", AND, d=f, a=ITEM, b=a.cu(0xFFFF0))
            a.iop("shr", SHR, d=lo, b=f, sh=4 * i)
            a.iop("shl", SHL, d=hi, b=f, sh=16 - 4 * i)
            a.iop("or", OR, d=lo, a=lo, b=hi)
            a.iop("and", AND, d=lo, a=lo, b=a.cu(0xFFFF0))
            a.iop("and #", AND, d=ITEM, a=ITEM, const=0xF)
            a.iop("or", OR, d=ITEM, a=ITEM, b=lo)
        a.iop("pass", PASS, b=CASEN, key=1)
        a.dispatch(["C_ONE", "C_TWO", "C_THREE", "C_OPP"])

    def field(d, k):
        """d <- point k of the item"""
        a.iop("shr", SHR, d=d, b=ITEM, sh=4 + 4 * k)
        a.iop("and #", AND, d=d, a=d, const=15)

    def cut(pa, pb, dest):
        """the point where the edge from point pa to point pb (of the item) meets the plane of
        the item's level, into point `dest` (a register holding its number)"""
        a.xload(4, ITEM, 4 + 4 * pa)
        a.xload(5, ITEM, 4 + 4 * pb)
        a.xload(6, dest)
        a.call("C_CUT")

    def new_item(d, parts):
        """d <- {level + 1, the four points}; a part is ("f", k) for point k of the item or a
        register holding a point number"""
        n, t = U[10], U[11]                                  # built apart: d may be ITEM
        a.iop("add #", ADD, d=n, a=LVL, const=1)
        for j, p in enumerate(parts):
            if isinstance(p, tuple):
                field(t, p[1])
                a.iop("shl", SHL, d=t, b=t, sh=4 + 4 * j)
            else:
                a.iop("shl", SHL, d=t, b=p, sh=4 + 4 * j)
            a.iop("or", OR, d=n, a=n, b=t)
        a.mov(d, n)

    def slots():
        a.iop("and #", AND, d=LVL, a=ITEM, const=7)
        a.iop("shl", SHL, d=SLA, b=LVL, sh=1)
        a.iop("add #", ADD, d=SLA, a=SLA, const=8)
        a.iop("add #", ADD, d=SLB, a=SLA, const=1)

    # 0 outside: a pentagon remains, as a quad and a triangle
    a.label("C_ONE")
    slots()
    cut(0, 1, SLA)
    cut(3, 0, SLB)
    slots()
    new_item(NEWI, [("f", 3), SLB, SLA, SLA])
    a.call("C_PUSH")
    slots()
    new_item(ITEM, [SLA, ("f", 1), ("f", 2), ("f", 3)])
    a.jmp("C_LOOP")
    # 0 and 1 outside: a quad remains
    a.label("C_TWO")
    slots()
    cut(1, 2, SLA)
    cut(3, 0, SLB)
    slots()
    new_item(ITEM, [SLA, ("f", 2), ("f", 3), SLB])
    a.jmp("C_LOOP")
    # 0, 1 and 2 outside: a triangle remains (also the second triangle of C_OPP)
    a.label("C_THREE")
    slots()
    cut(2, 3, SLA)
    cut(3, 0, SLB)
    slots()
    new_item(ITEM, [SLA, ("f", 3), SLB, SLB])
    a.jmp("C_LOOP")
    # 0 and 2 outside: two triangles; the second waits as the turned piece of kind 1
    a.label("C_OPP")
    slots()
    cut(0, 1, SLA)
    cut(1, 2, SLB)
    a.iop("or #", OR, d=NEWI, a=ITEM, const=8)
    a.call("C_PUSH")
    slots()
    new_item(ITEM, [SLA, ("f", 1), SLB, SLB])
    a.jmp("C_LOOP")
    a.label("C_OPP2")
    a.iop("and", AND, d=ITEM, a=ITEM, b=a.cu(0xFFFFFFF7))
    a.jmp("C_THREE")

    a.label("C_NEXTLVL")
    a.iop("add #", ADD, d=ITEM, a=ITEM, const=1)
    a.jmp("C_LOOP")

    # a piece through all four planes: a record
    a.label("C_EMIT")
    emit((4, 5, 6, 7), U[12:16])

    a.label("C_POP")
    a.tst(SP)
    a.br(IZ, "NEXT")
    a.iop("sub #", SUB, d=SP, a=SP, const=1)
    a.iop("pass", PASS, b=SP, key=1)
    a.dispatch([f"C_POP{k}" for k in range(4)])
    for k in range(4):
        a.label(f"C_POP{k}")
        a.mov(ITEM, STK[k])
        a.jmp("C_LOOP")

    a.label("C_PUSH")
    a.iop("pass", PASS, b=SP, key=1)
    a.dispatch([f"C_PUSH{k}" for k in range(4)])
    for k in range(4):
        a.label(f"C_PUSH{k}")
        a.mov(STK[k], NEWI)
        a.iop("add #", ADD, d=SP, a=SP, const=1)
        a.ret()

    # clip_point: X4 = p1, X5 = p2, X6 = the new point; the plane is the item's level
    a.label("C_CUT")
    a.iop("pass", PASS, b=LVL, key=1)
    a.dispatch([f"C_CUT{k}" for k in range(4)])
    for k, (A, _, _) in enumerate(planes):
        a.label(f"C_CUT{k}")
        a.mov(CA, A)
        a.jmp("C_CUTY" if k < 2 else "C_CUTX")
    for name, c in (("C_CUTY", PY), ("C_CUTX", PX)):
        a.label(name)
        tt, nn, dd, uu = U[16], U[17], U[18], U[19]
        e1, e2 = U[20], U[21]
        a.fmul(tt, P(5, PZ), CA)
        a.fsub(tt, tt, P(5, c))                               # p2.z a - p2.c
        a.fsub(dd, P(5, PZ), P(4, PZ))
        a.fmul(dd, dd, CA)
        a.fsub(nn, P(5, c), P(4, c))
        a.fsub(dd, dd, nn)                                    # (p2.z - p1.z) a - (p2.c - p1.c)
        a.fdiv(e1, tt, dd)                                    # t
        a.wait_div()
        a.fsub(uu, C1, e1)                                    # u = 1 - t
        for f in (PX, PY, PZ):
            pa, pb = U[22], U[23]
            a.fmul(pa, P(4, f), e1)
            a.fmul(pb, P(5, f), uu)
            a.fadd(P(6, f), pa, pb)
        a.fdiv(e1, P(6, PX), P(6, PZ))                        # project_always
        a.fdiv(e2, P(6, PY), P(6, PZ))
        a.wait_div()
        screen(6, e1, e2, U[16:18], always=True)
        a.ret()

    # ------------------------------------------------------------ direct polygons
    # command 2: screen coordinates in the list, no clipping (push_direct). PADR is the list's
    # base, SIZE the command's word offset; list word pairs are memory words.
    DZ, DLUM, LUMV, DSTEP = (a.slot(n) for n in ("DZ", "DLUM", "LUMV", "DSTEP"))

    def direct_point(role, r):
        """project_direct: the centre plus x, the centre minus y, truncated"""
        t = U[16:18]
        a.fadd(t[0], XCF, r[0])
        a.fsub(t[1], YCF, r[1])
        a.f2i(P(role, SX), t[0])
        a.f2i(P(role, SY), t[1])

    a.label("DIRECT")
    a.iop("shr", SHR, d=U[0], b=SIZE, sh=1)
    a.iop("add", ADD, d=PADR, a=PADR, b=U[0])
    a.iop("add #", ADD, a=PADR, const=1, mar=1)
    a.rd()
    a.store(TEX)
    a.iop("add #", ADD, a=PADR, const=3, mar=1)
    a.rd()
    a.rd_store(R0[0])
    a.rd_store(R0[1])
    a.store(R0[2])
    a.iop("add #", ADD, a=PADR, const=7, mar=1)
    a.rd()
    a.rd_store(R1[0])
    a.rd_store(R1[1])
    a.store(R1[2])
    a.iop("add #", ADD, d=PADR, a=PADR, const=9)
    direct_point(NEW0, R0)
    direct_point(NEW1, R1)
    a.sync()
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)

    a.label("D_REC")
    a.iop("add #", ADD, a=PADR, const=1, mar=1)
    a.rd()
    for d in [FLAGS, DLUM, U[1]] + R0 + [DZ] + R1[:2]:
        a.rd_store(d)
    a.store(R1[2])
    a.iop("and #", AND, d=TYPE, a=FLAGS, const=3, cmp=1)
    a.br(IZ, "JOBEND")
    a.iop("add #", ADD, d=U[2], a=TEX, const=1)
    a.iop("and", AND, a=FLAGS, b=C1000, cmp=1)
    a.cmov(IF_NZ, TEX, U[2])
    a.mov(DSTEP, a.cu(10))
    a.iop("xor #", XOR, a=TYPE, const=2, cmp=1)              # type 2: one point, its z the key
    a.cmov(IF_Z, DZ, R0[2])
    for k in range(3):
        a.cmov(IF_Z, R1[k], R0[k])
    a.cmov(IF_Z, DSTEP, a.cu(6))
    a.iop("add", ADD, d=PADR, a=PADR, b=DSTEP)
    direct_point(NEW0, R0)
    direct_point(NEW1, R1)
    a.iop("shr", SHR, d=LINK, b=FLAGS, sh=8)
    a.iop("and #", AND, d=LINK, a=LINK, const=3, cmp=1)
    a.br(IZ, "D_NEXT")
    # brightness: f2i(float(lum >> 24) * 2) >> 2, at most 63
    a.iop("shr", SHR, d=LUMV, b=DLUM, sh=25)
    a.iop("sub #", SUB, a=LUMV, const=64, cmp=1)
    a.cmov(IF_NNEG, LUMV, a.cu(63))
    tx = colour(LUMV, False)
    cinf(LUMV, tx, False)
    mo, nm, t = U[3], U[4], U[5]
    a.iop("shl", SHL, d=mo, b=FLAGS, sh=3)                   # moire, bit 13 -> 16
    a.iop("and", AND, d=mo, a=mo, b=C10000)
    a.iop("xor", XOR, d=nm, a=mo, b=C10000)                  # not moire
    if not COLUNIT:
        # moire with colour entry 0: the backdrop pen (palette entry 0) at its brightness
        a.iop("add", ADD, a=a.cu(PAL_BASE + 0x400), b=C0, mar=1)
        a.rd()
        pv, pc, pt = U[6], U[7], U[8]
        a.store(pv)
        a.iop("and #", AND, d=pc, a=pv, const=0x1F)
        a.iop("shl", SHL, d=pc, b=pc, sh=10)
        a.iop("shr", SHR, d=pt, b=pv, sh=5)
        a.iop("and #", AND, d=pt, a=pt, const=0x1F)
        a.iop("shl", SHL, d=pt, b=pt, sh=5)
        a.iop("or", OR, d=pc, a=pc, b=pt)
        a.iop("shr", SHR, d=pt, b=pv, sh=10)
        a.iop("and #", AND, d=pt, a=pt, const=0x1F)
        a.iop("or", OR, d=pc, a=pc, b=pt)
        a.iop("and", AND, d=pt, a=pv, b=a.cu(0x8000))
        a.iop("xor", XOR, d=pt, a=pt, b=a.cu(0x8000))            # bit 15 clear: half brightness
        a.iop("or", OR, d=pc, a=pc, b=pt)
        a.iop("and", AND, d=t, a=tx, b=C3FF)
        a.iop("or", OR, a=t, b=nm, cmp=1)
        a.cmov(IF_Z, COL, pc)
    a.mov(ZK, DZ)
    a.iop("or", OR, d=ATTR, a=ATTR0, b=mo)
    if not COLUNIT:
        a.iop("or", OR, d=ATTR, a=ATTR, b=COL)
    # moire whose four points are one dot: nothing
    dd = U[9]
    a.mov(dd, nm)
    for role in (OLD0, NEW0, NEW1):
        for f in (SX, SY):
            a.iop("xor", XOR, d=t, a=P(role, f), b=P(OLD1, f))
            a.iop("or", OR, d=dd, a=dd, b=t)
    a.tst(dd)
    a.br(IZ, "D_NEXT")
    emit((OLD1, OLD0, NEW0, NEW1), U[12:16])

    a.label("D_NEXT")
    a.iop("pass", PASS, b=LINK, key=1)
    a.dispatch(["D_link_02", "D_link_1", "D_link_02", "D_link_3"])
    a.label("D_link_02")
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)
    a.jmp("D_REC")
    a.label("D_link_1")
    a.xswap(OLD1, NEW0)
    a.jmp("D_REC")
    a.label("D_link_3")
    a.xswap(OLD0, NEW1)
    a.jmp("D_REC")

    a.label("END")
    a.halt()
    return a


def main():
    for out, mask in ((OUT, 0x3F), (OUT + "_test", 0xFFFF)):
        write(program(mask), out)
    return 0


def write(a, OUT):
    os.makedirs(OUT, exist_ok=True)
    halt = a.encode({"seq": HALT})
    words = [halt] * (1 << 11)
    for adr, (f, _) in a.words.items():
        words[adr] = a.encode(f)
    # um0..3.mem and rf.mem for the testbenches, the same as geo_*.mem for the synthesis (next
    # to the Quartus project, where the v60u has its own um*.mem)
    for prefix in ("", "geo_"):
        for lane in range(4):
            with open(os.path.join(OUT, f"{prefix}um{lane}.mem"), "w") as f:
                for v in words:
                    f.write(f"{(v >> (20 * lane)) & 0xfffff:05x}\n")
        with open(os.path.join(OUT, f"{prefix}rf.mem"), "w") as f:
            for v in a.rf:
                f.write(f"{v:08x}\n")
    # the whole 80-bit word a line: the ROM two engines share (rtl/g3d/g3d_geo.sv)
    with open(os.path.join(OUT, "geo_um.mem"), "w") as f:
        f.writelines(f"{v:020x}\n" for v in words)
    # float(k) / 255 for the list walker's light parameters (geo_ref.light_param)
    from geo_ref import bits, fdiv
    with open(os.path.join(OUT, "g3d_div255.mem"), "w") as f:
        f.writelines(f"{bits(fdiv(float(k), 255.0)):08x}\n" for k in range(256))
    names = {}
    for name, adr in a.labels.items():
        names.setdefault(adr, []).append(name)
    with open(os.path.join(OUT, "listing.txt"), "w") as f:
        for adr in sorted(a.words):
            for name in names.get(adr, []):
                f.write(f"{name}:\n")
            f.write(f"  {adr:03x}  {words[adr]:020x}  {a.words[adr][1]}\n")
        f.write("\nregister file:\n")
        for name, adr in a.slots.items():
            f.write(f"  {adr:03x}  {name}\n")
    print(f"{len(a.words)} microwords ({a.nops} of them waiting), {len(a.slots)} register file words, {OUT}")


if __name__ == "__main__":
    sys.exit(main())
