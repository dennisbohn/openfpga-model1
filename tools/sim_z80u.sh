#!/bin/sh
# tv80s and z80u side by side (sim/z80u/tb_z80x2.sv), pins compared on every clock.
#   tools/sim_z80u.sh [seeds] [+clocks=N] [+cen=0|1|2] [+irq=N] [+glitch=1] [+trace=1]
#       every seed is a random program (tools/z80u_stress.py, COUNT instructions, default 8000);
#       default seeds "1 2 3". The run prints PASS or the first clock on which the two differ,
#       and writes the opcodes that ran to build/sim/z80u/cover_<seed>.txt (tools/z80u_cover.py).
#   PROG=file tools/sim_z80u.sh x [+...]
#       a given 64 KB image instead (0000-7FFF read-only)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
seeds=${1:-"1 2 3"}
[ $# -gt 0 ] && shift
python tools/z80u_ucode.py > /dev/null
mkdir -p build/sim/z80u
Z=third_party/sega-model1-mister/rtl/cpu/tv80
runs=""
if [ -n "$PROG" ]; then
    runs="/work/build/sim/z80u/obj/Vtb_z80x2 +prog=$PROG $*;"
else
    for s in $seeds; do
        python tools/z80u_stress.py ${COUNT:-8000} $s build/sim/z80u/stress_$s.bin $STRESS_OPT > /dev/null
        runs="$runs echo seed $s; /work/build/sim/z80u/obj/Vtb_z80x2 +prog=build/sim/z80u/stress_$s.bin +seed=$s +cover=build/sim/z80u/cover_$s.txt $*;"
    done
fi
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER -Wno-CASEX -Wno-CASEINCOMPLETE --no-assert-case \
        --top-module tb_z80x2 -Mdir build/sim/z80u/obj $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v \
        rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv sim/z80u/tb_z80x2.sv \
        > build/sim/z80u/build.log 2>&1 || { grep -E '%Error' -A4 build/sim/z80u/build.log | head -40; exit 1; }
    $runs
" | grep -v -E "^- " | tee build/sim/z80u/run.log
