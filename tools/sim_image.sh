#!/bin/sh
# rtl/m1/m1_image.sv and rtl/psram/psram_copy.sv in Verilator (Docker), sim/image/tb_image.sv: a game's image as the plain
# 44 MB file and as the packed one (tools/build_roms.py) must leave the same memory, one after the other as with "Load
# Game", and leave the saves alone. Needs the games' MAME sets. About a minute and a half for all games.
#   tools/sim_image.sh ROMS [game ...]       ROMS: a folder with the sets (zips or folders); games: vr vformula vf swa wingwar
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
roms=$(cd "$1" && pwd); shift
cd "$root"
games=${*:-"vr vformula vf swa wingwar"}
t=build/sim/image
mkdir -p $t
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); roms=$(cygpath -m "$roms"); else mount=$root; fi
python - "$roms" $t $games <<'PY'
import json, os, sys
sys.path.insert(0, "tools")
import build_roms, gamefile
roms, out, games = sys.argv[1], sys.argv[2], sys.argv[3:]
places = [os.path.join(roms, d) for d in sorted(os.listdir(roms))]
src = build_roms.Sources([p for p in places if os.path.isdir(p) or p.endswith(".zip")])
for g in games:
    m1g = os.path.join(out, g + ".m1g")
    with open(m1g, "wb") as f:
        f.write(gamefile.pack(json.load(open(f"games/{g}/roms.json", encoding="utf-8"))))
    title, img, missing = build_roms.build(m1g, src)
    assert not missing, (title, missing)
    packed = build_roms.pack(img)
    assert build_roms.unpack(packed) == img, title
    open(os.path.join(out, g + ".plain"), "wb").write(img)
    open(os.path.join(out, g + ".packed"), "wb").write(packed)
PY
MSYS_NO_PATHCONV=1 docker run --rm --cpus 5 -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -O3 -j 2 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-BLKSEQ --top-module tb_image \
        -Mdir /tmp/obj rtl/m1/m1_image.sv rtl/psram/psram_copy.sv sim/image/tb_image.sv > $t/build.log 2>&1 \
        || { grep -E '%Error' -A4 $t/build.log | head -40; exit 1; }
    for g in $games; do /tmp/obj/Vtb_image +plain=$t/\$g.plain +packed=$t/\$g.packed > $t/\$g.log 2>&1 & done; wait"
for g in $games; do grep -v "^- " $t/$g.log; rm -f $t/$g.plain $t/$g.packed; done
for g in $games; do grep -q "^PASS" $t/$g.log || exit 1; done
