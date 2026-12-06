#!/bin/sh
# rtl/m1/m1_lever.sv (the thrust lever of the games with flight controls) in Verilator (Docker): sim/lever/tb_lever.sv.
#   tools/sim_lever.sh
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p build/sim/lever
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_lever -Mdir build/sim/lever/obj \
        rtl/m1/m1_lever.sv sim/lever/tb_lever.sv > build/sim/lever/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/lever/build.log | head -40; exit 1; }
    build/sim/lever/obj/Vtb_lever
" | grep -v -E "^- "
