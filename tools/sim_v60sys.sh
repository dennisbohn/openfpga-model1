#!/bin/sh
# Run v60u on the real Virtua Racing program against MAME's reference, instruction by
# instruction (sim/v60sys/tb_v60sys.sv), and show what MAME executed around the place where
# the two part.
#   tools/sim_v60sys.sh [+max=N] [+trace=N] [+lat=N]
# Another game: GAME=vf for the reference's two steps, then REFDIR=build/v60ref_vf sh tools/sim_v60sys.sh +ref=build/v60ref_vf
# The reference is made once:
#   REF_FRAMES=280 sh tools/mame_run.sh tools/mame/v60_ref.lua -debug -debugger none
#   python tools/v60_ref_prep.py
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/v60u_ucode.py
mkdir -p build/sim/v60sys
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL \
        --top-module tb_v60sys -Mdir build/sim/v60sys/obj \
        rtl/v60u/v60u.sv sim/v60sys/tb_v60sys.sv > build/sim/v60sys/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/v60sys/build.log | head -40; exit 1; }
    build/sim/v60sys/obj/Vtb_v60sys $*
" | grep -v -E "^- " | tee build/sim/v60sys/run.log | tail -${TAIL:-12}
at=$(sed -n -E 's/^(FAIL|TRAP) at ([0-9]+).*/\2/p' build/sim/v60sys/run.log | head -1)
if [ -n "$at" ]; then
    from=$((at > 6 ? at - 6 : 1))
    echo "MAME's instructions $from to $((at + 2)) (the last one compared is $at):"
    sed -n "${from},$((at + 3))p;$((at + 4))q" ${REFDIR:-build/v60ref}/text.txt
fi
