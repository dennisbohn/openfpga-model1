#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""A random Z80 program for sim/z80u/tb_z80x2.sv (tv80s and z80u side by side).

    tools/z80u_stress.py <instructions> <seed> <out.bin> [nohalt]

The image is 64 KB: 0000-7FFF is the program (read-only in the bench), 8000-FFFF is RAM with
random contents. Nothing checks itself: the bench compares the two CPUs' pins. The program is
built so that it cannot run away, because a CPU that executes data would meet the few opcodes
z80u does not build (DD CB d with a register operand):
  - memory is written through pointers that were loaded just before, into 8100-EEFF;
  - the stack is at F000-FFFF and SP is reloaded often; subroutines keep it balanced;
  - jumps go forward to labels, loops are DJNZ loops with a body that leaves B alone;
  - interrupt handlers sit at the RST addresses (IM 0 with an RST on the bus, IM 1) and at 7F7F
    (IM 2: the vector page 0100-0200 is all 7F, I is 1).
Every instruction group is drawn, with all prefixes, the undocumented forms tv80 runs (IXH/IXL,
SLL, ED copies, ED opcodes without a meaning, prefixes in front of anything) included.
"""
import random
import sys

n_ins = int(sys.argv[1])
seed = int(sys.argv[2])
out = sys.argv[3]
nohalt = len(sys.argv) > 4 and sys.argv[4] == "nohalt"
R = random.Random(seed)

mem = bytearray(65536)
for i in range(0x8000, 0x10000):
    mem[i] = R.randrange(256)

pc = 0
fix = []          # (address of the operand, 'abs' | 'rel', label)
labels = {}
nlab = 0


def emit(*bs):
    global pc
    for b in bs:
        mem[pc] = b & 255
        pc += 1


def newlab():
    global nlab
    nlab += 1
    return "L%d" % nlab


def here(l):
    labels[l] = pc


def ref_abs(l):
    fix.append((pc, "abs", l))
    emit(0, 0)


def ref_rel(l):
    fix.append((pc, "rel", l))
    emit(0)


def w16(v):
    emit(v & 255, v >> 8)


def data_addr():
    return R.randrange(0x8100, 0xEF00)


def xyp():
    return R.choice([0xDD, 0xFD])


def maybe_xy():
    """Now and then a DD/FD in front of an instruction that does not need one."""
    r = R.random()
    if r < 0.06:
        emit(xyp())
    elif r < 0.07:
        emit(xyp(), xyp())


# ------------------------------------------------------------------ pieces
def simple(nob=False):
    """One instruction without memory access, stack or jumps. nob: leaves B and BC alone."""
    k = R.randrange(22)
    regs = [1, 2, 3, 4, 5, 7] if nob else [0, 1, 2, 3, 4, 5, 7]
    if k == 0:                                   # LD r,r'
        maybe_xy()
        emit(0x40 | R.choice(regs) << 3 | R.choice([0, 1, 2, 3, 4, 5, 7]))
    elif k == 1:                                 # ALU A,r
        maybe_xy()
        emit(0x80 | R.randrange(8) << 3 | R.choice([0, 1, 2, 3, 4, 5, 7]))
    elif k == 2:                                 # INC/DEC r
        maybe_xy()
        emit(0x04 | R.choice(regs) << 3 | R.randrange(2))
    elif k == 3:                                 # ALU A,n
        maybe_xy()
        emit(0xC6 | R.randrange(8) << 3, R.randrange(256))
    elif k == 4:                                 # LD r,n
        maybe_xy()
        emit(0x06 | R.choice(regs) << 3, R.randrange(256))
    elif k == 5:                                 # RLCA RRCA RLA RRA DAA CPL SCF CCF
        maybe_xy()
        emit(0x07 | R.randrange(8) << 3)
    elif k == 6:                                 # NEG and its copies
        emit(0xED, 0x44 | R.randrange(8) << 3)
    elif k in (7, 8):                            # CB on a register
        x = R.randrange(4)
        r = R.choice(regs if x != 1 else [0, 1, 2, 3, 4, 5, 7])
        emit(0xCB, x << 6 | R.randrange(8) << 3 | r)
    elif k == 9:
        emit(R.choice([0x08, 0xEB, 0x00]) if nob else R.choice([0x08, 0xD9, 0xEB, 0x00]))
    elif k == 10:                                # LD rp,nn
        p = R.choice([1, 2] if nob else [0, 1, 2])
        maybe_xy()
        emit(0x01 | p << 4)
        w16(R.randrange(65536))
    elif k == 11:                                # INC/DEC rp
        p = R.choice([1, 2] if nob else [0, 1, 2])
        if p != 1:                               # DD/FD INC/DEC DE: tv80 steps BC instead, z80u DE
            maybe_xy()
        emit(0x03 | p << 4 | R.randrange(2) << 3)
    elif k == 12:                                # ADD HL,rp
        maybe_xy()
        emit(0x09 | R.randrange(4) << 4)
    elif k == 13:                                # ADC/SBC HL,rp
        emit(0xED, 0x42 | R.randrange(4) << 4 | R.randrange(2) << 3)
    elif k == 14:                                # LD A,I  LD A,R  LD R,A
        emit(0xED, R.choice([0x57, 0x5F, 0x4F]))
    elif k == 15:                                # ED without a meaning
        op = R.choice(list(range(0x00, 0x40)) + list(range(0x80, 0xA0)) + list(range(0xC0, 0x100)) +
                      [0xA4, 0xA5, 0xA6, 0xA7, 0xAC, 0xAD, 0xAE, 0xAF, 0xB4, 0xB5, 0xB6, 0xB7,
                       0xBC, 0xBD, 0xBE, 0xBF, 0x7E, 0x7F])
        emit(0xED, op)
    elif k == 16:                                # IX/IY halves, 16-bit IX/IY
        c = R.randrange(6)
        if c == 0:
            emit(xyp(), 0x40 | R.choice([1, 2, 3, 4, 5, 7]) << 3 | R.choice([4, 5]))
        elif c == 1:
            emit(xyp(), 0x40 | R.choice([4, 5]) << 3 | R.choice([0, 1, 2, 3, 4, 5, 7]))
        elif c == 2:
            emit(xyp(), 0x80 | R.randrange(8) << 3 | R.choice([4, 5]))
        elif c == 3:
            emit(xyp(), 0x04 | R.choice([4, 5]) << 3 | R.randrange(2))
        elif c == 4:
            emit(xyp(), 0x06 | R.choice([4, 5]) << 3, R.randrange(256))
        else:
            emit(xyp(), R.choice([0x09, 0x19, 0x29, 0x39, 0x23, 0x2B]))
    elif k == 17:                                # IN A,(n)  OUT (n),A
        maybe_xy()
        emit(R.choice([0xDB, 0xD3]), R.randrange(256))
    elif k == 18:                                # IN r,(C)  OUT (C),r  and the forms with 6
        y = R.choice(regs + [6]) if R.randrange(2) else R.randrange(8)
        z = R.randrange(2)
        if nob and z == 0 and y == 0:
            y = 7
        emit(0xED, 0x40 | y << 3 | z)
    elif k == 19:                                # LD (nn),A  LD A,(nn)
        maybe_xy()
        emit(R.choice([0x32, 0x3A]))
        w16(data_addr())
    elif k == 20:                                # LD (nn),rp  LD rp,(nn), both encodings
        c = R.randrange(4)
        p = R.choice([1, 2] if nob else [0, 1, 2])
        if c == 0:
            maybe_xy()
            emit(R.choice([0x22, 0x2A]))
        elif c == 1:
            emit(0xED, 0x43 | p << 4)
        elif c == 2:
            emit(0xED, 0x4B | p << 4)
        else:
            emit(0xED, 0x73)                     # LD (nn),SP
        w16(data_addr())
    else:
        emit(R.choice([0xF3, 0xFB, 0xFB]))       # DI, EI


def memop():
    """An instruction with a memory operand, its pointer loaded first."""
    k = R.randrange(14)
    if k < 6:                                    # (HL) or (IX+d)
        xy = R.randrange(3) == 0
        if xy:
            px = xyp()
            emit(px, 0x21)
            w16(data_addr())
        else:
            emit(0x21)
            w16(data_addr())
        d = R.randrange(256)
        c = R.randrange(9)

        def op(*bs):
            if xy:
                emit(px, bs[0], d, *bs[1:])
            else:
                emit(*bs)
        if c == 0:
            op(0x46 | R.randrange(8) << 3 & 0x38 if True else 0)
            if mem[pc - (2 if xy else 1)] == 0x76:      # never HALT by accident
                mem[pc - (2 if xy else 1)] = 0x7E
        elif c == 1:
            op(0x70 | R.choice([0, 1, 2, 3, 4, 5, 7]))
        elif c == 2:
            op(0x36, R.randrange(256))
        elif c == 3:
            op(0x86 | R.randrange(8) << 3)
        elif c == 4:
            op(0x34 | R.randrange(2))
        elif c in (5, 6, 7):                     # CB on memory
            b = R.randrange(4) << 6 | R.randrange(8) << 3 | 6
            if xy:
                emit(px, 0xCB, d, b)
            else:
                emit(0xCB, b)
        else:
            if xy:                               # RRD, RLD (always through HL)
                emit(0x21)
                w16(data_addr())
            emit(0xED, R.choice([0x67, 0x6F]))
    elif k < 8:                                  # (BC), (DE)
        p = R.randrange(2)
        emit(0x01 | p << 4)
        w16(data_addr())
        emit(0x02 | p << 4 | R.randrange(2) << 3)
    elif k < 11:                                 # block transfers and searches
        emit(0x21)
        w16(data_addr())
        emit(0x11)
        w16(data_addr())
        emit(0x01)
        w16(R.randrange(1, 9) if R.randrange(8) else R.choice([0, 1, 300]))
        emit(0xED, 0xA0 | R.randrange(4) << 3 | R.randrange(2))
    else:                                        # block I/O
        emit(0x21)
        w16(data_addr())
        emit(0x06, R.randrange(1, 6) if R.randrange(8) else 0)
        emit(0x0E, R.randrange(256))
        emit(0xED, 0xA2 | R.randrange(4) << 3 | R.randrange(2))


def stackop():
    k = R.randrange(4)
    if k == 0:                                   # push, exchange with the top, pop
        if R.randrange(3) == 0:
            emit(xyp())
        emit(0xC5 | R.randrange(4) << 4)
        if R.randrange(3) == 0:
            emit(xyp())
        emit(0xE3)
        if R.randrange(3) == 0:
            emit(xyp())
        emit(0xC1 | R.randrange(4) << 4)
    elif k == 1:
        a = R.randrange(4)
        emit(0xC5 | a << 4)
        simple()
        emit(0xC1 | R.randrange(4) << 4)
    elif k == 2:                                 # everything onto the bus
        for b in (0xF5, 0xC5, 0xD5, 0xE5):
            emit(b)
        emit(0xDD, 0xE5, 0xFD, 0xE5)
        emit(0xFD, 0xE1, 0xDD, 0xE1)
        for b in (0xE1, 0xD1, 0xC1, 0xF1):
            emit(b)
    else:
        emit(0xF5)
        emit(0xF1)


def toplevel_only():
    k = R.randrange(8)
    if k == 0:                                   # SP through HL/IX/IY
        if R.randrange(2):
            emit(0x21)
            w16(R.randrange(0xF800, 0xFFF0))
            emit(0xF9)
        else:
            p = xyp()
            emit(p, 0x21)
            w16(R.randrange(0xF800, 0xFFF0))
            emit(p, 0xF9)
    elif k == 1:
        emit(R.choice([0x33, 0x3B]))             # INC SP, DEC SP
    elif k == 2:
        emit(0xC5 | R.randrange(4) << 4)         # a lone push or pop
    elif k == 3:
        emit(0xC1 | R.randrange(4) << 4)
    elif k == 4:
        emit(0x31)                               # LD SP,nn
        w16(R.randrange(0xF800, 0xFFF0))
    elif k == 5:                                 # LD SP,(nn) and back to a safe value
        emit(0xED, 0x7B)
        w16(data_addr())
        emit(0x31)
        w16(R.randrange(0xF800, 0xFFF0))
    elif k == 6:
        emit(0xED, R.choice([0x46, 0x56, 0x4E, 0x66, 0x6E, 0x76]))   # IM 0, IM 1
    else:
        emit(0x3E, 0x01, 0xED, 0x47, 0xED, R.choice([0x5E, 0x5E, 0x77]))   # I = 1, IM 2


def flow(subs):
    k = R.randrange(12)
    if k < 3:                                    # JP / JP cc forward
        l = newlab()
        emit(0xC3 if R.randrange(3) == 0 else 0xC2 | R.randrange(8) << 3)
        ref_abs(l)
        for _ in range(R.randrange(3)):
            simple()
        here(l)
    elif k < 6:                                  # JR / JR cc forward
        l = newlab()
        emit(0x18 if R.randrange(3) == 0 else 0x20 | R.randrange(4) << 3)
        ref_rel(l)
        for _ in range(R.randrange(3)):
            simple()
        here(l)
    elif k < 8:                                  # a DJNZ loop
        emit(0x06, R.randrange(1, 6) if R.randrange(10) else 0)
        l = newlab()
        here(l)
        for _ in range(R.randrange(1, 3)):
            simple(nob=True)
        emit(0x10)
        ref_rel(l)
    elif k < 10 and subs:                        # CALL / CALL cc
        emit(0xCD if R.randrange(2) else 0xC4 | R.randrange(8) << 3)
        ref_abs(R.choice(subs))
    elif k == 10:                                # RST 08..38
        emit(0xC7 | R.randrange(1, 8) << 3)
    else:                                        # JP (HL) / (IX) / (IY)
        l = newlab()
        p = R.randrange(3)
        if p:
            emit([0, 0xDD, 0xFD][p])
        emit(0x21)
        ref_abs(l)
        if p:
            emit([0, 0xDD, 0xFD][p])
        emit(0xE9)
        simple()
        here(l)


def unit(subs, top):
    r = R.random()
    if r < 0.45:
        simple()
    elif r < 0.70:
        memop()
    elif r < 0.80:
        stackop()
    elif r < 0.93:
        flow(subs)
    elif top:
        if r < 0.985 or nohalt:
            toplevel_only()
        else:
            emit(0xFB, 0x76)                     # EI, HALT
    else:
        simple()


# ------------------------------------------------------------------ layout
# interrupt handlers at the RST addresses: at most 8 bytes each
for v in range(1, 8):
    pc = v * 8
    c = R.randrange(4)
    if c == 0:
        emit(0xF5, 0x04 | R.choice([0, 1, 2, 3, 7]) << 3 | R.randrange(2), 0xF1, 0xFB, 0xC9)
    elif c == 1:
        emit(0x80 | R.randrange(8) << 3 | R.randrange(6), 0xFB, 0xED, 0x4D)        # RETI
    elif c == 2:
        emit(0x08, 0x3C, 0x08, 0xFB, 0xED, R.choice([0x45, 0x55, 0x5D, 0x65, 0x6D, 0x75, 0x7D]))     # RETN copies
    else:
        emit(0xD9, 0x03, 0xD9, 0xC9)                                                # no EI
for i in range(0x100, 0x201):
    mem[i] = 0x7F
pc = 0x7F7F
emit(0xF5, 0xE5, 0x21)
w16(data_addr())
emit(0x34, 0xE1, 0xF1, 0xFB, 0xED, 0x4D)

# subroutines
subs = []
pc = 0x7000
for s in range(14):
    l = "SUB%d" % s
    here(l)
    for _ in range(R.randrange(2, 9)):
        unit(subs[:], False)
        if R.randrange(6) == 0:
            emit(0xC0 | R.randrange(8) << 3)     # RET cc
    c = R.randrange(8)
    if c == 0:
        emit(0xE1, 0xE9)                         # POP HL, JP (HL)
    elif c == 1:
        emit(0xDD, 0xE1, 0xDD, 0xE9)
    else:
        emit(0xC9)
    subs.append(l)
    assert pc < 0x7F00

# the program
pc = 0
emit(0xC3, 0x00, 0x02)
pc = 0x200
emit(0x31, 0x00, 0xFF)
count = 0
while count < n_ins and pc < 0x6F00:
    unit(subs, True)
    count += 1
    if count % 40 == 0:
        emit(0x31)
        w16(R.randrange(0xF800, 0xFFF0))
    if count % 25 == 0:
        emit(0xFB)
l = newlab()
here(l)
emit(0xFB, 0x00, 0x18)
ref_rel(l)

for adr, kind, l in fix:
    t = labels[l]
    if kind == "abs":
        mem[adr] = t & 255
        mem[adr + 1] = t >> 8
    else:
        d = t - (adr + 1)
        assert -128 <= d <= 127, (l, d)
        mem[adr] = d & 255

with open(out, "wb") as f:
    f.write(mem)
print("%d units, program ends at %04x" % (count, pc))
