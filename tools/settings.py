#!/usr/bin/env python3
"""A game's test-menu settings in the core menu: games/<set>/settings.json made into what the Pocket core takes.

    tools/settings.py vr     -> build/image/vr_settings.bin (the file for rtl/m1/m1_eeset.sv, data slot 6) and
                                build/image/vr_settings.json (the entries for the game's core menu)

Every Model 1 game here keeps its test-menu settings in the I/O board's EEPROM (found in MAME 2026-11-29, see
build/research_<game>/): rtl/m1/m1_eeset.sv writes the core menu's choice there before the game starts, fixes the
EEPROM's checksum, and reads what the EEPROM holds back into the menu (also when the game's own test menu changes it).
How the game's checksum goes, which byte is which setting, and the game's own default image are this file's
business; the circuit knows none of it.

settings.json:
    {"checksum": {"blocks": 1 | 2,              1, or 2: settings at 0x08-0x43 and a copy at 0x44-0x7F
                  "kind": "xmodem" | "shift",   CRC-16/XMODEM (the byte into the top), or the games' shift register
                                                (the byte shifted in at the bottom); polynomial 0x1021 both
                  "order": "swapped" | "file",  the bytes pairwise swapped (0B 0A 0D 0C ...), or in file order
                  "from": "0x0A" | "0x0C",      the first byte it covers (0x0C: 0x0A/0x0B are a save counter)
                  "store": "be" | "le",         bytes 8-9 high byte first, or low byte first
                  "start": "0x0000"},           the start value (the shift register: after the games' first byte)
     "default_image": "eeprom_default.bin",     optional: the game's own default EEPROM (128 bytes), written when
                                                the EEPROM is blank (in games/<set>/)
     "settings": [
        {"name": "Difficulty", "byte": "0x21", "mask": "0xFF", "default": 1,
         "options": [["Easy", 0], ["Normal", 1], ["Hard", 2], ["Hardest", 3]]},      a list: the byte's values
        {"name": "Advertise Sound", "byte": "0x0A", "mask": "0x01", "check": {"on": 0, "off": 1}, "default": "on"},
                                                                                     a check box
        {"name": "Match Count (1P)", "byte": "0x31", "mask": "0xFF", "default": 2, "slider": {"min": 2, "max": 5}},
                                                                                     a slider: the byte IS the number
        {"monitor": true, "byte": "0x0A", "mask": "0x01"}                            MONITOR (Virtua Racing): no
                                                                                     entry of its own, the core
                                                                                     menu's Monitor sets it
    ]}
A field is the whole byte (the games use each setting byte as a table index): a list's values are the byte; a
slider (the user's wish, 2026-12-03, for Virtua Fighter's match counts) writes the number it shows, so it fits only
where the byte is that number (the Pocket's slider has no names and no offset); a check
box writes its "on" byte when ticked and 0 when not ({"on": 0x1A, "off": 0} with mask 0xFF: Virtua Racing's free
play is COIN SETTING 27), or - "on" 0, "off" the mask - the mask when ticked, which the file's invert bit makes
the circuit turn into 0. With two blocks a setting's byte is given in block 1.
The menu's "defaultval" is what the Pocket takes for "Reset all to defaults": a list's is the option's INDEX (seen on
the device 2026-11-27), a check box's 1 or 0, a slider's the number itself (Analogue's interact.json docs).

The file (32-bit little-endian words): "M1ST"; word 1 [7:0] the number of fields [8] two blocks [9] file order
[10] shift register [11] low byte first [12] from 0x0C [13] a default image follows [31:16] the start value;
words 2-9 a field each: [6:0] the byte [15:8] the mask [16] valid [17] MONITOR [18] invert (raw = value ^ mask);
words 16-47 the default image (if any). At most 8 fields. The core menu's entries write field k at 5000_0200 + 4k
and read it back.
"""
import json
import os
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAGIC = b"M1ST"
MAX_FIELDS, NAME_MAX, OPTIONS_MAX = 8, 23, 16
MENU_ADDR, MENU_ID = 0x50000200, 0x200


def num(v):
    return int(v, 0) if isinstance(v, str) else int(v)


def checksum_of(desc):
    """the checksum's description as the file's word-1 bits (beside the count)"""
    c = desc.get("checksum", {})
    two = int(c.get("blocks", 1)) == 2
    bits = (two << 8 | (c.get("order", "swapped") == "file") << 9 | (c.get("kind", "xmodem") == "shift") << 10
            | (c.get("store", "be") == "le") << 11)
    frm = num(c.get("from", "0x0A"))
    if frm not in (0x0A, 0x0C):
        raise ValueError(f"checksum from {frm:#x}: 0x0A or 0x0C")
    bits |= (frm == 0x0C) << 12
    return bits | (num(c.get("start", 0)) & 0xFFFF) << 16, two


