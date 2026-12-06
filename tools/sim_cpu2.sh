#!/bin/sh
# fx68k and m68u side by side on random programs (sim/m68u/tb_cpu2.sv, tools/m68u_stress.py).
#   tools/sim_cpu2.sh [seeds] [+clocks=N] [+nowait=1]     default seeds "1 2 3"
# Every seed is a different program of 6000 random instructions; the run prints PASS or the first
# clock on which the two differ.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
seeds=${1:-"1 2 3"}
[ $# -gt 0 ] && shift
python tools/m68u_ucode.py
mkdir -p build/sim/cpu2
S=third_party/sega-model1-mister/rtl/sound/fx68k
runs=""
for s in $seeds; do
    python tools/m68u_stress.py ${COUNT:-6000} $s build/sim/cpu2/stress_$s.bin > /dev/null
    runs="$runs echo seed $s; /work/build/sim/cpu2/obj/Vtb_cpu2 +prog=build/sim/cpu2/stress_$s.bin $*;"
done
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        --top-module tb_cpu2 -Mdir build/sim/cpu2/obj $S/fx68k.sv $S/fx68kAlu.sv $S/uaddrPla.sv rtl/m68u/m68u.sv sim/m68u/tb_cpu2.sv \
        > build/sim/cpu2/build.log 2>&1 || { grep -E '%Error' -A4 build/sim/cpu2/build.log | head -40; exit 1; }
    mkdir -p /tmp/run && cp $S/microrom.mem $S/nanorom.mem /tmp/run/ && ln -s /work/build /work/rtl /tmp/run/
    cd /tmp/run
    $runs
" | grep -v -E "^- " | tee build/sim/cpu2/run.log
