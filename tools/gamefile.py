#!/usr/bin/env python3
"""The game description: which file of a ROM set goes where in the core's memory, and the game's configuration.
tools/build_roms.py (and the plugin) make the game's memory image from it; the core takes the configuration word.
(Until 2026-11-28 a loader in the core read the set's files itself: "the loader" below is that model, which the
image tools follow.)

    tools/gamefile.py vr                 games/vr/roms.json -> build/image/vr.m1g and the instance
                                         JSON "build/image/<game's name>.json"
    tools/gamefile.py vf --image SET     also write build/image/vf.img: the memory as the loader leaves it
    tools/gamefile.py vr --init DIR      write games/vr/roms.json's CRCs from an unpacked set
    tools/gamefile.py vr --check SET     load SET (a directory, .zip or .7z) the way the loader does
                                         and compare with build/image/vr.img (tools/make_image.py)

games/<game>/roms.json lists the files of the MAME set that the core needs and where each goes
in the core's memory (the layout in rtl/m1/m1_sys.sv's header):
    name     the file's name in the set (for people; the loader finds a file by its CRC-32,
             as MAME does)
    crc      CRC-32 of the file
    to       byte address in the core's memory of the file's first byte
    layout   how the file's bytes are spread: "plain" one after the other, "byte2" every
             second byte (one of two 8-bit ROMs of a 16-bit bus), "byte4" every fourth,
             "half4" two bytes of every four (one of two 16-bit ROMs of a 32-bit bus)
    offset, length   the part of the file to load (default: all of it)
    shared   the data slot of core/data.json through which the file can also come loose from
             Assets/segamodel1/common (files that all Model 1 games share)
    optional true: the game starts without it ("fill" says what is there instead)
    alt      other CRC-32s that are taken as this file too (another dump of the same chip)
    in       the MAME zip the file is in, when not the game's own (model1io: the I/O board) - for messages
and "fills": areas that start with a constant (the RAMs as zeros, as MAME starts them).
(No game is patched: "patches" and "base", the test aids' variants of a game until 2026-12-06, are refused.)
And "config": the game's configuration for the core (rtl/m1/m1_boot.sv's cfg; bit 0: two sound
program ROMs and 4 MB of samples for each MultiPCM; bit 1: the controls are a stick and three buttons; bit 2: flight
controls, a stick, a throttle and three buttons, Star Wars; bit 3: the music board, rtl/dsb/m1_dsb.sv; bit 4: the
second I/O board with Wing War's controls; bit 5: the polygon ROM is 12 MB at most (three pairs, nothing of it from
2800000 on) - the 3D layer then uses the last 4 MB of the PSRAM that holds it, rtl/g3d/g3d_mem.sv).
    tools/gamefile.py <game> --config-bit N     for scripts: exit status 0 when the configuration has bit N

The .m1g file (little-endian words): "M1G2", the number of entries, the configuration, then entries
of eight words:
    0 CRC-32 (0 for a fill)      1 destination byte address
    2 layout: [1:0] log2 of the unit, [3:2] log2 of the step        3 offset in the source
    4 length (0: the whole file)                                    5 the shared file's slot or 0
    6 flags: bit 0 optional, bit 1 fill with zeros, bit 2 fill with FF       7 0
A fill is at most 65536 bytes long (the loader reads it from a block of its own file).
"""
import json
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LAYOUT = {"plain": (2, 2), "byte2": (0, 1), "byte4": (0, 2), "half4": (1, 2)}   # log2 unit, log2 step
FILL_MAX = 0x10000
DESC_SLOT = 5                     # core/data.json: the description itself
F_OPT, F_ZERO, F_FF = 1, 2, 4


def num(v):
    return int(v, 0) if isinstance(v, str) else int(v)


def entries(desc):
    """the .m1g entries as tuples of eight words, fills first (a file may overwrite a fill)"""
    out = []
    for f in desc.get("fills", []):
        a, n = num(f["to"]), num(f["length"])
        flag = F_FF if num(f.get("value", 0)) else F_ZERO
        while n:
            c = min(n, FILL_MAX)
            out.append((0, a, 2 | 2 << 2, 0, c, 0, flag, 0))
            a += c
            n -= c
    for f in desc["files"]:
        u, s = LAYOUT[f.get("layout", "plain")]
        out.append((num(f["crc"]), num(f["to"]), u | s << 2, num(f.get("offset", 0)), num(f.get("length", 0)),
                    num(f.get("shared", 0)), F_OPT if f.get("optional") else 0, 0))
    return out


