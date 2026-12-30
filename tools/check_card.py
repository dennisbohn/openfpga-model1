#!/usr/bin/env python3
"""Check the Pocket's SD card (or a package directory) for this core before the user plays: every game (instance
JSON) of every Model 1 core folder (Cores/Chainy.Model1*) against that core's data.json, by the rules of Analogue's
data.json / instance JSON docs (read 2026-11-22):

  - a nonvolatile slot is written back on Quit / power off / sleep with the size in the core's size table. Core 1.0.0
    left the table as the Pocket filled it, so the file had to exist; from 1.1.0 on the core enters the sizes itself
    (rtl/m1/m1_savesize.sv) and the Pocket makes a missing file;
  - parameter bit 2 set: the name is cloned from slot 0 (the instance JSON, in the core's folder) - not what we
    want; bit 2 clear: the name the instance JSON gives; bit 1 clear: Saves/<platform>/common, set: the core's folder;
  - a file larger than size_maximum is not loaded.

    python tools/check_card.py J:/            (or a package directory such as build/sdcard)

Prints one line per game and a verdict; exit code 1 when anything would keep a game from loading or saving."""
import json
import os
import sys

PLATFORM = "segamodel1"


def main():
    card = sys.argv[1] if len(sys.argv) > 1 else "J:/"
    bad = 0
    cores = sorted(c for c in os.listdir(os.path.join(card, "Cores")) if c.startswith("Chainy.Model1"))
    if not cores:
        print("no Chainy.Model1* core on", card)
        return 1
    for core in cores:
        data = json.load(open(os.path.join(card, "Cores", core, "data.json"), encoding="utf-8"))
        meta = json.load(open(os.path.join(card, "Cores", core, "core.json"), encoding="utf-8"))["core"]["metadata"]
        makes_saves = tuple(int(x) for x in meta["version"].split(".")[:2]) >= (1, 1)
        slots = {s["id"]: s for s in data["data"]["data_slots"]}
        nv = {i: s for i, s in slots.items() if s.get("nonvolatile")}
        print(f"== {core}: nonvolatile slots " + ", ".join(f"{i} {s['name']} ({s['parameters']})" for i, s in nv.items()))
        for i, s in nv.items():
            p = int(s["parameters"], 16)
            if p & 0x4:
                print(f"   PROBLEM: slot {i} has bit 2 set - the Pocket clones slot 0's name and path, not the instance's")
                bad += 1
        adir = os.path.join(card, "Assets", PLATFORM, core)
        for f in sorted(os.listdir(adir)):
            if not f.endswith(".json"):
                continue
            try:
                inst = json.load(open(os.path.join(adir, f), encoding="utf-8"))["instance"]
            except (ValueError, KeyError) as e:
                print(f"   {f}: PROBLEM: not a valid instance JSON ({e})")
                bad += 1
                continue
            named = {s["id"]: s["filename"] for s in inst["data_slots"]}
            notes = []
            for i, name in named.items():
                s = slots.get(i)
                if s is None:
                    notes.append(f"PROBLEM: slot {i} is not in data.json")
                    continue
                p = int(s["parameters"], 16)
                folder = core if p & 0x2 else "common"
                top = "Saves" if s.get("nonvolatile") else "Assets"
                path = os.path.join(card, top, PLATFORM, folder, name)
                if not os.path.exists(path) and s.get("nonvolatile") and makes_saves:
                    notes.append(f"{s['name']} -> {top}/{PLATFORM}/{folder}/{name} (made at the first Quit)")
                    continue
                if not os.path.exists(path):
                    notes.append(f"PROBLEM: slot {i} file missing: {top}/{PLATFORM}/{folder}/{name}")
                    continue
                size = os.path.getsize(path)
                mx = s.get("size_maximum")
                if mx is not None and size > int(str(mx), 0):
                    notes.append(f"PROBLEM: slot {i} {name} is {size} bytes, more than size_maximum {mx}")
                if s.get("nonvolatile"):
                    notes.append(f"{s['name']} -> {top}/{PLATFORM}/{folder}/{name} ({size} B)")
            for i, s in nv.items():
                if i not in named:
                    notes.append(f"PROBLEM: save slot {i} ({s['name']}) not named in the instance - it would never be written")
            for i, s in slots.items():
                if s.get("required") and i not in named and i != 0 and not s.get("filename"):
                    notes.append(f"PROBLEM: required slot {i} ({s['name']}) has no file")
            probs = [n for n in notes if n.startswith("PROBLEM")]
            bad += len(probs)
            print(f"   {'BAD ' if probs else 'ok  '} {f}")
            for n in notes:
                print(f"        {n}")
    print("VERDICT:", "everything as the docs require" if not bad else f"{bad} problem(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
