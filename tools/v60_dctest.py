#!/usr/bin/env python3
"""A test program for the V60's decimal instructions (ADDDC, SUBDC, SUBRDC), run in MAME and in
v60u's lockstep test bench, because the games reach them only late (Star Wars at frame 7,840).

    tools/v60_dctest.py lua         writes build/dctest/patch.lua (puts the program into MAME's
                                    ROM region before the V60's first instruction)
    tools/v60_dctest.py region DIR  puts the same program into DIR/region.bin (the test bench's)

The program replaces Star Wars' reset code at 0FFF00 with a jump to 0E0000 (a copy of the boot
ROM there), and runs 1,500 random cases: two bytes (also with digits above 9), the carry and the
zero flag set beforehand by a compare, register or memory destinations; memory results are read
back into a register, so the test bench's register checksum sees them. Then it stops (br to
itself). Run:
    python tools/v60_dctest.py lua
    GAME=swa REF_FRAMES=3 sh tools/mame_run.sh build/dctest/run.lua -debug -debugger none
    GAME=swa REFNAME=v60ref_dctest python tools/v60_ref_prep.py
    python tools/v60_dctest.py region build/v60ref_dctest
    REFDIR=build/v60ref_dctest sh tools/sim_v60sys.sh +ref=build/v60ref_dctest
"""
import os
import random
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "dctest")
ORG = 0x0E0000
ENTRY = 0x0FFF00


def program():
    random.seed(1994)
    code = bytearray()

    def mov_imm(v, n):                    # mov.w #v, Rn
        code.extend([0x2D, 0x20 | n, 0xF4] + list(struct.pack("<I", v & 0xffffffff)))

    def cmp_rr(a, b):                     # cmp.w Ra, Rb
        code.extend([0xBC, 0x60 | b, 0x60 | a])

    for k in range(1500):
        a = random.choice([random.randrange(256), random.randrange(10) << 4 | random.randrange(10)])
        b = random.choice([random.randrange(256), random.randrange(10) << 4 | random.randrange(10)])
        mov_imm(a, 1)
        mov_imm(b, 2)
        if random.random() < 0.7:         # set CY and Z on purpose (else the last result's stay)
            x, y = random.choice([(0, 0), (0, 1), (1, 0), (5, 5)])
            mov_imm(x, 3)
            mov_imm(y, 4)
            cmp_rr(3, 4)
        sub = random.choice([0, 1, 2])
        if random.random() < 0.5:         # Rn destination
            code.extend([0x59, 0x60 | sub, 0x61, 0x62, random.choice([0, 0, 0x55])])
        else:                             # [R7]: write the byte, operate, read it back into R5
            mov_imm(0x500000 + (k & 0xff), 7)
            code.extend([0x09, 0x02, 0x67])                       # mov.b R2, [R7]
            code.extend([0x59, 0x40 | sub, 0x61, 0x67, 0x00])     # ...dc R1, [R7]
            code.extend([0x0D, 0x25, 0x67])                       # movz.bw [R7], R5
    code.extend([0x7A, 0x00, 0x00])                               # br itself
    return bytes(code)


def patch():
    """(address, bytes): the program, and the reset code's jump to it"""
    prog = program()
    return [(ORG, prog), (ENTRY, bytes([0xD6, 0xF3]) + struct.pack("<I", ORG))]   # jmp ORG


def main():
    if sys.argv[1] == "lua":
        os.makedirs(OUT, exist_ok=True)
        lines = ['local r = manager.machine.memory.regions[":maincpu"]']
        for a, data in patch():
            lines.append(f'local d = "{data.hex()}"')
            lines.append(f"for i = 0, {len(data) - 1} do r:write_u8({a:#x} + i, tonumber(d:sub(2 * i + 1, 2 * i + 2), 16)) end")
        open(os.path.join(OUT, "patch.lua"), "w").write("\n".join(lines) + "\n")
        open(os.path.join(OUT, "run.lua"), "w").write(
            'dofile("' + os.path.join(OUT, "patch.lua").replace("\\", "/") + '")\n'
            'dofile("' + os.path.join(ROOT, "tools", "mame", "v60_ref.lua").replace("\\", "/") + '")\n')
        print(os.path.join(OUT, "run.lua"), sum(len(d) for _, d in patch()), "bytes")
    elif sys.argv[1] == "region":
        p = os.path.join(sys.argv[2], "region.bin")
        r = bytearray(open(p, "rb").read())
        for a, data in patch():
            r[a:a + len(data)] = data
        open(p, "wb").write(r)
        print("patched", p)


if __name__ == "__main__":
    main()