def parse(path):
    """[(field dict), ...] checked against what the circuit and the Pocket's menu take"""
    out = []
    desc = json.load(open(path, encoding="utf-8"))
    _, two = checksum_of(desc)
    for s in desc["settings"]:
        f = {"byte": num(s["byte"]), "mask": num(s.get("mask", 0xFF)), "monitor": bool(s.get("monitor", False))}
        if not 0x0A <= f["byte"] <= (0x43 if two else 0x7F):
            raise ValueError(f"byte {f['byte']:#x}: the checksum covers 0x0A..{0x43 if two else 0x7F:#x} only")
        if not 0 < f["mask"] <= 0xFF:
            raise ValueError(f"byte {f['byte']:#x}: mask {f['mask']:#x}")
        if not f["monitor"]:
            f["name"] = s["name"]
            if len(f["name"]) > NAME_MAX:
                raise ValueError(f"\"{f['name']}\": at most {NAME_MAX} characters (the Pocket's menu)")
            if "check" in s:
                on, off = num(s["check"]["on"]), num(s["check"]["off"])
                if on == 0 and off == f["mask"]:
                    f["invert"], f["value"] = True, f["mask"]
                elif off == 0 and on and not on & ~f["mask"]:
                    f["invert"], f["value"] = False, on
                else:
                    raise ValueError(f"\"{f['name']}\": a check box's raw values are 0 and a value inside the mask "
                                     "(\"on\" 0: \"off\" is the mask)")
                f["kind"] = "check"
                f["default"] = s.get("default", "on") == "on"
            elif "slider" in s:
                f["kind"], f["invert"] = "slider", False
                f["min"], f["max"] = num(s["slider"]["min"]), num(s["slider"]["max"])
                f["default"] = num(s["default"])
                if not 0 <= f["min"] < f["max"] or any(v & ~f["mask"] for v in range(f["min"], f["max"] + 1)):
                    raise ValueError(f"\"{f['name']}\": a slider from {f['min']} to {f['max']} does not fit the mask")
                if not f["min"] <= f["default"] <= f["max"]:
                    raise ValueError(f"\"{f['name']}\": the default {f['default']} is outside the slider")
            else:
                f["kind"], f["invert"] = "list", False
                f["options"] = [(n, num(v)) for n, v in s["options"]]
                for n, v in f["options"]:
                    if v & ~f["mask"]:
                        raise ValueError(f"\"{f['name']}\": {n} = {v:#x} has bits outside the mask")
                f["default"] = num(s["default"])
                if f["default"] not in [v for _, v in f["options"]]:
                    raise ValueError(f"\"{f['name']}\": the default {f['default']} is none of the options")
                if any(len(n) > NAME_MAX for n, _ in f["options"]):
                    raise ValueError(f"\"{f['name']}\": an option's name has {NAME_MAX} characters at most")
                # (Analogue's docs: "up to 16" options. Wing War's Game Time (Expert) had the game's 17 values,
                # 60-300 s, until 2026-12-04: on the device Wing War then showed the CORE's menu - the Pocket
                # does not take a per-game menu with such a list)
                if len(f["options"]) > OPTIONS_MAX:
                    raise ValueError(f"\"{f['name']}\": {len(f['options'])} options, the Pocket's list takes "
                                     f"{OPTIONS_MAX}")
        out.append(f)
    if len(out) > MAX_FIELDS:
        raise ValueError(f"{len(out)} fields; the circuit's table has {MAX_FIELDS}")
    if sum(f["monitor"] for f in out) > 1:
        raise ValueError("more than one MONITOR field")
    return out


def default_image(path):
    desc = json.load(open(path, encoding="utf-8"))
    if "default_image" not in desc:
        return None
    img = open(os.path.join(os.path.dirname(path), desc["default_image"]), "rb").read()
    if len(img) != 128:
        raise ValueError(f"{desc['default_image']}: {len(img)} bytes, not 128")
    return img


def table(fields, cbits=0, image=None):
    words = [f["byte"] | f["mask"] << 8 | 1 << 16 | f["monitor"] << 17 | f.get("invert", False) << 18 for f in fields]
    w1 = len(words) | cbits | (image is not None) << 13
    out = MAGIC + struct.pack("<I", w1) + b"".join(struct.pack("<I", w) for w in words)
    if image is not None:
        out = out.ljust(64, b"\0") + image
    return out


def menu(fields):
    """the core menu's entries: a list, a check box or a slider for every field but MONITOR. Not kept by the Pocket
    (persist false): the EEPROM is what counts, the menu reads it back (not writeonly)."""
    out = []
    for k, f in enumerate(fields):
        if f["monitor"]:
            continue
        e = {"name": f["name"], "id": MENU_ID + k, "enabled": True, "persist": False,
             "address": f"0x{MENU_ADDR + 4 * k:08X}"}
        if f["kind"] == "check":
            e.update({"type": "check", "defaultval": 1 if f["default"] else 0, "value": f["value"]})
        elif f["kind"] == "slider":
            e.update({"type": "slider_u32", "defaultval": f["default"],
                      "graphical": {"signed": False, "min": f["min"], "max": f["max"],
                                    "adjust_small": 1, "adjust_large": 1}})
        else:
            e.update({"type": "list", "defaultval": [v for _, v in f["options"]].index(f["default"]),
                      "options": [{"value": v, "name": n} for n, v in f["options"]]})
        out.append(e)
    return out


def build(game):
    src = os.path.join(ROOT, "games", game, "settings.json")
    fields = parse(src)
    cbits, _ = checksum_of(json.load(open(src, encoding="utf-8")))
    return fields, table(fields, cbits, default_image(src))


def main():
    game = sys.argv[1]
    src = os.path.join(ROOT, "games", game, "settings.json")
    try:
        fields, data = build(game)
    except (ValueError, KeyError) as e:
        print(f"{src}: {e}")
        return 1
    os.makedirs(os.path.join(ROOT, "build", "image"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "image", f"{game}_settings.bin"), "wb") as o:
        o.write(data)
    with open(os.path.join(ROOT, "build", "image", f"{game}_settings.json"), "w", encoding="utf-8") as o:
        json.dump(menu(fields), o, indent=2)
    print(f"{game}: {len(fields)} field(s): " + ", ".join(f.get("name", "MONITOR") for f in fields)
          + (" + default image" if len(data) > 64 else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
