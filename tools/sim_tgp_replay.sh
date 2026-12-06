#!/bin/sh
# Replay MAME's coprocessor traffic of a played game through our coprocessor and compare every
# answer (sim/tgp/tb_tgp_replay.sv). The traffic is recorded with
#   GAME=vf LOG_FRAMES=12000 sh tools/mame_run.sh tools/mame/copro_log.lua
# and the image comes from  python tools/gamefile.py vf --image mame/roms/vf.
#   GAME=vf sh tools/sim_tgp_replay.sh [+max=N] [+stop=N] [+log=FILE]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
game=${GAME:-vf}
run=mamerun; [ "$game" = vr ] || run=mamerun_$game
mkdir -p build/sim/tgp
ref=third_party/sega-model1-mister/rtl
V=$ref/video
Z=$ref/cpu/tv80
T=rtl/tgp            # the coprocessor: our copy of the MiSTer core's (2026-11-29), its divider still the core's
MB="$T/mb86233_pkg.sv $T/tgp_fp_mul.sv $T/tgp_fp_add.sv $ref/tgp/fp_div.sv $T/mb86233_alu.sv $T/mb86233_agu.sv $T/mb86233_seq.sv \
  $T/mb86233_regs.sv $T/mb86233_mem.sv $T/mb86233_dec.sv $T/mb86233_xfer.sv $T/mb86233_core.sv $T/m1_tgp.sv"
srcs="$MB rtl/m1/m1_ram.sv rtl/m1/m1_sndrom.sv rtl/m1/m1_sys.sv \
  $V/m1_tile_decode.sv $V/m1_tile_fetch.sv $V/m1_tile_mixer.sv $V/m1_video_timing.sv $V/m1_palette.sv $V/m1_video.sv \
  $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v $ref/io/m1_ioz80.sv \
  rtl/m1/m1_copro_ifx.sv rtl/m1/m1_resamp.sv rtl/dsb/mpeg_l2_pkg.sv rtl/dsb/mpeg_l2.sv rtl/dsb/m1_dsb.sv $ref/io/m1_sound_usart.sv sim/tgp/tb_tgp_replay.sv"
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        -DNO_SOUND -DM1_EXT_BUS --top-module tb_tgp_replay -Mdir ${OBJ:-build/sim/tgp/obj} $srcs > build/sim/tgp/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/tgp/build.log | head -60; exit 1; }
    ${OBJ:-build/sim/tgp/obj}/Vtb_tgp_replay +log=build/$run/copro.txt +img=build/image/$game.img $*
" | grep -v -E "^- " | tee build/sim/tgp/run.log | tail -30
