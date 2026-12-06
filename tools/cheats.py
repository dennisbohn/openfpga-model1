#!/usr/bin/env python3
"""A game's cheats: games/<game>/cheats.xml, a cheat file in MAME's own format, made into what the Pocket core takes.

    tools/cheats.py wingwar            -> build/image/wingwar_cheats.bin (the rules) and
                                          build/image/wingwar_cheats.json (the entries for the core menu)
    tools/cheats.py wingwar --mame DIR    also copy the file to DIR/wingwar.xml, where MAME looks for it
                                          (mame -cheat -cheatpath DIR, or the cheat plugin)

The file is MAME's (https://docs.mamedev.org/usingmame/cheats.html, <mamecheat version="1">), so that every cheat is
tried in MAME first (tools/mame/cheat_play.lua) and the same file then goes to the core. The core's cheat circuit
(rtl/m1/m1_cheat.sv) is small and understands a PART of the format; this tool refuses what is outside it:

    <cheat desc="NAME">                    a cheat: a check box "Cheat: NAME" of the core's menu (NAME: 23
                                           characters at most; at most 8 cheats a game)
      <script state="on">                  what is written once when the cheat is switched on
      <script state="off">                 ... and once when it is switched off (to undo "on")
      <script state="run">                 ... and in every frame while it is on
        <action>maincpu.pb@ADDR=VALUE</action>
                                           a plain write: p what the V60 addresses or m the ROM (for the core the
                                           same memory); b, w or d a byte, 16 or 32 bits; ADDR below 1000000;
                                           ADDR and VALUE hexadecimal numbers as in MAME
Not in the core: conditions, parameters, variables (temp0), expressions, a memory reference as the value, other
CPUs or spaces, "change" scripts.

The rules file, 32-bit little-endian words: "M1CH", the number of rules, then two words a rule:
    word 0   [31:30] 1 run, 2 on, 3 off   [29:26] the cheat (0 = the first)   [25:22] the bytes written (bit 0: the
             lowest address)   [21:0] the address / 4
    word 1   the 32-bit word's new bytes (little-endian, in their places)
A write that is not within one aligned 32-bit word becomes two rules. At most 62 rules (the circuit's table).
"""
import json
import os
import re
import shutil
import struct
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAGIC = b"M1CH"
KIND = {"run": 1, "on": 2, "off": 3}
SIZE = {"b": 1, "w": 2, "d": 4}
MAX_RULES, MAX_CHEATS, NAME_MAX = 62, 8, 23       # (a check box of the Pocket's menu a cheat: 16 entries in all, 23 characters)
ACTION = re.compile(r"^\s*maincpu\.([pm])([bwd])@([0-9A-Fa-f]+)\s*=\s*([0-9A-Fa-f]+)\s*$")
MENU_ADDR, MENU_ID = 0x50000100, 0x100        # the menu's check boxes: register + 4 * cheat, id + cheat


def parse(path):
    """[(name, [(kind, address, size, value), ...]), ...] of a cheat file, or ValueError with what the core lacks"""
    out = []
    root = ET.parse(path).getroot()
    if root.tag != "mamecheat":
        raise ValueError("not a MAME cheat file (<mamecheat>)")
    for cheat in root.findall("cheat"):
        name = cheat.get("desc", "").strip()
        if not name or len(name) > NAME_MAX:
            raise ValueError(f'cheat "{name}": the name must have 1 to {NAME_MAX} characters (the Pocket\'s menu)')
        if cheat.find("parameter") is not None:
            raise ValueError(f'cheat "{name}": parameters are not in the core')
        writes = []
        for script in cheat.findall("script"):
            state = script.get("state", "run")
            if state not in KIND:
                raise ValueError(f'cheat "{name}": script state "{state}" is not in the core (on, off, run)')
            for action in script.findall("action"):
                if action.get("condition"):
                    raise ValueError(f'cheat "{name}": conditions are not in the core')
                m = ACTION.match(action.text or "")
                if not m:
                    raise ValueError(f'cheat "{name}": the core takes only maincpu.pb|pw|pd|mb|mw|md@ADDRESS=NUMBER, '
                                     f'not "{(action.text or "").strip()}"')
                size = SIZE[m.group(2)]
                addr, value = int(m.group(3), 16), int(m.group(4), 16)
                if addr + size > 0x1000000:
                    raise ValueError(f'cheat "{name}": address {addr:X} is beyond the V60\'s FFFFFF')
                if value >= 1 << (8 * size):
                    raise ValueError(f'cheat "{name}": {value:X} does not fit into {size} byte(s)')
                writes.append((KIND[state], addr, size, value))
        if not writes:
            raise ValueError(f'cheat "{name}" writes nothing')
        out.append((name, writes))
    if not out:
        raise ValueError("no cheats in the file")
    if len(out) > MAX_CHEATS:
        raise ValueError(f"{len(out)} cheats; at most {MAX_CHEATS} a game")
    return out


