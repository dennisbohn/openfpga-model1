#!/usr/bin/env python3
"""Make the ROM images the Model 1 core loads (<game>.bin) from your own MAME sets.

    python build_roms.py FOLDER                 FOLDER = Assets/segamodel1/common on the Pocket's SD card (or a copy):
                                                the game descriptions (*.m1g, they come with the core) and your
                                                MAME zips lie there; the images are written there too
    python build_roms.py FOLDER more.zip dir/   more places to look for ROM files (zips or unpacked sets)
    python build_roms.py FOLDER --out DIR       write the images somewhere else
    python build_roms.py FOLDER --game vr       only this game (the description's file name without .m1g)
    python build_roms.py FOLDER --force         replace images that are there and differ
    python build_roms.py FOLDER --saves DIR     where the games' empty save files are made (see below)

A ROM file is found by its CRC-32, whatever it is called and in whichever zip it lies (merged, split and
non-merged sets all work; the I/O board's and other shared files may come from zips of their own, such as
model1io.zip). Nothing is written for a game unless every file it needs was found. The zips are not changed and
are not needed afterwards: the core reads only the .bin.

Each game whose image is there also gets its empty save files (all FF), where there are none yet: the Pocket
saves only into files that exist. They go to Saves/segamodel1/common on the same card when FOLDER is a card's
Assets/segamodel1/common, else to --saves DIR (without it none are made). An existing save is never touched.

Python 3.8 or newer, nothing else. Exit status: 0 all images written or already there, 1 something is missing.

The image is the core's memory from 0 to 2BF_FFFF as it must be when the game starts (rtl/m1/m1_sys.sv's
layout); the description says which file goes where and how its bytes are spread (tools/gamefile.py).
"""
import os
import struct
import sys
import zipfile
import zlib

SIZE = 0x2C00000
F_OPT, F_ZERO, F_FF = 1, 2, 4


def read_desc(path):
    """(entries, names {crc: name}, title) of a .m1g"""
    m = open(path, "rb").read()
    if m[:4] != b"M1G2":
        raise ValueError("not a game description")
    n = struct.unpack_from("<I", m, 4)[0]
    ent = [struct.unpack_from("<8I", m, 12 + 32 * k) for k in range(n)]
    names, title = {}, os.path.splitext(os.path.basename(path))[0]
    alts = names.setdefault("alt", {})          # {crc: [other CRCs taken as the same file]}
    saves = names.setdefault("saves", [])       # [(file name, size)]: the game's save files
    p = m.find(b"\nM1GN\n")
    if p >= 0:
        for line in m[p + 6:].decode("utf-8", "replace").split("\n"):
            if line.startswith("game="):
                title = line[5:]
            elif line.startswith("savefile="):         # "savefile=<size> <name>": a plain name, at most 1 MB
                size, _, name = line[9:].partition(" ")
                plain = name and not any(c in name for c in "/\\:") and not name.startswith(".")
                if size.isdigit() and 0 < int(size) <= 1 << 20 and plain:
                    saves.append((name, int(size)))
            elif line.startswith("alt ") and len(line) == 21:
                alts.setdefault(int(line[4:12], 16), []).append(int(line[13:21], 16))
            elif len(line) > 9 and line[8] == " ":
                names[int(line[:8], 16)] = line[9:]
    return m, ent, names, title


def spread(img, dest, mode, data):
    u, s = mode & 3, mode >> 2 & 3
    if u == s:
        img[dest:dest + len(data)] = data
        return
    unit = 1 << u
    for b in range(unit):
        img[dest + b:dest + b + (len(data) >> u << s):1 << s] = data[b::unit]


class Sources:
    """every file of the given zips and folders, by CRC-32; a zip's file is unpacked only when asked for"""

    def __init__(self, places):
        self.where = {}
        for p in places:
            if os.path.isdir(p):
                for name in sorted(os.listdir(p)):
                    f = os.path.join(p, name)
                    if name.lower().endswith(".zip"):
                        self.add_zip(f)
                    elif os.path.isfile(f) and os.path.getsize(f) <= 0x1000000 and not name.lower().endswith(
                            (".bin.tmp", ".m1g", ".json")):
                        self.loose = getattr(self, "loose", [])
                        self.loose.append(f)
            elif p.lower().endswith(".zip"):
                self.add_zip(p)
        self.loose_done = False

    def add_zip(self, path):
        try:
            with zipfile.ZipFile(path) as z:
                for i in z.infolist():
                    if not i.is_dir():
                        self.where.setdefault(i.CRC, (path, i.filename))
        except (zipfile.BadZipFile, OSError) as e:
            print(f"  (cannot read {os.path.basename(path)}: {e})")

    def get(self, crc):
        w = self.where.get(crc)
        if w is None and not self.loose_done:       # loose files: their CRC only when a zip did not have the file
            self.loose_done = True
            for f in getattr(self, "loose", []):
                with open(f, "rb") as o:
                    self.where.setdefault(zlib.crc32(o.read()), (None, f))
            w = self.where.get(crc)
        if w is None:
            return None
        if w[0] is None:
            return open(w[1], "rb").read()
        with zipfile.ZipFile(w[0]) as z:
            return z.read(w[1])                     # (zipfile checks the CRC)