def pack(desc):
    assert "patches" not in desc and "base" not in desc, "no game is patched (the test aids are gone, 2026-12-06)"
    e = entries(desc)
    blob = b""
    # behind all that, for people and tools (the loader does not read it; tools/build_roms.py names what is
    # missing with it): "M1GN", the game's title and the files' names by CRC
    lf = chr(10)
    # the save files the game needs (names as in its instance JSON below, sizes from core/data.json's slots 1 and 2): the
    # plugin makes them empty where there are none ("savefile=" lines, 2026-12-06: core 1.0.0 needed that; since 1.1.0
    # the core has the Pocket make them, rtl/m1/m1_savesize.sv, and the lines do no harm; the 9th character is no space, so older readers do not take them for file names)
    # (behind the title "image=packed": this core takes the packed form of <game>.bin, tools/build_roms.py's pack; a tool
    # that does not know the line writes the plain form, which it takes too - 2026-12-30)
    slots = {d["id"]: d for d in json.load(open(os.path.join(ROOT, "core", "data.json")))["data"]["data_slots"]}
    saves = "".join(f"savefile={slots[i]['size_maximum']} {desc.get('game', '')}.{slots[i]['extensions'][0]}" + lf
                    for i in (1, 2))
    text = lf + "M1GN" + lf + "game=" + desc.get("game", "") + lf + "image=packed" + lf + saves + "".join(
        f"{num(f['crc']):08x} {f['name']}  (MAME: {f.get('in', desc.get('set', '?'))}.zip)" + lf for f in desc["files"]) + "".join(
        f"alt {num(f['crc']):08x} {num(a):08x}" + lf for f in desc["files"] for a in f.get("alt", []))
    return (b"M1G2" + struct.pack("<II", len(e), num(desc.get("config", 0))) +
            b"".join(struct.pack("<8I", *x) for x in e) + blob + text.encode("utf-8"))


def spread(img, dest, mode, data):
    """what the core does with the bytes of a read (rtl/m1/m1_boot.sv)"""
    u, s = mode & 3, mode >> 2 & 3
    if u == s:
        img[dest:dest + len(data)] = data
        return
    unit = 1 << u
    for b in range(unit):
        img[dest + b:dest + b + (len(data) >> u << s):1 << s] = data[b::unit]


def load(m1g, by_crc, shared, size):
    """the loader's work: m1g the description's bytes, by_crc {crc: data} the ZIP's files,
    shared {slot: data} the loose files. Returns the memory and the list of what is missing."""
    img = bytearray(b"\xff" * size)
    touched = []
    missing = []
    assert m1g[:4] == b"M1G2"
    for k in range(struct.unpack_from("<I", m1g, 4)[0]):
        crc, dest, mode, off, length, slot, flags, _ = struct.unpack_from("<8I", m1g, 12 + 32 * k)
        if flags & (F_ZERO | F_FF):
            data = (b"\xff" if flags & F_FF else b"\0") * length
        else:
            data = shared.get(slot) if slot else None
            if data is None:
                data = by_crc.get(crc)
            if data is None:
                if not flags & F_OPT:
                    missing.append(crc)
                continue
            data = data[off:off + length] if length else data[off:]
        spread(img, dest, mode, data)
        u, s = mode & 3, mode >> 2 & 3
        touched.append((dest, dest + (len(data) >> u << s)))
    return img, missing, touched


