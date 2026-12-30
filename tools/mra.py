#!/usr/bin/env python3
"""Write each game's MRA (the MiSTer ROM recipe, XML) from games/<game>/roms.json, for tools that build ROMs from MRAs
(pupdate's Arcade ROM Builder): it makes the same <game>.bin as tools/build_roms.py.

    python tools/mra.py OUTDIR SOURCE...           every game: OUTDIR/<game's name>.mra ("Virtua Racing.mra", the
                                                   instance JSON's name, as the MRA lies next to it in
                                                   Assets/segamodel1/Chainy.Model1)
    python tools/mra.py OUTDIR SOURCE... --game vr only this game
    python tools/mra.py --check MRA MAMEDIR        build the ROM from the MRA as an MRA tool does, from the zips in
                                                   MAMEDIR (a MAME folder: only the zips the MRA names are searched, by
                                                   CRC), and compare it with what tools/build_roms.py makes from them

The finished ones are in mra/ (tools/package.sh puts them into the package): python tools/mra.py mra SOURCE...

SOURCE: zips or folders of ROM files, as for tools/build_roms.py. The MRA needs every file's size (an interleave
lists the bytes of each of its parts, and the gaps are written out), so the files must be at hand.

The recipe is one <rom index="0" slot="7">: data slot 7 of core/data.json, whose file the instance JSON names
(<game>.bin in Assets/segamodel1/common), in the packed form (build_roms.py, pack): the head page as bytes, then the
image's pages that are not empty, in order of their addresses: plain files as <part>, the files spread over every 2nd/4th byte (layouts byte2, byte4, half4) as <interleave> groups,
one group for each stretch in which the same files lie side by side (a lane without a file is filled with what
build_roms.py leaves there), and the rest as runs of one byte (<part repeat="N">FF</part>). A file the game starts
without (optional) is named by CRC only, with its fallback data: an MRA tool takes it when no zip has the file.
"""
import glob
import json
import os
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_roms                               # noqa: E402
import gamefile                                 # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIZE = build_roms.SIZE
F_OPT, F_ZERO, F_FF = gamefile.F_OPT, gamefile.F_ZERO, gamefile.F_FF
ROM_SLOT = 7                                    # core/data.json: the ROM image


def hx(v):
    return f"0x{v:X}"


class Layout:
    """the image as build_roms.py makes it, in byte ranges: background runs (FF, fills) and files"""

    def __init__(self, desc, src):
        self.bg = [(0, SIZE, 0xFF)]             # [(start, end, value)], sorted, covering the image
        self.files = []                         # [dict]: crc, name, step, unit, lane, base, rows, off, optional
        names = {gamefile.num(f["crc"]): f["name"] for f in desc["files"]}
        for crc, dest, mode, off, length, _slot, flags, _ in gamefile.entries(desc):
            u, s = mode & 3, mode >> 2 & 3
            if flags & (F_ZERO | F_FF):
                self.fill(dest, dest + length, 0xFF if flags & F_FF else 0)
                continue
            data = src.get(crc)
            if data is None:
                raise SystemExit(f"{desc['game']}: {names[crc]} (CRC {crc:08x}) not found in the sources")
            n = (len(data) - off) if not length else min(length, len(data) - off)
            if u == s:                          # plain: one byte after the other
                u = s = 0
            step, unit = 1 << s, 1 << u
            assert n % unit == 0, (names[crc], n, unit)
            self.files.append(dict(crc=crc, name=names[crc], step=step, unit=unit, lane=dest % step,
                                   base=dest - dest % step, rows=n // unit, off=off, size=len(data),
                                   optional=bool(flags & F_OPT)))
        self.files.sort(key=lambda f: (f["base"], f["lane"]))
        for a in self.files:                    # (build_roms.py writes files over fills, never over each other)
            for b in self.files:
                if a is not b and a["base"] < b["base"] + b["rows"] * b["step"] and b["base"] < a["base"] + a["rows"] * a["step"]:
                    assert a["step"] == b["step"] > 1, ("overlapping files", a["name"], b["name"])
                    lanes = lambda f: set(range(f["lane"], f["lane"] + f["unit"]))
                    assert not lanes(a) & lanes(b) or a["base"] + a["rows"] * a["step"] <= b["base"] or \
                        b["base"] + b["rows"] * b["step"] <= a["base"], ("files on the same bytes", a["name"], b["name"])

    def fill(self, start, end, value):
        out = []
        for a, b, v in self.bg:
            if b <= start or a >= end:
                out.append((a, b, v))
                continue
            if a < start:
                out.append((a, start, v))
            if b > end:
                out.append((end, b, v))
        out.append((start, end, value))
        self.bg = []
        for a, b, v in sorted(out):             # (one run where neighbours have the same value)
            if self.bg and self.bg[-1][1] == a and self.bg[-1][2] == v:
                self.bg[-1] = (self.bg[-1][0], b, v)
            else:
                self.bg.append((a, b, v))

    def bg_at(self, addr):
        for a, b, v in self.bg:
            if a <= addr < b:
                return v, b
        raise ValueError(addr)

    def regions(self):
        """[(start, end, files)]: the stretches the files take (files on the same words merged), in order"""
        out = []
        for f in self.files:
            a, b = f["base"], f["base"] + f["rows"] * f["step"]
            if out and a < out[-1][1]:
                assert out[-1][2][0]["step"] == f["step"], "files of different layouts on the same words"
                out[-1] = (out[-1][0], max(out[-1][1], b), out[-1][2] + [f])
            else:
                out.append((a, b, [f]))
        return out


