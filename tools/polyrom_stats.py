#!/usr/bin/env python3
"""How precise are the floats in the polygon ROM?

    tools/polyrom_stats.py vr.zip

The models are stored as IEEE single floats. If a float needs only a few bits of its 24-bit
mantissa it was a small fixed-point number once, and converting the ROM at load time to
integers with a common scale loses nothing. The words of the ROM are not parsed into models
here (that needs the display lists): every word whose exponent is plausible for a coordinate
or a normal is counted, flag words and stray integers mostly fall outside.
"""
import collections
import struct
import sys
import zipfile
import os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

PAIRS = (("mpr-14890.26", "mpr-14891.27"), ("mpr-14892.28", "mpr-14893.29"),
         ("mpr-14894.30", "mpr-14895.31"), ("mpr-14896.32", "mpr-14879.33"))   # the set names the last one 14879


def main():
    z = romset.open_set(sys.argv[1])
    names = {n.lower(): n for n in z.namelist()}
    sig = collections.Counter()      # significant mantissa bits
    lsb = collections.Counter()      # weight of the lowest set bit, as a power of two
    exps = collections.Counter()
    total = floats = 0
    for lo_name, hi_name in PAIRS:
        if lo_name not in names or hi_name not in names:
            print("missing", lo_name, hi_name)
            continue
        lo = z.read(names[lo_name])
        hi = z.read(names[hi_name])
        for k in range(0, len(lo), 2):
            w = lo[k] | lo[k + 1] << 8 | hi[k] << 16 | hi[k + 1] << 24
            total += 1
            e = (w >> 23) & 0xff
            m = w & 0x7fffff
            if w in (0, 0xffffffff) or not (127 - 16 <= e <= 127 + 20):
                continue
            floats += 1
            mant = m | 0x800000
            tz = (mant & -mant).bit_length() - 1
            sig[24 - tz] += 1
            lsb[e - 127 - 23 + tz] += 1
            exps[e - 127] += 1
    print(f"{total} words, {floats} of them floats with a magnitude between 2^-16 and 2^20")
    acc = 0
    print("significant mantissa bits:")
    for b in range(1, 25):
        acc += sig[b]
        if sig[b]:
            print(f"  {b:2d} bits: {100 * sig[b] / floats:5.1f} %   (up to here {100 * acc / floats:5.1f} %)")
    print("weight of the lowest set bit (2^n):")
    for n, c in sorted(lsb.items()):
        if c * 200 >= floats:
            print(f"  2^{n:<4d} {100 * c / floats:5.1f} %")
    print("magnitude (2^n):")
    for n, c in sorted(exps.items()):
        if c * 100 >= floats:
            print(f"  2^{n:<4d} {100 * c / floats:5.1f} %")


if __name__ == "__main__":
    main()