def build(desc_path, src):
    m1g, ent, names, title = read_desc(desc_path)
    img = bytearray(b"\xff" * SIZE)
    missing = []
    for crc, dest, mode, off, length, slot, flags, _ in ent:
        if flags & (F_ZERO | F_FF):
            data = (b"\xff" if flags & F_FF else b"\0") * length
        else:
            data = src.get(crc)
            for other in names.get("alt", {}).get(crc, []):
                if data is None:
                    data = src.get(other)
            if data is None:
                if not flags & F_OPT:
                    missing.append(crc)
                continue
            data = data[off:off + length] if length else data[off:]
        u, s = mode & 3, mode >> 2 & 3
        if data and dest + ((len(data) >> u) - 1 << s) + (1 << u) > SIZE:
            raise ValueError(f"{title}: the file {names.get(crc, crc)} at {dest:x} ({len(data)} bytes, layout {mode:x}) reaches beyond the image")
        spread(img, dest, mode, data)
    return title, img, [(c, names.get(c, "?")) for c in missing]


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(__doc__)
        return 2
    opt = {}
    for o in ("--out", "--game", "--saves"):
        if o in args:
            k = args.index(o)
            opt[o] = args[k + 1]
            del args[k:k + 2]
    force = "--force" in args
    args = [a for a in args if a != "--force"]
    folder = args[0]
    out = opt.get("--out", folder)
    # the saves: next to a card's Assets/segamodel1/common, or --saves
    here = os.path.normpath(os.path.abspath(folder))
    parts = here.replace("\\", "/").split("/")
    card = os.path.dirname(os.path.dirname(os.path.dirname(here)))       # (on Windows "I:\" for I:\Assets\model1\common)
    on_card = [x.lower() for x in parts[-3:]] == ["assets", "segamodel1", "common"]
    saves_dir = opt.get("--saves") or (os.path.join(card, "Saves", "segamodel1", "common") if on_card else None)
    descs = sorted(f for f in os.listdir(folder) if f.lower().endswith(".m1g"))
    if "--game" in opt:
        descs = [f for f in descs if os.path.splitext(f)[0] == opt["--game"]]
    if not descs:
        print(f"no game descriptions (*.m1g) in {folder}: they come with the core, in Assets/segamodel1/common")
        return 1
    src = Sources(args)
    bad = 0
    for f in descs:
        game = os.path.splitext(f)[0]
        try:
            title, img, missing = build(os.path.join(folder, f), src)
        except ValueError as e:
            print(f"{game}: {e}")
            bad += 1
            continue
        if missing:
            print(f"{title}: NOT built, {len(missing)} ROM file(s) not found:")
            for crc, name in missing:
                print(f"    {name}  (CRC {crc:08x})")
            bad += 1
            continue
        path = os.path.join(out, game + ".bin")
        if os.path.exists(path) and open(path, "rb").read() == img:
            print(f"{title}: {game}.bin is already there and right")
        elif os.path.exists(path) and not force:
            print(f"{title}: {game}.bin is there but differs - not replaced (use --force)")
            bad += 1
        else:
            os.makedirs(out, exist_ok=True)
            with open(path + ".tmp", "wb") as o:
                o.write(img)
            os.replace(path + ".tmp", path)
            print(f"{title}: {game}.bin written ({len(img) >> 20} MB, CRC {zlib.crc32(img):08x})")
        # (whichever image is kept, the game can be played: it needs its save files)
        if saves_dir:
            made = []
            for name, size in read_desc(os.path.join(folder, f))[2]["saves"]:
                sp = os.path.join(saves_dir, name)
                if not os.path.exists(sp):
                    os.makedirs(saves_dir, exist_ok=True)
                    with open(sp + ".tmp", "wb") as o:
                        o.write(b"\xff" * size)
                    os.replace(sp + ".tmp", sp)
                    made.append(name)
            if made:
                print(f"{title}: empty save files made: {', '.join(made)}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
