#!/usr/bin/env python3
"""tools/sim_eeset.sh's cases: rtl/m1/m1_eeset.sv (sim/eeset/tb_eeset.sv) against this model.
Each case: an EEPROM image, a game's settings file (tools/settings.py, games/<set>/settings.json), the core menu's
values -> the image the circuit leaves, the values it reads back, and a write of the game's own (snoop); with a save
the Pocket loaded (stage), changes in the core menu while the game runs (later: each restarts the game) and another
game loaded afterwards (reload: its save), and a second restart in the middle of a change's pass (cut). The model's
checksums are checked first against each game's own image (VR's 93c45.bin from the MAME set, the default images the
games write themselves, games/<set>/eeprom_default.bin)."""
import json
import os
import struct
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the files outside the repository (MAME with the ROM sets, references): openfpga-model1-local beside it, or M1_LOCAL
LOCAL = os.environ.get("M1_LOCAL") or os.path.join(os.path.dirname(ROOT), "openfpga-model1-local")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import settings  # noqa: E402


def checksum(img, c):
    """c: the settings.json "checksum" description"""
    two = int(c.get("blocks", 1)) == 2
    lo, hi = settings.num(c.get("from", "0x0A")), (0x44 if two else 0x80)
    if c.get("order", "swapped") == "file":
        seq = list(img[lo:hi])
    else:
        seq = []
        for a in range(lo, hi, 2):
            seq += [img[a + 1], img[a]]
    t = settings.num(c.get("start", 0))
    for b in seq:
        if c.get("kind", "xmodem") == "shift":
            for i in range(7, -1, -1):
                out = t >> 15 & 1
                t = ((t << 1) & 0xFFFF) | (b >> i & 1)
                if out:
                    t ^= 0x1021
        else:
            t ^= b << 8
            for _ in range(8):
                t = ((t << 1) ^ 0x1021) & 0xFFFF if t & 0x8000 else (t << 1) & 0xFFFF
    return t


def stored(img, c):
    return (img[9] << 8 | img[8]) if c.get("store", "be") == "le" else (img[8] << 8 | img[9])


def model(img, fields, vals, apply, monitor, c, defimg=None):
    img = bytearray(img)
    out_vals = [0] * 8
    if img[:4] == b"\xff\xff\xff\xff" and defimg is not None:
        img = bytearray(defimg)
    if img[:4] == b"\xff\xff\xff\xff":
        return bytes(img), None
    changed = False
    for k, f in enumerate(fields):
        b, m = f["byte"], f["mask"]
        inv = m if f.get("invert") else 0
        if f["monitor"] or apply >> k & 1:
            new = monitor if f["monitor"] else (vals[k] & m) ^ inv
            changed |= new != img[b]
            img[b] = new
            if not f["monitor"]:
                out_vals[k] = vals[k] & m
        else:
            out_vals[k] = (img[b] ^ inv) & m
    if changed:
        s = checksum(img, c)
        if c.get("store", "be") == "le":
            img[8], img[9] = s & 0xFF, s >> 8
        else:
            img[8], img[9] = s >> 8, s & 0xFF
        if int(c.get("blocks", 1)) == 2:
            img[0x44:0x80] = img[0x08:0x44]
    return bytes(img), out_vals


def set_fields(img, c, **bytes_at):
    """img with the bytes given as b1A=2 and a good checksum: a save the game could have written"""
    img = bytearray(img)
    for k, v in bytes_at.items():
        img[int(k[1:], 16)] = v
    s = checksum(img, c)
    img[8], img[9] = (s & 0xFF, s >> 8) if c.get("store", "be") == "le" else (s >> 8, s & 0xFF)
    if int(c.get("blocks", 1)) == 2:
        img[0x44:0x80] = img[0x08:0x44]
    return bytes(img)


def hexfile(d, name, img):
    open(os.path.join(d, name), "w").write("\n".join(f"{w:08x}" for w in struct.unpack("<32I", img)) + "\n")


