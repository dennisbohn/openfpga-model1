#!/bin/sh
# The two float adders (rtl/fpe/fpe_add.sv - its align shift is a multiplication - and rtl/tgp/tgp_fp_add.sv)
# against the MiSTer core's fp_add they were made from, in Verilator (Docker): sim/fpadd/tb_fpadd_eq.sv.
#   tools/sim_fpadd.sh [+n=N] [+seed=N]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/make_fpe_add.py > /dev/null
mkdir -p build/sim/fpadd
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH --top-module tb_fpadd_eq -Mdir build/sim/fpadd/obj \
        third_party/sega-model1-mister/rtl/tgp/fp_add.sv rtl/fpe/fpe_add.sv rtl/tgp/tgp_fp_add.sv sim/fpadd/tb_fpadd_eq.sv > build/sim/fpadd/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/fpadd/build.log | head -40; exit 1; }
    build/sim/fpadd/obj/Vtb_fpadd_eq $*
" | grep -v -E "^- "
