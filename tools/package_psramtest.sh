#!/bin/sh
# Assemble the SD card layout of the PSRAM test build in build/sdcard_psramtest/, in the layout
# tools/package.sh makes for the core, but as a core and platform of its own so that it does not
# replace the Model 1 core on the card:
#   Cores/Chainy.PSRAMTest/           core JSONs (no data slot), bitstream.rbf_r, icon.bin, info.txt
#   Platforms/psramtest.json          platform "PSRAM Test"
#   Platforms/_images/psramtest.bin   platform image (the Model 1 one)
# Copy the contents of build/sdcard_psramtest/ onto the root of the Pocket's SD card.
#   tools/build_psramtest.sh && tools/package_psramtest.sh
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
core="$root/core"
out="$root/build/sdcard_psramtest"
name="Chainy.PSRAMTest"

[ -f "$root/build/psram/bitstream.rbf_r" ] || { echo "build/psram/bitstream.rbf_r is missing: run tools/build_psramtest.sh"; exit 1; }
[ -f "$core/dist/icon.bin" ] || python "$root/tools/pocket_images.py"

rm -rf "$out"
mkdir -p "$out/Cores/$name" "$out/Platforms/_images"
for f in audio.json interact.json variants.json video.json; do
    cp "$core/$f" "$out/Cores/$name/"
done
cp "$core/dist/icon.bin" "$out/Cores/$name/"
cp "$root/build/psram/bitstream.rbf_r" "$out/Cores/$name/"
cp "$core/dist/platforms/_images/segamodel1.bin" "$out/Platforms/_images/psramtest.bin"

python - "$out" "$name" <<'EOF'
import json, os, sys
out, name = sys.argv[1], sys.argv[2]
cdir = os.path.join(out, "Cores", name)
def dump(path, obj):
    with open(path, "w", newline="\n") as f:
        json.dump(obj, f, indent=4)
        f.write("\n")
dump(os.path.join(cdir, "core.json"), {"core": {
    "magic": "APF_VER_1",
    "metadata": {
        "platform_ids": ["psramtest"],
        "shortname": "PSRAMTest",
        "description": "PSRAM burst test for the Model 1 core",
        "author": "Chainy",
        "url": "",
        "version": "0.1.0",
        "date_release": "2026-11-15"},
    "framework": {
        "target_product": "Analogue Pocket",
        "version_required": "1.1",
        "sleep_supported": False,
        "dock": {"supported": True, "analog_output": False},
        "hardware": {"link_port": False, "cartridge_adapter": -1}},
    "cores": [{"name": "default", "id": 0, "filename": "bitstream.rbf_r"}]}})
dump(os.path.join(cdir, "data.json"), {"data": {"magic": "APF_VER_1", "data_slots": []}})
# only the eight keycodes Analogue lists (pad_btn_a/b/x/y, pad_trig_l/r, pad_btn_start/select);
# the d-pad (phase left/right, capture up/down) reaches the core without a mapping
keys = [("Restart test", "pad_btn_a"), ("Park 1/2 s", "pad_btn_b"),
        ("Write latency -1", "pad_trig_l"), ("Write latency +1", "pad_trig_r"),
        ("Other chip", "pad_btn_select"), ("Sweep again", "pad_btn_start")]
dump(os.path.join(cdir, "input.json"), {"input": {"magic": "APF_VER_1", "controllers": [{
    "type": "default",
    "mappings": [{"id": i, "name": n, "key": k} for i, (n, k) in enumerate(keys)]}]}})
with open(os.path.join(cdir, "info.txt"), "w", newline="\n") as f:
    f.write("PSRAM burst test for the Sega Model 1 core (development build).\n"
            "Sweeps the PSRAM clock phase and read capture, then tests both chips forever.\n")
dump(os.path.join(out, "Platforms", "psramtest.json"), {"platform": {
    "category": "Others", "name": "PSRAM Test", "year": 2026, "manufacturer": "Chainy"}})
EOF

echo "SD card layout in $out:"
find "$out" -type f | sed "s|^$out/|  |" | sort