def run_case(mount, name, game, img, vals, apply, monitor, snoop=None, stage=None, later=(), reload=None, cut=None):
    d = os.path.join(ROOT, "build", "sim", "eeset")
    src = os.path.join(ROOT, "games", game, "settings.json")
    c = json.load(open(src, encoding="utf-8")).get("checksum", {})
    fields, data = settings.build(game)
    defimg = settings.default_image(src)
    words = struct.unpack("<32I", img)
    open(os.path.join(d, "ee.hex"), "w").write("\n".join(f"{w:08x}" for w in words) + "\n")
    tw = list(struct.unpack("<9I", data[4:40].ljust(36, b"\0")))           # the file's words 1..9
    open(os.path.join(d, "tab.hex"), "w").write("\n".join(f"{w:08x}" for w in tw) + "\n")
    allv = (vals + [0] * 8)[:8]
    args = f"+mon={monitor} +apply={apply:x}"
    for n, (v, a) in enumerate(later):
        allv += (v + [0] * 8)[:8]
        args += f" +apply{n + 2}={a:x}"
    open(os.path.join(d, "val.hex"), "w").write("\n".join(f"{v:02x}" for v in (allv + [0] * 24)[:24]) + "\n")
    if stage is not None:
        hexfile(d, "stage.hex", stage)
        args += " +stage"
    if reload is not None:
        hexfile(d, "stage2.hex", reload)
        args += " +reload"
    if defimg is not None:
        open(os.path.join(d, "def.hex"), "w").write("\n".join(f"{w:08x}" for w in struct.unpack("<32I", defimg)) + "\n")
        args += " +def"
    if snoop:
        args += f" +snk={snoop[0]} +snd={snoop[1]:08x}"
    if cut is not None:             # (clocks after the pass wrote a changed word, the fields written only then)
        args += f" +cut={cut[0]} +cutmask={cut[1]:x}"
    r = subprocess.run(["docker", "run", "--rm", "-v", f"{mount}:/work", "-w", "/work", "--entrypoint", "sh",
                        "verilator/verilator:v5.050", "-c", f"build/sim/eeset/obj/Vtb_eeset {args}"],
                       capture_output=True, text=True, env=dict(os.environ, MSYS_NO_PATHCONV="1"))
    got_img, got_vals, got_snoop = None, None, None
    more = {}
    for line in r.stdout.splitlines():
        t = line.split()
        if t and t[0] == "IMAGE":
            got_img = b"".join(struct.pack("<I", int(x, 16)) for x in t[1:])
        elif t and t[0] == "VALUES":
            got_vals = [int(x, 16) for x in t[1:]]
        elif t and t[0] == "SNOOPED":
            got_snoop = [int(x, 16) for x in t[1:]]
        elif t and t[0] in ("IMAGE2", "IMAGE3", "IMAGER"):
            more[t[0]] = b"".join(struct.pack("<I", int(x, 16)) for x in t[1:])
        elif t and t[0] in ("VALUES2", "VALUES3", "VALUESR"):
            more[t[0]] = [int(x, 16) for x in t[1:]]
    # (a save that is not blank is the EEPROM from the start on)
    first = stage if stage is not None and stage[:4] != b"\xff\xff\xff\xff" else img
    want_img, want_vals = model(first, fields, vals, apply, monitor, c, defimg)
    ok = got_img == want_img
    if want_img[:4] != b"\xff\xff\xff\xff" and stored(want_img, c) != checksum(want_img, c):
        ok = False
        print("  the model's image has a bad checksum")
    if want_vals is not None and got_vals is not None:
        for k, f in enumerate(fields):
            if not f["monitor"] and got_vals[k] != want_vals[k]:
                ok = False
                print(f"  value {k}: circuit {got_vals[k]:02x}, model {want_vals[k]:02x}")
    if snoop and want_vals is not None:
        want_sn = list(want_vals)
        k_w, data_w = snoop
        for k, f in enumerate(fields):
            if not f["monitor"] and f["byte"] >> 2 == k_w:
                b = data_w >> (8 * (f["byte"] & 3)) & 0xFF
                want_sn[k] = (b ^ (f["mask"] if f.get("invert") else 0)) & f["mask"]
        if got_snoop is None or any(got_snoop[k] != want_sn[k] for k, f in enumerate(fields) if not f["monitor"]):
            ok = False
            print(f"  snooped {got_snoop} want {want_sn}")
    # the restarts after changes in the core menu: on the EEPROM as it is by then (the game's write in it)
    cur = bytearray(want_img)
    if snoop:
        cur[4 * snoop[0]:4 * snoop[0] + 4] = struct.pack("<I", snoop[1])
    steps = [(f"{n + 2}", v, a, None) for n, (v, a) in enumerate(later)]
    if reload is not None:
        steps.append(("R", [0] * 8, 0, reload))
    for tag, v, a, new in steps:
        w_img, w_vals = model(new if new is not None else bytes(cur), fields, (v + [0] * 8)[:8], a, monitor, c, defimg)
        cur = bytearray(w_img)
        g_img, g_vals = more.get("IMAGE" + tag), more.get("VALUES" + tag)
        if g_img != w_img:
            ok = False
            print(f"  pass {tag}: the image differs")
            for b in range(128):
                if g_img is None or g_img[b] != w_img[b]:
                    print(f"    byte {b:02x}: circuit {'--' if g_img is None else format(g_img[b], '02x')}, model {w_img[b]:02x}")
        for k, f in enumerate(fields):
            if not f["monitor"] and (g_vals is None or g_vals[k] != w_vals[k]):
                ok = False
                print(f"  pass {tag}, value {k}: circuit {None if g_vals is None else g_vals[k]}, model {w_vals[k]}")
    print(f"{name}: {'same' if ok else 'DIFFERENT'}")
    if not ok:
        print("  " + r.stdout[-1500:])
        if got_img and got_img != want_img:
            for a in range(128):
                if got_img[a] != want_img[a]:
                    print(f"  byte {a:02x}: circuit {got_img[a]:02x}, model {want_img[a]:02x}")
    return ok


