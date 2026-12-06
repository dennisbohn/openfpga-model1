#!/bin/sh
# m1_cheat alone (sim/cheat/tb_cheat.sv) on a rules file, against the model in tools/cheats.py.
#   tools/sim_cheat.sh [build/image/<game>_cheats.bin] [+frames=N] [+seed=N]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
rules=${1:-build/image/wingwar_cheats.bin}; [ $# -gt 0 ] && shift
mkdir -p build/sim/cheat
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_cheat -Mdir build/sim/cheat/obj rtl/m1/m1_cheat.sv sim/cheat/tb_cheat.sv > build/sim/cheat/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/cheat/build.log | head -30; exit 1; }
    build/sim/cheat/obj/Vtb_cheat +rules=$rules $*
" | grep -v -E "^- " > build/sim/cheat/run.log
python tools/cheats.py --check "$rules" build/sim/cheat/run.log
