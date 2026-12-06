#!/usr/bin/env python3
"""A test program for the V60's ROTC (rotate through the carry), run in MAME and in v60u's lockstep test bench:
the games use few forms of it (Star Wars `rotc #4` to the left, Wing War's memory test `rotc.h #FF` to the right -
at which v60u stopped in its trap until 2026-12-04).

    tools/v60_rotctest.py lua         writes build/rotctest/patch.lua (puts the program into MAME's ROM region
                                      before the V60's first instruction) and run.lua
    tools/v60_rotctest.py region DIR  puts the same program into DIR/region.bin (the test bench's)

As tools/v60_dctest.py: the program replaces Star Wars' reset code at 0FFF00 with a jump to 0E0000 and runs random
cases - the three sizes; counts from as many places to the right as the operand has bits (more is not built: a
whole turn of the ring traps) to 40 to the left, as a constant (long and quick form) or in a register; a register
or a memory word as the operand (format I and II; the memory word is read back into a register so that the test
bench's register checksum sees it); the carry and the zero flag set beforehand by a compare or left from the case
before. The test bench compares the registers and the PSW after every instruction. Run:
    python tools/v60_rotctest.py lua
    GAME=swa REF_FRAMES=4 sh tools/mame_run.sh build/rotctest/run.lua -debug -debugger none
    GAME=swa REFNAME=v60ref_rotctest python tools/v60_ref_prep.py
    python tools/v60_rotctest.py region build/v60ref_rotctest
    REFDIR=build/v60ref_rotctest sh tools/sim_v60sys.sh +ref=build/v60ref_rotctest
"""
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "rotctest")
ORG = 0x0E0000
ENTRY = 0x0FFF00
CASES = 3000
BITS = (8, 16, 32)


def program():
    random.seed(20261204)
    code = bytearray()
    kinds = {}

    def mov_imm(v, n):                    # mov.w #v, Rn
        code.extend([0x2D, 0x20 | n, 0xF4] + list(struct.pack("<I", v & 0xffffffff)))

    def cmp_rr(a, b):                     # cmp.w Ra, Rb
        code.extend([0xBC, 0x60 | b, 0x60 | a])

    for k in range(CASES):
        s = random.randrange(3)
        op = 0x99 + 2 * s                 # rotc.b, rotc.h, rotc.w
        bits = BITS[s]
        r = random.random()
        if r < 0.45:
            c = -random.randint(1, bits)              # to the right, every count that is built
        elif r < 0.55:
            c = random.choice([-1, -1, 1, 0])
        else:
            c = random.randint(0, 40)                 # to the left (and none)
        v = random.choice([random.getrandbits(32), random.getrandbits(32), 0, 0xffffffff, 1 << (bits - 1), 1,
                           random.getrandbits(bits)])
        mov_imm(v, 5)
        if random.random() < 0.7:         # set CY and Z on purpose (else the last case's stay)
            x, y = random.choice([(0, 0), (0, 1), (1, 0), (5, 5)])
            mov_imm(x, 3)
            mov_imm(y, 4)
            cmp_rr(3, 4)
        form = random.randrange(5)
        if form == 0:                     # rotc #c, R5 (a constant in the instruction)
            code.extend([op, 0x25, 0xF4, c & 0xff])
        elif form == 1 and 0 <= c <= 15:  # rotc #c, R5 (the quick form)
            code.extend([op, 0x25, 0xE0 | c])
        elif form == 2 or form == 1:      # rotc R1, R5 (the count in a register, rubbish above its byte)
            mov_imm((random.getrandbits(24) << 8) | (c & 0xff), 1)
            code.extend([op, 0x65, 0x61])
            form = 2
        else:                             # a memory word: written, rotated, read back into R6
            mov_imm(0x500000 + 4 * (k & 0x3f), 7)
            code.extend([0x2D, 0x05, 0x67])                       # mov.w R5, [R7]
            if form == 3:                                         # rotc R1, [R7] (format I)
                mov_imm((random.getrandbits(24) << 8) | (c & 0xff), 1)
                code.extend([op, 0x01, 0x67])
            else:                                                 # rotc #c, [R7] (format II)
                code.extend([op, 0x80, 0xF4, c & 0xff, 0x67])
            code.extend([0x2D, 0x26, 0x67])                       # mov.w [R7], R6
        key = (s, "right" if c < 0 else "left" if c > 0 else "none", form)
        kinds[key] = kinds.get(key, 0) + 1
    code.extend([0x7A, 0x00, 0x00])                               # br itself
    return bytes(code), kinds


def patch():
    """(address, bytes): the program, and the reset code's jump to it"""
    prog, _ = program()
    return [(ORG, prog), (ENTRY, bytes([0xD6, 0xF3]) + struct.pack("<I", ORG))]   # jmp ORG


def main():
    if sys.argv[1] == "lua":
        os.makedirs(OUT, exist_ok=True)
        lines = ['local r = manager.machine.memory.regions[":maincpu"]']
        for a, data in patch():
            lines.append(f'local d = "{data.hex()}"')
            lines.append(f"for i = 0, {len(data) - 1} do r:write_u8({a:#x} + i, tonumber(d:sub(2 * i + 1, 2 * i + 2), 16)) end")
        nl = chr(10)
        open(os.path.join(OUT, "patch.lua"), "w").write(nl.join(lines) + nl)
        open(os.path.join(OUT, "run.lua"), "w").write(
            'dofile("' + os.path.join(OUT, "patch.lua").replace(chr(92), "/") + '")' + nl
            + 'dofile("' + os.path.join(ROOT, "tools", "mame", "v60_ref.lua").replace(chr(92), "/") + '")' + nl)
        _, kinds = program()
        print(os.path.join(OUT, "run.lua"), sum(len(d) for _, d in patch()), "bytes,", CASES, "cases")
        for s in range(3):
            print("  rotc." + "bhw"[s], " ".join("%s/%s:%d" % (d, "IQRMF"[f], n) for (ss, d, f), n in sorted(kinds.items())
                                                 if ss == s))
    elif sys.argv[1] == "region":
        p = os.path.join(sys.argv[2], "region.bin")
        r = bytearray(open(p, "rb").read())
        for a, data in patch():
            r[a:a + len(data)] = data
        open(p, "wb").write(r)
        print("patched", p)


if __name__ == "__main__":
    main()