def main():
    mount = sys.argv[1]
    ok = True
    # the model's checksums against the games' own images
    own = {"vr": open(os.path.join(LOCAL, "mame", "roms", "vr", "93c45.bin"), "rb").read()}
    for g in ("vformula", "vf", "swa", "wingwar"):
        own[g] = settings.default_image(os.path.join(ROOT, "games", g, "settings.json"))
    for g, img in own.items():
        c = json.load(open(os.path.join(ROOT, "games", g, "settings.json"), encoding="utf-8"))["checksum"]
        good = stored(img, c) == checksum(img, c)
        two = int(c.get("blocks", 1)) == 2
        good &= not two or img[0x08:0x44] == img[0x44:0x80]
        print(f"{g}: the game's own image has the checksum the file describes: {good}")
        ok &= good
    # THE MENU'S DEFAULTS ARE THE GAME'S OWN (the user, 2026-12-04: "Reset all to defaults" must give the defaults of
    # the game - of the EEPROM that came with it - not defaults kept by us): every entry's default in settings.json
    # against the byte of the game's own image (MONITOR has no entry of its own: the core menu's Monitor is "Auto")
    for g, img in own.items():
        wrong = []
        for f in settings.parse(os.path.join(ROOT, "games", g, "settings.json")):
            if f["monitor"]:
                continue
            if f["kind"] == "check":
                want = (0 if f["default"] else f["mask"]) if f["invert"] else (f["value"] if f["default"] else 0)
            else:
                want = f["default"]
            if img[f["byte"]] & f["mask"] != want:
                wrong.append(f"{f['name']}: the menu's default is {want:#04x}, the game's image has "
                             f"{img[f['byte']] & f['mask']:#04x} (byte {f['byte']:#04x})")
        print(f"{g}: every menu default is the byte of the game's own image: {not wrong}")
        for w in wrong:
            print("    " + w)
        ok &= not wrong
    blank = bytes([0xFF]) * 128
    # (the values and the apply bits are per field in the order of the game's settings.json - since 2026-12-03 the
    # order of the game's own settings screen: VR Free Play, Course Select, Race Mode, Country, MONITOR,
    # Difficulty; Virtua Formula Free Play, Course Select, Race Mode, Country, Advertise Sound,
    # Difficulty; Virtua Fighter Match Count 1P, Vs, Difficulty, Advertise Sound, Continue, Country, Cabinet Type,
    # Free Play; Star Wars Player, Enemy, Timer, Advertise Sound, Free Play; Wing War Difficulty, Game Time, the four
    # Lives, Advertise Sound, Free Play. A value is what the menu writes: a ticked Free Play is 0x1A in the two
    # racing games (COIN SETTING 27), 1 in Virtua Fighter and Star Wars, 0x80 in Wing War.)
    vr, wd = own["vr"], own["wingwar"]
    ok &= run_case(mount, "VR: USA + Hard + 4:3 written", "vr", vr, [0, 0, 0, 1, 0, 2], 0b101000, 0)
    ok &= run_case(mount, "VR: free play, course expert", "vr", vr, [0x1A, 3, 0, 0, 0, 0], 0b000011, 1)
    ok &= run_case(mount, "VR: nothing set, 16:9 (as found): only read back", "vr", vr, [0] * 6, 0, 1)
    ok &= run_case(mount, "VR: Grand Prix, then the game writes Country Japan", "vr", vr, [0, 0, 1, 0, 0, 0], 0b000100, 1,
                   snoop=(6, 0x01000000 | vr[0x18] | vr[0x19] << 8))
    ok &= run_case(mount, "VR blank (no image): left alone", "vr", blank, [0x1A, 0, 1, 1, 0, 2], 0b101101, 0)
    ok &= run_case(mount, "Virtua Formula blank: default image, Advertise Sound off + Export", "vformula", blank,
                   [0, 0, 0, 2, 0, 0], 0b011000, 1)
    ok &= run_case(mount, "Virtua Formula default: read back only", "vformula", own["vformula"], [0] * 6, 0, 1)
    ok &= run_case(mount, "Virtua Formula default: free play, course beginner", "vformula",
                   own["vformula"], [0x1A, 1, 0, 0, 0, 0], 0b000011, 1)
    ok &= run_case(mount, "Virtua Fighter default: USA, Hardest, 5 and 3 matches, advertise off", "vf", own["vf"],
                   [5, 3, 3, 0, 0, 1, 0, 0], 0b00101111, 0)
    ok &= run_case(mount, "Virtua Fighter default: continue off, Astro City 2, free play", "vf", own["vf"],
                   [0, 0, 0, 0, 0, 0, 1, 1], 0b11010000, 0)
    ok &= run_case(mount, "Virtua Fighter blank: default image, read back", "vf", blank, [0] * 8, 0, 0)
    ok &= run_case(mount, "Star Wars blank: default image, player 5, advertise on", "swa", blank, [5, 0, 0, 1, 0], 0b01001, 0)
    ok &= run_case(mount, "Star Wars default: enemy 1, timer 4, free play", "swa", own["swa"], [0, 1, 4, 0, 1], 0b10110, 0)
    ok &= run_case(mount, "Wing War default: difficulty 8, time 300 s, advertise off, free play", "wingwar", wd,
                   [7, 16, 0, 0, 0, 0, 0, 0x80], 0b11000011, 0)
    ok &= run_case(mount, "Wing War default: read back only", "wingwar", wd, [0] * 8, 0, 0)
    ok &= run_case(mount, "Wing War: life 64, then the game writes difficulty 1", "wingwar", wd,
                   [0, 0, 12, 0, 0, 0, 0, 0], 0b0000100, 0, snoop=(5, wd[0x14] | wd[0x15] << 8 | wd[0x16] << 16))
    ok &= run_case(mount, "Wing War blank: default image, difficulty 8", "wingwar", blank, [7, 0, 0, 0, 0, 0, 0, 0], 0b1, 0)
    # THE SAVE IS TAKEN ONCE (the user, 2026-12-03, Virtua Racing started with Easy + Export: Difficulty set to Normal
    # in the core menu, then Country to Japan - and the Difficulty was Easy again: every restart took the save as
    # loaded at the start over the EEPROM again)
    cv = json.load(open(os.path.join(ROOT, "games", "vr", "settings.json"), encoding="utf-8"))["checksum"]
    cw = json.load(open(os.path.join(ROOT, "games", "wingwar", "settings.json"), encoding="utf-8"))["checksum"]
    save = set_fields(vr, cv, b1A=2, b21=0)                # Export, Easy
    ok &= run_case(mount, "VR save Easy + Export: menu Difficulty Normal, then menu Country Japan", "vr", vr,
                   [0] * 6, 0, 0, stage=save, later=[([0, 0, 0, 0, 0, 1], 0b100000), ([0] * 6, 0b001000)])
    ok &= run_case(mount, "VR save: the game's test menu writes Country USA, then menu Race Mode Grand Prix", "vr", vr,
                   [0] * 6, 0, 0, stage=save, snoop=(6, 0x01000000 | save[0x18] | save[0x19] << 8),
                   later=[([0, 0, 1, 0, 0, 0], 0b000100)])
    ok &= run_case(mount, "VR save, a menu change, then another game's save is loaded: that one is taken", "vr", vr,
                   [0] * 6, 0, 0, stage=save, later=[([0, 0, 0, 0, 0, 3], 0b100000)],
                   reload=set_fields(vr, cv, b1A=1, b21=2, b22=1))
    wsave = set_fields(wd, cw, b17=3, b1D=4)
    ok &= run_case(mount, "Wing War save: menu difficulty 8, then menu time 300 s", "wingwar", wd,
                   [0] * 8, 0, 0, stage=wsave,
                   later=[([7, 0, 0, 0, 0, 0, 0, 0], 0b1), ([0, 16, 0, 0, 0, 0, 0, 0], 0b10)])
    # A SECOND RESTART WHILE A CHANGE IS BEING WRITTEN (2026-12-03; the Pocket's "Reset all to defaults" writes
    # several entries in a row): the restart comes n clocks after the pass wrote the changed word, before its
    # checksum - from an entry that brings nothing new for this circuit (Virtua Racing's Monitor entry restarts the
    # game too; if the picture's width stays the same the EEPROM has nothing new), or from another field of the
    # game. Until then the first kind left the word written and the checksum old: the next pass found nothing to
    # change (47 of 56 moments in Virtua Racing, 22 of 56 in Wing War). `tools/sim_eeset.sh sweep`: all moments.
    sweep = len(sys.argv) > 2 and sys.argv[2] == "sweep"
    for n in (range(0, 1400, 25) if sweep else (0, 1, 40, 200, 600, 1100)):
        ok &= run_case(mount, f"VR save: menu Country Japan, restarted again {n} clocks after its word was written",
                       "vr", vr, [0] * 6, 0, 0, stage=save, later=[([0] * 6, 0b001000)], cut=(n, 0))
    for n in (range(0, 1400, 25) if sweep else (0, 40, 300, 500)):
        ok &= run_case(mount, f"Wing War save: menu difficulty 8, restarted again {n} clocks after its word was written",
                       "wingwar", wd, [0] * 8, 0, 0, stage=wsave, later=[([7, 0, 0, 0, 0, 0, 0, 0], 0b1)], cut=(n, 0))
    for n in (range(0, 1400, 25) if sweep else (0, 40, 600)):
        ok &= run_case(mount, f"VR save: menu Country Japan, and Difficulty Hardest {n} clocks after that word was written",
                       "vr", vr, [0] * 6, 0, 0, stage=save, later=[([0, 0, 0, 0, 0, 3], 0b101000)], cut=(n, 0b100000))
        ok &= run_case(mount, f"Wing War save: menu difficulty 8, and time 300 s {n} clocks after that word was written",
                       "wingwar", wd, [0] * 8, 0, 0, stage=wsave, later=[([7, 16, 0, 0, 0, 0, 0, 0], 0b11)], cut=(n, 0b10))
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
