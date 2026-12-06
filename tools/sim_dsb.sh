#!/bin/sh
# The music board with its Z80 program from the game's image (sim/dsb/tb_dsb.sv).
#   tools/sim_dsb.sh [+rx=ms:hex,ms:hex] [+ms=N] [+img=FILE]
# the reference pairs first: python tools/mpeg_hw.py tbref2 <start> <end> [frames]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/z80u_ucode.py > /dev/null
python tools/mpeg_hw.py rtl > /dev/null
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-CASEINCOMPLETE --no-assert-case \
        --top-module tb_dsb -Mdir build/sim/dsb/obj_dsb rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv \
        rtl/dsb/mpeg_l2_pkg.sv rtl/dsb/mpeg_l2.sv rtl/dsb/m1_dsb.sv sim/dsb/tb_dsb.sv \
        > build/sim/dsb/build_dsb.log 2>&1 || { grep -E '%Error' -A4 build/sim/dsb/build_dsb.log | head -40; exit 1; }
    build/sim/dsb/obj_dsb/Vtb_dsb $*
" | grep -v -E "^- "
