#!/bin/sh
# Run the MiSTer core's two MultiPCM chips and the shared pair (rtl/m1/m1_mpcm_pair.sv) side by
# side in Verilator and compare them on every clock (sim/mpcm2/tb_mpcm2.sv).
#   tools/sim_mpcm2.sh [+log=FILE] [+lat=N] [+latrnd=1] [+clocks=N] [+raw=FILE]
# The default log, build/sim/m1sys/pcm_writes.txt, is written by tools/sim_m1sys.sh (the sound
# program's own writes); tools/mpcm_stress.py makes random ones. The sample ROMs are read from
# build/image/vr.img.
#
# NOTE: since the pair has MAME's level (128 steps with their slew), pan table, mix and LFO, its
# sample outputs no longer equal m2_multipcm's, by design; what still agrees here is the
# register interface and the ROM requests. The outputs are checked against MAME's arithmetic
# by tools/sim_pair_replay.sh.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[ -f build/image/vr.img ] || python tools/make_image.py
mkdir -p build/sim/mpcm2
S=third_party/sega-model1-mister/rtl/sound
srcs="$S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m1_mpcm_pair.sv sim/mpcm2/tb_mpcm2.sv"
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        --top-module tb_mpcm2 -Mdir build/sim/mpcm2/obj $srcs > build/sim/mpcm2/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/mpcm2/build.log | head -60; exit 1; }
    build/sim/mpcm2/obj/Vtb_mpcm2 $*
" | grep -v -E "^- " | tee build/sim/mpcm2/run.log | tail -${TAIL:-30}
