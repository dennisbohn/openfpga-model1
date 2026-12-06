#!/usr/bin/env python3
"""Build the memory image of the core (what the Pocket loads into its SDRAM, and what the
system testbench starts from) out of the MAME ROM set, by default the unpacked mame/roms/vr
(tools/romset.py; a .zip or .7z works too).

    tools/make_image.py [set [set with the EEPROM and the TGP program]]    writes build/image/vr.img

Layout, byte addresses (see rtl/m1/m1_sys.sv):
    000_0000 - 0FF_FFFF   the V60's address space as MAME's "maincpu" region has it: the
                          program at 200000, the boot ROMs at FC0000 and FE0000; the RAMs in
                          between start as zeros, the backup RAM (400000) as FF like a board
                          that has lost it
    100_0000 - 13F_FFFF   the banked data ROMs
    140_0000 - 140_3FFF   the I/O board's firmware (epr-14869.25, its first 16 KB)
    140_4000 - 140_407F   the I/O board's EEPROM (93c45.bin, 64 words, low byte first)
    140_6000 - 140_60FF   not in the image: the Pocket loads the input helper's table there from its
                          own file (vr_input.bin, tools/inlayer.py, core/data.json)
    141_0000 - 141_1FFF   the coprocessor's program (315-5573.bin, 2048 words)
    144_0000 - 147_FFFF   the coprocessor's math tables (opr14742/14743, 65536 words)
    160_0000 - 17F_FFFF   the coprocessor's data ROM (mpr-14898 .. 14901, 524288 words)
    142_0000 - 143_FFFF   the sound board's 68000 program (epr-14870a.7, as the file has it)
    180_0000 - 19F_FFFF   the first MultiPCM's samples (mpr-14873.32)
    1A0_0000 - 1BF_FFFF   the second MultiPCM's samples (mpr-14876.4)
    1C0_0000 - 2BF_FFFF   the polygon ROM (mpr-14890 .. 14897, 4 M words as tools/geo_ref.py
                          reads them); the Pocket puts it into PSRAM 0
The I/O board's firmware (epr-14869.25) is a ROM of MAME's model1io device; the unpacked set has it.
"""
import os
import subprocess
import sys
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from v60_ref_prep import region  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "image")
SIZE = 0x2c00000
RAMS = ((0x500000, 0x40000), (0x600000, 0x20000), (0x700000, 0x10000), (0x780000, 0x80000),
        (0x900000, 0x4000), (0x910000, 0xc000))


def from_7z(archive, name):
    """a file of a 7z archive; Windows' own tar reads the format"""
    tar = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "tar.exe")
    names = subprocess.run([tar, "-tf", archive], capture_output=True, text=True, check=True).stdout.split("\n")
    path = next(n.strip() for n in names if n.strip().lower().endswith(name))
    return subprocess.run([tar, "-xOf", archive, path], capture_output=True, check=True).stdout


def main():
    zpath = sys.argv[1] if len(sys.argv) > 1 else romset.DEFAULT
    spath = sys.argv[2] if len(sys.argv) > 2 else zpath
    img = bytearray(b"\xff" * SIZE)
    r = region(zpath)
    img[0:0x1400000] = r[0:0x1400000]
    for start, size in RAMS:
        img[start:start + size] = bytes(size)
    z = romset.open_set(zpath)
    names = {n.lower(): n for n in z.namelist()}
    fw = z.read(names["epr-14869.25"])
    img[0x1400000:0x1404000] = fw[0:0x4000]
    s7 = romset.open_set(spath)
    ee = s7.read("93c45.bin")
    assert len(ee) == 0x80, len(ee)
    img[0x1404000:0x1404080] = ee
    prog = s7.read("315-5573.bin")
    assert len(prog) == 0x2000, len(prog)
    img[0x1410000:0x1412000] = prog
    for k, name in enumerate(("opr14742.bin", "opr14743.bin")):          # 16-bit halves of each word
        d = z.read(names[name])
        for b in range(2):
            img[0x1440000 + 2 * k + b:0x1480000:4] = d[b::2]
    for k, name in enumerate(("mpr-14898.39", "mpr-14899.40", "mpr-14900.41", "mpr-14901.42")):
        img[0x1600000 + k:0x1800000:4] = z.read(names[name])             # one byte of each word
    for base, name in ((0x1420000, "epr-14870a.7"), (0x1800000, "mpr-14873.32"), (0x1a00000, "mpr-14876.4")):
        d = z.read(names[name])
        img[base:base + len(d)] = d
    from geo_ref import PolyRom
    import struct
    rom = PolyRom(zpath)
    img[0x1c00000:0x2c00000] = struct.pack(f"<{len(rom.w)}I", *rom.w)
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "vr.img"), "wb") as f:
        f.write(img)
    print(f"{len(img)} bytes, {os.path.join(OUT, 'vr.img')}")


if __name__ == "__main__":
    main()
