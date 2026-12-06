#!/bin/sh
# The 2D layers alone on MAME memory dumps (sim/video/tb_video.sv) against tools/video_ref.py.
#   tools/sim_video.sh DIR FRAME [+full]      (dumps: tools/mame/dump_mem.lua, DUMP_FRAME=N)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
dir=$1; n=$2; shift 2
mkdir -p build/sim/video
V=third_party/sega-model1-mister/rtl/video
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE \
        --top-module tb_video -Mdir build/sim/video/obj \
        $V/m1_tile_decode.sv $V/m1_tile_fetch.sv $V/m1_tile_mixer.sv $V/m1_video_timing.sv $V/m1_palette.sv $V/m1_video.sv \
        sim/video/tb_video.sv > build/sim/video/build.log 2>&1 || { grep -E '%Error' -A4 build/sim/video/build.log | head -30; exit 1; }
    build/sim/video/obj/Vtb_video +dir=$dir +frame=$n $*
" | grep -v -E "^- "
python tools/video_ref.py "$dir" "$n" build/sim/video/frame.ppm
