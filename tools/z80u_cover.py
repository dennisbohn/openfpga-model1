#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Which opcodes the side-by-side runs of tv80s and z80u executed.

    tools/z80u_cover.py [files]      default build/sim/z80u/cover_*.txt

tb_z80x2 (+cover=FILE; tools/sim_z80u.sh writes one per seed) lists every {DD/FD in force,
prefix set, opcode} tv80 fetched. This prints how many ran, per group, and which opcodes of the
Z80's instruction set never did.
"""
import glob
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
files = sys.argv[1:] or glob.glob(os.path.join(ROOT, "build", "sim", "z80u", "cover_*.txt"))
seen = set()
for f in files:
    with open(f) as fh:
        for line in fh:
            if line.strip():
                seen.add(int(line, 16))


def key(xy, iset, op):
    return xy << 10 | iset << 8 | op


def ed_defined(op):
    x, y, z = op >> 6, (op >> 3) & 7, op & 7
    if x == 1:
        return op not in (0x7E, 0x7F)          # copies and LD R,A included
    return x == 2 and y >= 4 and z <= 3


def uses_hl(op):
    """Unprefixed opcodes whose meaning changes after DD/FD."""
    x, y, z = op >> 6, (op >> 3) & 7, op & 7
    if op in (0x76, 0xEB):
        return False
    if x == 1:
        return y in (4, 5, 6) or z in (4, 5, 6)
    if x == 2:
        return z in (4, 5, 6)
    if x == 0:
        return op in (0x09, 0x19, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x29, 0x2A, 0x2B, 0x2C,
                      0x2D, 0x2E, 0x34, 0x35, 0x36, 0x39)
    return op in (0xE1, 0xE3, 0xE5, 0xE9, 0xF9, 0xCB)


groups = [
    ("unprefixed", [key(0, 0, op) for op in range(256)]),
    ("CB", [key(0, 1, op) for op in range(256)]),
    ("ED (with a meaning, copies included)", [key(0, 2, op) for op in range(256) if ed_defined(op)]),
    ("DD/FD forms", [key(1, 0, op) for op in range(256) if uses_hl(op)]),
    ("DD/FD CB d on memory", [key(1, 1, op) for op in range(256) if op & 7 == 6]),
]
names = {0: "", 1: "CB ", 2: "ED "}
total = 0
for name, keys in groups:
    hit = [k for k in keys if k in seen]
    miss = [k for k in keys if k not in seen]
    total += len(hit)
    print("%-40s %3d of %3d" % (name, len(hit), len(keys)))
    if miss:
        print("    never run: " + " ".join(("DD/FD " if k >> 10 else "") + names[(k >> 8) & 3] + "%02X" % (k & 255)
                                            for k in miss))
print("%d runs' lists, %d different {prefix state, opcode} in all, %d of the groups above" %
      (len(files), len(seen), total))
