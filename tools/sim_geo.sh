#!/bin/sh
# The geometry microprogram (tools/geo_ucode.py) on the float engine in Verilator (Docker), on
# the jobs of one MAME frame, against the hardware-shaped model's records.
#   tools/sim_geo.sh [frame directory] [+lat=N]
# The frame directory comes from tools/mame/dump_render.lua (default build/mamerun/render/5312,
# the heaviest list of the attract mode).
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
frame=build/mamerun/render/5312
case "$1" in +*|"") ;; *) frame=$1; shift ;; esac
python tools/geo_ucode.py
python sim/geo/gen_geo.py "$frame" $DIRECT
ref=third_party/sega-model1-mister/rtl
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_geo -Mdir build/sim/geo/obj \
        $ref/tgp/fp_mul.sv $ref/tgp/fp_div.sv $ref/video/fp_to_int.sv \
        rtl/fpe/fpe_add.sv rtl/fpe/fpe_sqrt.sv rtl/fpe/fpe_mul.sv rtl/fpe/fpe.sv sim/geo/tb_geo.sv > build/sim/geo/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/geo/build.log | head -40; exit 1; }
    build/sim/geo/obj/Vtb_geo $*
" | grep -v -E "^- "
python sim/geo/gen_geo.py --check
