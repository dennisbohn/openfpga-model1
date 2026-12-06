#!/bin/sh
# The music board's MPEG decoder (rtl/dsb/mpeg_l2.sv) in Verilator (Docker) against
# tools/mpeg_hw.py: FRAMES=N (default 12) frames from the stream's start, every sample pair.
#   tools/sim_mpeg.sh [+lat=N] [+pop=N]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
FRAMES=${FRAMES:-12}
mkdir -p build/sim/dsb
python tools/mpeg_hw.py rtl > /dev/null
python tools/mpeg_hw.py tbref "$FRAMES"
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_mpeg -Mdir build/sim/dsb/obj \
        rtl/dsb/mpeg_l2_pkg.sv rtl/dsb/mpeg_l2.sv sim/dsb/tb_mpeg.sv > build/sim/dsb/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/dsb/build.log | head -40; exit 1; }
    build/sim/dsb/obj/Vtb_mpeg $*
" | grep -v -E "^- "
