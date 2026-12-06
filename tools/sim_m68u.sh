#!/bin/sh
# Run m68u on the sound board's real program against MAME's reference, instruction by
# instruction (sim/m68u/tb_m68u.sv), and show what MAME executed around the place where the
# two part.
#   tools/sim_m68u.sh [+max=N] [+trace=N] [+vpaonly=1]
# The reference is made once:
#   REF_FRAMES=2400 PLAY="400:Coin 1:8,700:1 Player Start:8,900:1 Player Start:8,1100:1 Player Start:8,1300:P1 Pedal 1:1100:255" \
#       sh tools/mame_run.sh tools/mame/m68_ref.lua -debug -debugger none
#   python tools/m68_ref_prep.py
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/m68u_ucode.py
mkdir -p build/sim/m68u
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Werror-MULTIDRIVEN \
        --top-module tb_m68u -Mdir build/sim/m68u/obj \
        rtl/m68u/m68u.sv sim/m68u/tb_m68u.sv > build/sim/m68u/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/m68u/build.log | head -40; exit 1; }
    build/sim/m68u/obj/Vtb_m68u $*
" | tee build/sim/m68u/run.log | tail -${TAIL:-12}
at=$(sed -n -E 's/^(FAIL|TRAP) at ([0-9]+).*/\2/p' build/sim/m68u/run.log | head -1)
if [ -n "$at" ]; then
    from=$((at > 6 ? at - 6 : 0))
    echo "MAME's instructions $from to $((at + 2)) (the last one compared is $at):"
    sed -n "$((from + 1)),$((at + 3))p;$((at + 4))q" ${REFDIR:-build/m68ref}/text.txt
fi
