#!/bin/sh
# Build the geometry microprogram and its test (a real display list, the real polygon ROM),
# run the float engine on it in Verilator (Docker) and compare its quads with the reference
# model's.
#   tools/sim_fpe.sh [+lat=N]
# Needs the ROM set mame/roms/vr and a display list from MAME:
#   sh tools/mame_run.sh tools/mame/dump_lists.lua
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
local=${M1_LOCAL:-$(cd "$root/.." && pwd)/openfpga-model1-local}   # MAME, ROM sets, references (outside the repository)
cd "$root"
list=${DLIST:-build/mamerun/dlist_5312.bin}
python tools/fpe_ucode.py
python sim/fpe/gen_test.py "$local/mame/roms/vr" "$list"
ref=third_party/sega-model1-mister/rtl
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_fpe -Mdir build/sim/fpe/obj \
        $ref/tgp/fp_mul.sv $ref/tgp/fp_div.sv $ref/video/fp_to_int.sv \
        rtl/fpe/fpe_add.sv rtl/fpe/fpe_sqrt.sv rtl/fpe/fpe_mul.sv rtl/fpe/fpe.sv sim/fpe/tb_fpe.sv > build/sim/fpe/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/fpe/build.log | head -40; exit 1; }
    build/sim/fpe/obj/Vtb_fpe $*
" | grep -v -E "^- "
python sim/fpe/gen_test.py --check