def part_el(parent, f, off, length):
    """a <part> for `length` bytes of file f from `off` on"""
    el = ET.SubElement(parent, "part")
    if f["optional"]:                           # by CRC only, so the fallback data counts (it is the background)
        el.set("crc", f"{f['crc']:08x}")
        el.text = f["fallback"]
        assert off == 0 and length == f["size"], "an optional file is taken whole"
    else:
        el.set("crc", f"{f['crc']:08x}")
        el.set("name", f["name"])
        if off:
            el.set("offset", hx(off))
        if off + length != f["size"]:
            el.set("length", hx(length))
    return el


def run_el(parent, value, count):
    el = ET.SubElement(parent, "part")
    if count > 1:
        el.set("repeat", hx(count))
    el.text = f"{value:02X}"
    return el


def background(lay, parent, start, end):
    while start < end:
        v, b = lay.bg_at(start)
        b = min(b, end)
        run_el(parent, v, b - start)
        start = b


def packed_image(desc, src):
    """the game's packed image from the sources (build_roms.py's), and the address ranges of the pages it carries"""
    with tempfile.TemporaryDirectory() as t:
        m1g = os.path.join(t, "game.m1g")
        with open(m1g, "wb") as o:
            o.write(gamefile.pack(desc))
        _, img, missing = build_roms.build(m1g, src)
    assert not missing, missing
    data = build_roms.pack(img)
    kept = []
    for k in range(1, len(data) // build_roms.PAGE):
        a = (int.from_bytes(data[0x1000 + 4 * k:0x1004 + 4 * k], "little") & 0x3FF) * build_roms.PAGE
        if kept and kept[-1][1] == a:
            kept[-1][1] = a + build_roms.PAGE
        else:
            kept.append([a, a + build_roms.PAGE])
    return data, kept


def hex_part(parent, data):
    el = ET.SubElement(parent, "part")
    h = data.hex().upper()
    el.text = "\n" + "\n".join(h[i:i + 128] for i in range(0, len(h), 128)) + "\n"


def region(lay, rom, files, start, end):
    """the image from start to end, where these files lie"""
    step = files[0]["step"]
    if step == 1:
        assert len(files) == 1
        f = files[0]
        part_el(rom, f, f["off"] + start - f["base"], end - start)
        return
    # cut where a file starts or ends or the background changes, so that in each piece every lane is one
    # file's or one background value's
    rows = {start, end}
    for f in files:
        rows |= {x for x in (f["base"], f["base"] + f["rows"] * step) if start < x < end}
    for a, b, _ in lay.bg:
        for x in (a, b):
            if start < x < end:
                assert x % step == 0, "a fill boundary inside a word of an interleave"
                rows.add(x)
    cuts = sorted(rows)
    for r0, r1 in zip(cuts, cuts[1:]):
        n = (r1 - r0) // step
        g = ET.SubElement(rom, "interleave", {"output": str(8 * step)})
        lane = 0
        while lane < step:
            f = next((f for f in files if f["lane"] <= lane < f["lane"] + f["unit"] and
                      f["base"] <= r0 and r1 <= f["base"] + f["rows"] * step), None)
            if f:
                el = part_el(g, f, f["off"] + (r0 - f["base"]) // step * f["unit"], n * f["unit"])
                el.set("map", "".join(str(p - f["lane"] + 1) if f["lane"] <= p < f["lane"] + f["unit"] else "0"
                                      for p in reversed(range(step))))
                lane = f["lane"] + f["unit"]
            else:
                v, b = lay.bg_at(r0 + lane)
                assert b >= r1, "background changes inside an interleave piece"
                el = run_el(g, v, n)
                el.set("map", "".join("1" if p == lane else "0" for p in reversed(range(step))))
                lane += 1


def write_mra(game, src):
    desc = json.load(open(os.path.join(ROOT, "games", game, "roms.json")))
    lay = Layout(desc, src)
    sets = [desc.get("set", game)]
    for f in desc["files"]:                     # then the parent's and the boards' zips, as the files name them
        if f.get("in") and f["in"] not in sets:
            sets.append(f["in"])
    root = ET.Element("misterromdescription")
    ET.SubElement(root, "name").text = desc["game"]
    ET.SubElement(root, "setname").text = desc.get("set", game)
    rom = ET.SubElement(root, "rom", {"index": "0", "slot": str(ROM_SLOT), "zip": "|".join(s + ".zip" for s in sets)})
    for f in lay.files:
        if f["optional"]:
            b = bytearray()
            for k in range(f["rows"] * f["unit"]):
                b.append(lay.bg_at(f["base"] + k)[0])
            f["fallback"] = b.hex().upper()
    data, kept = packed_image(desc, src)
    head = data[:build_roms.PAGE]
    used = len(head.rstrip(b"\0"))
    used += -used % 64
    hex_part(rom, head[:12])                    # "M1PK", the version, the number of pages
    run_el(rom, 0, 0x1000 - 12)
    hex_part(rom, head[0x1000:used])            # the table: which page goes where, what the others are filled with
    run_el(rom, 0, build_roms.PAGE - used)
    for k0, k1 in kept:
        at = k0
        for r_start, r_end, files in lay.regions():
            start, end = max(r_start, k0), min(r_end, k1)
            if start < end:
                background(lay, rom, at, start)
                region(lay, rom, files, start, end)
                at = end
        background(lay, rom, at, k1)
    ET.indent(root, "  ")
    note = (f"<!-- {desc['game']} for the Sega Model 1 core Chainy.Model1 (github.com/dennisbohn/openfpga-model1): "
            f"builds {game}.bin, the core's memory image without its empty pages (data slot {ROM_SLOT}), from your MAME set. "
            f"Written by tools/mra.py from games/{game}/roms.json. -->\n")
    return desc["game"], note + ET.tostring(root, encoding="unicode") + "\n"


# --- an MRA reader, to check the recipes: builds the ROM as the MRA format says (MiSTer's loader; the reading of
# pupdate's Arcade ROM Builder, github.com/mattpannella/pocket-plugin-rom-builder, looked at 2026-12-30):
# parts and interleaves one after the other; an interleave's parts are lanes ordered by their map (the first
# non-zero digit from the right), each value of the output takes the lanes' bytes in that order; a part without
# a file is its hex text, written repeat times; offset/length cut a part's file.

def num0(v):                                    # C strtoul with base 0
    v = v.strip()
    return int(v, 16) if v[:2].lower() == "0x" else int(v, 8) if v.startswith("0") and len(v) > 1 else int(v)


def zip_index(mamedir):
    """{lower-case zip name: path} of the zips in a MAME folder and two levels of subfolders"""
    out = {}
    for depth in range(3):
        for z in sorted(glob.glob(os.path.join(mamedir, *["*"] * depth, "*.zip"))):
            out.setdefault(os.path.basename(z).lower(), z)
    return out


def check_build(mra_path, mamedir):
    root = ET.parse(mra_path).getroot()
    rom = next(r for r in root.iter("rom") if r.get("index", "0") == "0")
    zips = [z.strip() for z in rom.get("zip", "").split("|") if z.strip()]
    index = zip_index(mamedir)
    used = []

    def fetch(crc):                             # the first of the MRA's zips that has a file with this CRC
        for z in zips:
            if z.lower() in index:
                with zipfile.ZipFile(index[z.lower()]) as zf:
                    for i in zf.infolist():
                        if i.CRC == crc:
                            used.append((z, i.filename))
                            return zf.read(i)
        return None

    def data(p):
        text = bytes.fromhex("".join((p.text or "").split()))
        if p.get("crc") is None and p.get("name") is None:
            d = text
        else:
            d = fetch(int(p.get("crc"), 16))
            if d is None:
                if p.get("name") or not text:
                    raise SystemExit(f"{p.get('name')} (CRC {p.get('crc')}) not found")
                d = text
        off = num0(p.get("offset", "0"))
        n = num0(p.get("length", p.get("size", "0")))
        d = d[off:off + n] if n else d[off:]
        return d * max(1, num0(p.get("repeat", "0") or "0")) if p.get("repeat") else d

    out = bytearray()
    for el in rom:
        if el.tag == "part":
            out += data(el)
        elif el.tag in ("interleave", "group"):
            width = int(el.get("output", el.get("width", "8"))) // 8
            lanes = []
            for k, p in enumerate(el.findall("part")):
                m = p.get("map")
                if m:
                    digits = [(i, int(c)) for i, c in enumerate(reversed(m)) if c != "0"]
                    pat, idx = [d - 1 for _, d in digits], digits[0][0]
                else:
                    pat, idx = [0], k
                lanes.append((idx, pat, data(p)))
            lanes.sort(key=lambda x: x[0])
            assert sum(len(p) for _, p, _ in lanes) == width, "interleave width"
            values = {len(d) // len(p) for _, p, d in lanes}
            assert len(values) == 1, f"lane sizes {values}"
            nv = values.pop()
            buf = bytearray(nv * width)
            at = 0
            for _, pat, d in lanes:
                for j, o in enumerate(pat):
                    buf[at + j::width] = d[o::len(pat)][:nv]
                at += len(pat)
            out += buf
    return root.findtext("setname"), bytes(out), used


def main():
    args = sys.argv[1:]
    if not args or args[0] in ("-h", "--help"):
        print(__doc__)
        return 2
    if args[0] == "--check":
        mra_path, mamedir = args[1], args[2]
        game, img, used = check_build(mra_path, mamedir)
        m1g = os.path.join(ROOT, "build", "image", game + ".m1g")
        if not os.path.exists(m1g):
            raise SystemExit(f"build/image/{game}.m1g is missing: run tools/gamefile.py {game}")
        _, ref, missing = build_roms.build(m1g, build_roms.Sources(sorted(zip_index(mamedir).values())))
        assert not missing, missing
        ref = build_roms.pack(ref)
        same = ref == img
        first = next((i for i in range(min(len(img), len(ref))) if img[i] != ref[i]), None) if not same else None
        print(f"{os.path.basename(mra_path)}: {len(img):#x} bytes from {len(used)} files, "
              f"{'EQUAL to' if same else 'DIFFERS from'} build_roms.py's {game}.bin ({len(ref):#x} bytes); "
              f"zips used: {', '.join(sorted({z for z, _ in used}))}"
              + (f", first difference at {first:#x}" if first is not None else ""))
        return 0 if same else 1
    opt_game = None
    if "--game" in args:
        k = args.index("--game")
        opt_game = args[k + 1]
        del args[k:k + 2]
    outdir, places = args[0], args[1:]
    src = build_roms.Sources(places)
    os.makedirs(outdir, exist_ok=True)
    for p in sorted(glob.glob(os.path.join(ROOT, "games", "*", "roms.json"))):
        game = os.path.basename(os.path.dirname(p))
        if opt_game and game != opt_game:
            continue
        title, text = write_mra(game, src)
        with open(os.path.join(outdir, title + ".mra"), "w", encoding="utf-8", newline="\n") as o:
            o.write(text)
        print(f"{title}.mra: {text.count('<part')} parts, {text.count('<interleave')} interleaves")
    return 0


if __name__ == "__main__":
    sys.exit(main())
