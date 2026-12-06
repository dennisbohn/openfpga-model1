#!/bin/sh
# z80u with two programs (DUAL) against two tv80s (sim/z80u/tb_z80dual.sv): each program's writes equal.
#   tools/sim_z80dual.sh [seedA seedB] [+irq=N] [+clocks=N]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
a=${1:-1}; b=${2:-2}
[ $# -ge 2 ] && shift 2
python tools/z80u_ucode.py > /dev/null
mkdir -p build/sim/z80u
for s in $a $b; do python tools/z80u_stress.py ${COUNT:-8000} $s build/sim/z80u/stress_$s.bin $STRESS_OPT > /dev/null; done
Z=third_party/sega-model1-mister/rtl/cpu/tv80
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER -Wno-CASEX -Wno-CASEINCOMPLETE --no-assert-case \
        --top-module tb_z80dual -Mdir build/sim/z80u/obj_dual $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v \
        rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv sim/z80u/tb_z80dual.sv \
        > build/sim/z80u/build_dual.log 2>&1 || { grep -E '%Error' -A4 build/sim/z80u/build_dual.log | head -40; exit 1; }
    build/sim/z80u/obj_dual/Vtb_z80dual +prog0=build/sim/z80u/stress_$a.bin +prog1=build/sim/z80u/stress_$b.bin $*
" | grep -v -E "^- "