def rules(cheats):
    """the rules' words: every write as masked 32-bit words"""
    out = []
    for n, (_, writes) in enumerate(cheats):
        for kind, addr, size, value in writes:
            words = {}                                   # word address -> [mask, data]
            for k in range(size):
                a = addr + k
                w = words.setdefault(a >> 2, [0, 0])
                w[0] |= 1 << (a & 3)
                w[1] |= (value >> (8 * k) & 0xFF) << (8 * (a & 3))
            for wa, (mask, data) in sorted(words.items()):
                out.append((kind << 30 | n << 26 | mask << 22 | wa, data))
    if len(out) > MAX_RULES:
        raise ValueError(f"{len(out)} rules; the core's table has {MAX_RULES}")
    return out


def pack(rs):
    return MAGIC + struct.pack("<I", len(rs)) + b"".join(struct.pack("<II", a, b) for a, b in rs)


def menu(cheats):
    """The core menu's entries for the cheats: a CHECK BOX for every cheat of the file (the user's decision,
    2026-11-28: a few fixed cheats a game, each switched on and off by itself; which cheats there are comes from
    the file, so that no build is needed for a new one). "Cheat: NAME" where that fits into the menu's 23
    characters, else NAME. Each box writes 1 or 0 to MENU_ADDR + 4 * cheat. Off at every start: the Pocket does
    not keep them (persist false)."""
    return [{"name": ("Cheat: " + name) if len(name) <= NAME_MAX - 7 else name, "id": MENU_ID + n, "type": "check",
             "enabled": True, "persist": False, "writeonly": True, "address": f"0x{MENU_ADDR + 4 * n:08X}",
             "defaultval": 0, "value": 1, "value_off": 0} for n, (name, _) in enumerate(cheats)]


def apply(mem, rs, enabled, applied, frame_rules=True):
    """A model of the circuit's pass at a frame: mem a bytearray, enabled / applied bit sets of cheats.
    Returns the new `applied`."""
    for w0, data in rs:
        kind, n, mask, wa = w0 >> 30, w0 >> 26 & 15, w0 >> 22 & 15, w0 & 0x3FFFFF
        on, was = enabled >> n & 1, applied >> n & 1
        if (kind == 1 and on and frame_rules) or (kind == 2 and on and not was) or (kind == 3 and was and not on):
            for k in range(4):
                if mask >> k & 1:
                    mem[4 * wa + k] = data >> (8 * k) & 0xFF
    return enabled


def check(rules_path, log_path):
    """tools/sim_cheat.sh: the writes of rtl/m1/m1_cheat.sv in its test bench against this file's model"""
    raw = open(rules_path, "rb").read()
    assert raw[:4] == MAGIC
    n = struct.unpack_from("<I", raw, 4)[0]
    rs = [struct.unpack_from("<II", raw, 8 + 8 * k) for k in range(n)]
    frames, writes = [], {}
    for line in open(log_path):
        t = line.split()
        if not t:
            continue
        if t[0] == "F":
            frames.append((int(t[1]), int(t[2], 16)))
        elif t[0] == "W":
            writes.setdefault(int(t[1]), []).append((int(t[2], 16), int(t[3], 16), int(t[4], 16)))
        elif t[0] == "ERROR:":
            print(line.strip())
            return 1
    applied = bad = total = 0
    for f, enable in frames:
        want = []
        for w0, data in rs:
            kind, c, mask, wa = w0 >> 30, w0 >> 26 & 15, w0 >> 22 & 15, w0 & 0x3FFFFF
            on, was = enable >> c & 1, applied >> c & 1
            if (kind == 1 and on) or (kind == 2 and on and not was) or (kind == 3 and was and not on):
                want.append((wa, data, mask))
        applied = enable
        got = writes.get(f, [])
        total += len(want)
        if got != want:
            bad += 1
            if bad <= 5:
                print(f"frame {f}, check boxes {enable:04x}: the circuit wrote {len(got)}, the model {len(want)}")
                for k in range(max(len(got), len(want))):
                    g = got[k] if k < len(got) else None
                    w = want[k] if k < len(want) else None
                    if g != w:
                        print(f"    write {k}: {g} / {w}")
                        break
    print(f"{len(frames)} frames, {total} writes expected, {bad} frames differ" + ("" if bad else ": the circuit writes as the model"))
    return 1 if bad or not frames else 0


def main():
    if sys.argv[1] == "--check":
        return check(sys.argv[2], sys.argv[3])
    game = sys.argv[1]
    src = os.path.join(ROOT, "games", game, "cheats.xml")
    try:
        cheats = parse(src)
        rs = rules(cheats)
    except ValueError as e:
        print(f"{src}: {e}")
        return 1
    os.makedirs(os.path.join(ROOT, "build", "image"), exist_ok=True)
    with open(os.path.join(ROOT, "build", "image", f"{game}_cheats.bin"), "wb") as o:
        o.write(pack(rs))
    with open(os.path.join(ROOT, "build", "image", f"{game}_cheats.json"), "w", encoding="utf-8") as o:
        json.dump(menu(cheats), o, indent=2)
    print(f"{game}: {len(cheats)} cheat(s), {len(rs)} rule(s): " + ", ".join(n for n, _ in cheats))
    if "--mame" in sys.argv:
        d = sys.argv[sys.argv.index("--mame") + 1]
        os.makedirs(d, exist_ok=True)
        shutil.copy(src, os.path.join(d, f"{game}.xml"))
        print(f"copied to {os.path.join(d, game + '.xml')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
