#!/bin/sh
# One chip of rtl/m1/m1_mpcm_pair.sv against MAME's arithmetic (the MiSTer core's transcription
# of gew.cpp, third_party/sega-model1-mister/sim/sound/multipcm_ref.h, with the exact
# pitch step), on a random register stream: sim/mpcm2/tb_pair_replay.cpp.
# The LFO (vibrato, tremolo) is on. One known difference is taken out of the comparison and
# counted: a voice keyed on and keyed off again before its first sample steps its LFOs once in
# MAME and not in the pair (silent either way).
#   DUMP_FROM=s DUMP_TO=s   every sample and write of that window to <OUT>_dump.txt
#   CHIP=1|2 SECONDS=n LAT=n CE=n sh tools/sim_pair_replay.sh
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
ch=${CHIP:-1}
mkdir -p build/sim/pairreplay
S=third_party/sega-model1-mister
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work -e SYNTH=1 -e REF_RTL=1 -e REF_EXACTSTEP=1 \
    -e DUMP_FROM=${DUMP_FROM:--1} -e DUMP_TO=${DUMP_TO:--1} -e SECONDS=${SECONDS_RUN:-20} -e LAT=${LAT:-0} -e CE=${CE:-1} -e OUT=build/sim/pairreplay/ch$ch \
    --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --cc --exe --build -j 0 -O3 -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        -CFLAGS '-O2 -DCH=$ch -I/work/$S/sim/sound' --top-module m1_mpcm_pair -Mdir build/sim/pairreplay/obj$ch \
        $S/rtl/sound/m2_multipcm.sv rtl/m1/m1_mpcm_pair.sv sim/mpcm2/tb_pair_replay.cpp > build/sim/pairreplay/build$ch.log 2>&1 \
        || { grep -E '%Error|error' -A4 build/sim/pairreplay/build$ch.log | head -60; exit 1; }
    build/sim/pairreplay/obj$ch/Vm1_mpcm_pair
"
