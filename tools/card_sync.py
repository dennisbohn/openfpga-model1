#!/usr/bin/env python3
"""Copy a package (build/sdcard) onto the Pocket's SD card, but only the files that changed since the
last copy or are missing on the card: the game archives (about 90 MB) rarely change, and the card is
slow. A manifest of what was copied (SHA-1 per file) is kept in build/card_manifest.json.

    python tools/card_sync.py <package dir> <card root> [--saves]

Folders Cores, Platforms, Assets and Presets are synced; with --saves, files under Saves are copied only where
the card has none (never overwrites a save)."""
import hashlib
import json
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST = os.path.join(ROOT, "build", "card_manifest.json")


def sha1(path):
    h = hashlib.sha1()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    src, card = sys.argv[1], sys.argv[2]
    saves = "--saves" in sys.argv
    try:
        man = json.load(open(MANIFEST))
    except (OSError, ValueError):
        man = {}
    copied = skipped = 0
    for top in ("Cores", "Platforms", "Assets", "Presets"):
        for dirpath, _, files in os.walk(os.path.join(src, top)):
            for f in files:
                s = os.path.join(dirpath, f)
                rel = os.path.relpath(s, src).replace("\\", "/")
                d = os.path.join(card, rel)
                h = sha1(s)
                if os.path.exists(d) and os.path.getsize(d) == os.path.getsize(s) and (
                        man.get(rel) == h or sha1(d) == h):
                    # (not in the manifest: the card's file is compared by content; reading is fast)
                    man[rel] = h
                    skipped += 1
                    continue
                os.makedirs(os.path.dirname(d), exist_ok=True)
                shutil.copyfile(s, d)
                man[rel] = h
                copied += 1
                print(f"  copied {rel}")
                json.dump(man, open(MANIFEST, "w"), indent=0)
    if saves:
        for dirpath, _, files in os.walk(os.path.join(src, "Saves")):
            for f in files:
                s = os.path.join(dirpath, f)
                rel = os.path.relpath(s, src)
                d = os.path.join(card, rel)
                if not os.path.exists(d):
                    os.makedirs(os.path.dirname(d), exist_ok=True)
                    shutil.copyfile(s, d)
                    print(f"  new save {rel}")
    json.dump(man, open(MANIFEST, "w"), indent=0)
    print(f"{copied} files copied, {skipped} unchanged")
    return 0


if __name__ == "__main__":
    sys.exit(main())