def main():
    game = sys.argv[1]
    path = os.path.join(ROOT, "games", game, "roms.json")
    desc = json.load(open(path))

    if "--config-bit" in sys.argv:
        sys.exit(0 if num(desc.get("config", 0)) >> int(sys.argv[sys.argv.index("--config-bit") + 1]) & 1 else 1)
    if "--init" in sys.argv:
        z = romset.open_set(sys.argv[sys.argv.index("--init") + 1])
        for f in desc["files"]:
            f["crc"] = f"0x{zlib.crc32(z.read(f['name'])):08x}"
        with open(path, "w") as o:
            json.dump(desc, o, indent=2)
            o.write("\n")
        print(f"CRCs written to {path}")
        return
    m1g = pack(desc)
    os.makedirs(os.path.join(ROOT, "build", "image"), exist_ok=True)
    out = os.path.join(ROOT, "build", "image", f"{game}.m1g")
    with open(out, "wb") as o:
        o.write(m1g)
    print(f"{len(m1g)} bytes, {(len(m1g) - 12) // 32} entries, {out}")
    # the instance JSON the Pocket's file browser shows (Assets/segamodel1/Chainy.Model1/): which
    # files of Assets/segamodel1/common this game's data slots take (core/data.json). The saves are
    # named here too (Saves/segamodel1/common/<name>.eep, .sav): without their names the Pocket never
    # wrote a save of this core back (found 2026-11-22; jotego's arcade cores name them the same way).
    title = desc.get("game", game)
    inst = {"instance": {"magic": "APF_VER_1", "data_path": "",
                         "data_slots": [{"id": 1, "filename": f"{title}.eep"},
                                        {"id": 2, "filename": f"{title}.sav"},
                                        *([{"id": 3, "filename": f"{game}_input.bin"}] if os.path.exists(
                                            os.path.join(ROOT, "games", game, "input_layer.json")) else []),
                                        # the cheats' rules (tools/cheats.py from games/<game>/cheats.xml)
                                        *([{"id": 4, "filename": f"{game}_cheats.bin"}] if os.path.exists(
                                          os.path.join(ROOT, "games", game, "cheats.xml")) else []),
                                        # the test-menu settings' table (tools/settings.py from games/<game>/settings.json)
                                        *([{"id": 6, "filename": f"{desc.get('set', game)}_settings.bin"}] if os.path.exists(
                                          os.path.join(ROOT, "games", desc.get("set", game), "settings.json")) else []),
                                        # the game's files: its finished image (<game>.bin, made by
                                        # tools/build_roms.py; slot 7)
                                        {"id": 7, "filename": f"{game}.bin"},
                                        {"id": 5, "filename": f"{game}.m1g"}]}}
    jpath = os.path.join(ROOT, "build", "image", f"{desc.get('game', game)}.json")
    with open(jpath, "w") as o:
        json.dump(inst, o, indent=4)
        o.write(chr(10))
    print(jpath)
    if "--image" in sys.argv:
        # the memory as the loader leaves it, for the simulations (as tools/make_image.py's vr.img)
        z = romset.open_set(sys.argv[sys.argv.index("--image") + 1])
        by_crc = {}
        for n in z.namelist():
            d = z.read(n)
            by_crc[zlib.crc32(d)] = d
        img, missing, _ = load(m1g, by_crc, {DESC_SLOT: m1g}, 0x2c00000)
        assert not missing, [f"{c:08x}" for c in missing]
        ipath = os.path.join(ROOT, "build", "image", f"{game}.img")
        with open(ipath, "wb") as o:
            o.write(img)
        print(f"{len(img)} bytes, {ipath}")
    if "--check" in sys.argv:
        z = romset.open_set(sys.argv[sys.argv.index("--check") + 1])
        by_crc = {}
        for n in z.namelist():
            d = z.read(n)
            by_crc[zlib.crc32(d)] = d
        ref = open(os.path.join(ROOT, "build", "image", f"{game}.img"), "rb").read()
        img, missing, touched = load(m1g, by_crc, {DESC_SLOT: m1g}, len(ref))
        for crc in missing:
            print(f"missing: {crc:08x}")
        # where the loaded memory differs from the image, as ranges, and whether the loader wrote there
        diff = []
        a = 0
        step = 0x1000
        while a < len(ref):
            if img[a:a + step] != ref[a:a + step]:
                if diff and diff[-1][1] == a:
                    diff[-1][1] = a + step
                else:
                    diff.append([a, a + step])
            a += step
        for lo, hi in diff:
            wrote = any(t0 < hi and t1 > lo for t0, t1 in touched)
            print(f"differs: {lo:07x}-{hi - 1:07x}  ({'written by the loader' if wrote else 'not written'})")
        print("equal to the image" if not diff and not missing else f"{len(diff)} ranges differ")


if __name__ == "__main__":
    main()
