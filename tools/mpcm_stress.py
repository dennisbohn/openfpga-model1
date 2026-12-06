#!/usr/bin/env python3
"""Make a random register-write log for sim/mpcm2/tb_mpcm2.sv (tools/sim_mpcm2.sh +log=...).

    tools/mpcm_stress.py [seconds] [seed] [file]     default 2 s, seed 1, build/sim/mpcm2/stress.txt

The log of the real sound program (sim/m1sys/tb_m1sys.sv writes it) is what the comparison is
judged by; this one is there to reach what a game does rarely or never: writes of one to six
clocks at every distance from each other and from the chips' own steps, a key-on, key-off or new
sample number in the middle of a descriptor fetch, sample numbers whose descriptors are not
descriptors (addresses beyond the ROM, 12-bit samples, loops past the end), holes in the slot
numbering, and changes of the sample bank. Lines: "clock chip addr data bank1 bank2".
"""
import os
import random
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 2.0
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    out = sys.argv[3] if len(sys.argv) > 3 else os.path.join(ROOT, "build", "sim", "mpcm2", "stress.txt")
    rnd = random.Random(seed)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    end = int(seconds * 40e6)
    clk = 2000
    bank = [0, 0]
    lines = []

    def write(chip, addr, data):
        nonlocal clk
        for _ in range(rnd.choice((1, 1, 2, 3, 4, 4, 4, 6))):   # the strobe stands for some clocks
            lines.append("%d %d %d %02x %d %d\n" % (clk, chip, addr, data, bank[0], bank[1]))
            clk += 1
        clk += rnd.choice((0, 1, 1, 2, 3, 5, 8, 13))

    def reg(chip, slot, r, data):
        sel = slot + slot // 7                   # the selector skips every eighth value
        if rnd.random() < 0.01:
            sel = rnd.choice((7, 15, 23, 31))    # a hole: the data write is ignored
        write(chip, 1, sel | (rnd.randrange(8) << 5))
        write(chip, 2, r if rnd.random() > 0.01 else rnd.randrange(256))
        write(chip, 0, data)

    while clk < end:
        chip = rnd.choice((1, 2))
        slot = rnd.randrange(28)
        what = rnd.random()
        if what < 0.30:                          # a note: sample, pitch, level, pan, key-on
            smp = rnd.randrange(80) if rnd.random() < 0.85 else rnd.randrange(512)
            order = [(1, smp & 255), (2, (rnd.randrange(64) << 2) | (smp >> 8)),
                     (3, (rnd.choice((0, 0, 0, 1, 15, 14, 2, 13, rnd.randrange(16))) << 4) | rnd.randrange(16)),
                     (5, rnd.choice((0, 0, 0x10, 0x20, rnd.randrange(256))) | 1),
                     (0, rnd.choice((0, 0, rnd.randrange(16))) << 4)]
            rnd.shuffle(order)
            for r, d in order:
                reg(chip, slot, r, d)
            reg(chip, slot, 4, 0x80)
        elif what < 0.50:
            reg(chip, slot, 4, 0x00)             # key-off
        elif what < 0.60:
            reg(chip, slot, 4, 0x80)             # key-on again, whatever the voice was doing
        elif what < 0.68:
            reg(chip, slot, 1, rnd.randrange(80))    # a new sample while it plays
        elif what < 0.80:
            reg(chip, slot, rnd.choice((2, 3)), rnd.randrange(256))
        elif what < 0.92:
            reg(chip, slot, rnd.choice((0, 5)), rnd.randrange(256))
        elif what < 0.93:
            bank[chip - 1] = rnd.randrange(4)
        else:
            reg(chip, slot, rnd.choice((6, 7, 4, 1)), rnd.randrange(256))
        gap = rnd.random()
        clk += 0 if gap < 0.3 else rnd.randrange(40) if gap < 0.6 else rnd.randrange(3000) if gap < 0.97 \
            else rnd.randrange(200000)
    with open(out, "w", newline="\n") as f:
        f.writelines(lines)
    print(out, len(lines), "lines")


if __name__ == "__main__":
    main()
