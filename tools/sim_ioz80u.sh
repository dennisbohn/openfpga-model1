#!/bin/sh
# The I/O board with tv80s and with z80u side by side on the real firmware
# (sim/z80u/tb_ioz80x2.sv): the Z80's pins and all board outputs compared on every clock.
#   tools/sim_ioz80u.sh [firmware] [+clocks=N] [+io2=1]
#       firmware: default mame/roms/vr/epr-14869.25 (Virtua Fighter: mame/roms/vf/epr-14869b.25)
#   CEN="1 4" tools/sim_ioz80u.sh ...     the Z80's enables per clock (default "16 297")
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
local=${M1_LOCAL:-$(cd "$root/.." && pwd)/openfpga-model1-local}   # MAME, ROM sets, references (outside the repository)
cd "$root"
fw=${1:-$local/mame/roms/vr/epr-14869.25}
[ $# -gt 0 ] && shift
set -- $* ; args="$*"
set -- ${CEN:-16 297}
python tools/z80u_ucode.py > /dev/null
python tools/z80u_board.py > /dev/null
obj=build/sim/z80u/obj_io_$1_$2
mkdir -p build/sim/z80u
# (the container sees the repository only: the firmware is copied in)
cp "$fw" build/sim/z80u/fw_io.bin && fw=build/sim/z80u/fw_io.bin
Z=third_party/sega-model1-mister/rtl/cpu/tv80
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER -Wno-CASEX -Wno-CASEINCOMPLETE --no-assert-case \
        -GCEN_NUM=$1 -GCEN_DEN=$2 \
        --top-module tb_ioz80x2 -Mdir $obj $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v \
        third_party/sega-model1-mister/rtl/io/m1_ioz80.sv rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv rtl/m1/m1_ioz80_u.sv sim/z80u/tb_ioz80x2.sv \
        > build/sim/z80u/build_io.log 2>&1 || { grep -E '%Error' -A4 build/sim/z80u/build_io.log | head -40; exit 1; }
    $obj/Vtb_ioz80x2 +fw=$fw $args
" | grep -v -E "^- " | tee build/sim/z80u/run_io.log
