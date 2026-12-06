#!/bin/sh
# The input helper against Virtua Racing's table (sim/inlayer/tb_inlayer.sv). Verilator in Docker.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/inlayer.py
mkdir -p build/sim/inlayer
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_inlayer -Mdir build/sim/inlayer/obj rtl/m1/m1_inlayer.sv sim/inlayer/tb_inlayer.sv \
        > build/sim/inlayer/build.log 2>&1 || { grep -E '%Error' -A4 build/sim/inlayer/build.log | head -40; exit 1; }
    build/sim/inlayer/obj/Vtb_inlayer" | grep -v -E "^- "
