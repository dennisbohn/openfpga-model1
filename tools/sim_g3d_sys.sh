#!/bin/sh
# The 3D layer with its memories (rtl/g3d/g3d_top.sv, g3d_mem.sv, two rtl/psram/psram_burst.sv
# against the chip model of sim/psram) in Verilator (Docker) on one MAME frame; D's picture
# against render_ref.py's 3D layer.
#   tools/sim_g3d_sys.sh [frame directory] [+sd=N]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
frame=build/mamerun/render/5312
case "$1" in +*|"") ;; *) frame=$1; shift ;; esac
mkdir -p build/sim/g3d_sys
# the polygon ROM of the frame's game: a frame dumped in build/mamerun_<game>/ needs build/image/<game>.img
# (without G3D_IMG, tools/geo_ref.py's PolyRom takes Virtua Racing's ROM - a Star Wars frame then walks VR's
# polygons and never finishes; that cost an afternoon on 2026-11-22)
if [ -z "$G3D_IMG" ]; then
    case "$frame" in
        *mamerun_*) g=$(echo "$frame" | sed 's|.*mamerun_\([a-z0-9]*\).*|\1|'); [ -f "build/image/$g.img" ] && export G3D_IMG=build/image/$g.img ;;
    esac
fi
echo "polygon ROM: ${G3D_IMG:-Virtua Racing (vr.zip)}"
# +p0free for a game with configuration bit 5 (its polygon ROM leaves PSRAM 0's last 4 MB to the 3D layer)
p0=""
case "$frame" in
    *mamerun_*) g=$(echo "$frame" | sed 's|.*mamerun_\([a-z0-9]*\).*|\1|')
        if [ -f "games/$g/roms.json" ] && python tools/gamefile.py "$g" --config-bit 5; then p0="+p0free"; fi ;;
esac
# NOP0FREE=1: without it all the same (to compare)
[ -n "$NOP0FREE" ] && p0=""
[ -n "$p0" ] && echo "PSRAM 0's last 4 MB: the 3D layer's (+p0free)"
# NOGEN=1: the microprograms as they are (another simulation may be reading them)
if [ -z "$NOGEN" ]; then
    python tools/geo_ucode.py > /dev/null
    python tools/g3d_sortedge_ucode.py > /dev/null
fi
G3D_OUT=build/sim/g3d_sys python sim/g3d/gen_chain.py "$frame"
ref=third_party/sega-model1-mister/rtl
G=rtl/g3d
P=sim/psram
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        -Wno-MULTIDRIVEN -Wno-BLKANDNBLK --top-module tb_g3d_sys -Mdir build/sim/g3d_sys/obj \
        $ref/tgp/fp_mul.sv $ref/tgp/fp_div.sv $ref/video/fp_to_int.sv \
        rtl/fpe/fpe_add.sv rtl/fpe/fpe_sqrt.sv rtl/fpe/fpe_mul.sv rtl/fpe/fpe.sv \
        $G/g3d_tdpram.sv $G/g3d_rdq.sv $G/g3d_walker.sv $G/g3d_eport.sv $G/g3d_colour.sv $G/g3d_geo.sv \
        $G/g3d_sortedge.sv $G/g3d_rowfill.sv $G/g3d_top.sv $G/g3d_mem.sv \
        rtl/psram/psram_burst.sv $P/psram_pkg.sv $P/psram_model.sv $P/psram_board.sv \
        rtl/m1/m1_log.sv sim/g3d/tb_g3d_sys.sv > build/sim/g3d_sys/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/g3d_sys/build.log | head -40; exit 1; }
    build/sim/g3d_sys/obj/Vtb_g3d_sys $p0 $*
" | grep -v -E "^- "
G3D_OUT=build/sim/g3d_sys python sim/g3d/gen_chain.py --check
