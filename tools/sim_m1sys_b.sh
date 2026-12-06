#!/bin/sh
# Run the stage 1 system (rtl/m1/m1_sys.sv: V60, memory map, I/O board, 2D layer) from reset
# in Verilator and write its pictures (sim/m1sys/tb_m1sys.sv).
#   tools/sim_m1sys.sh [+frames=N] [+every=K] [+lat=N]
# The pictures land in build/sim/m1sys/; compare one with MAME's:
#   python tools/frame_cmp.py build/sim/m1sys/frame_240.ppm build/ref/vr_frame240.png
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# NOGEN=1: the microprograms as they are (for runs in parallel: one must not rewrite a .mem
# file while another simulation loads it)
if [ -z "$NOGEN" ]; then
    python tools/v60u_ucode.py
    python tools/geo_ucode.py > /dev/null
    python tools/g3d_sortedge_ucode.py > /dev/null
fi
[ -f build/image/vr.img ] || python tools/make_image.py
mkdir -p build/sim/m1sys
ref=third_party/sega-model1-mister/rtl
V=$ref/video
Z=$ref/cpu/tv80
T=rtl/tgp            # the coprocessor: our copy of the MiSTer core's (2026-11-29), its divider still the core's
MB="$T/mb86233_pkg.sv $T/tgp_fp_mul.sv $T/tgp_fp_add.sv $ref/tgp/fp_div.sv $T/mb86233_alu.sv $T/mb86233_agu.sv $T/mb86233_seq.sv \
  $T/mb86233_regs.sv $T/mb86233_mem.sv $T/mb86233_dec.sv $T/mb86233_xfer.sv $T/mb86233_core.sv $T/m1_tgp.sv"
S=$ref/sound
SND="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv $S/m2_i8251.sv $(ls $S/jt12/*.v | tr '\n' ' ') \
  $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m1_mpcm_pair.sv rtl/m1/m2_sound_board_pair.sv $ref/io/m1_sound_usart.sv"
# fx68k reads its two ROMs from the directory the simulation runs in
cp $S/fx68k/microrom.mem $S/fx68k/nanorom.mem rtl/g3d/g3d_sortedge_ucode.mem .
trap 'rm -f microrom.mem nanorom.mem g3d_sortedge_ucode.mem' EXIT
# the 3D layer
G=rtl/g3d
G3D="$ref/video/fp_to_int.sv rtl/fpe/fpe_add.sv rtl/fpe/fpe_sqrt.sv rtl/fpe/fpe_mul.sv rtl/fpe/fpe.sv   $G/g3d_tdpram.sv $G/g3d_rdq.sv $G/g3d_walker.sv $G/g3d_eport.sv $G/g3d_colour.sv $G/g3d_geo.sv $G/g3d_sortedge.sv   $G/g3d_rowfill.sv $G/g3d_top.sv $G/g3d_mem.sv"
# NOSOUND=1: the system without the sound board
defs=""; [ -n "$NOSOUND" ] && defs="-DNO_SOUND"
# REALPS=1: the PSRAMs through rtl/psram/psram_burst.sv and sim/psram's chip model
if [ -n "$REALPS" ]; then
    defs="$defs -DREAL_PSRAM -Wno-MULTIDRIVEN"
    G3D="$G3D rtl/psram/psram_burst.sv sim/psram/psram_pkg.sv sim/psram/psram_model.sv sim/psram/psram_board.sv"
fi
obj=${OBJ:-build/sim/m1sys/obj}
[ -n "$SNDSRAM" ] && defs="$defs -DSND_SRAM"
# IOZ80U=1: the I/O board with z80u (rtl/z80u), as the Pocket build has it (default: tv80s)
if [ -n "$IOZ80U" ]; then
    defs="$defs -DM1_IO_Z80U"
    srcs_extra="rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv rtl/m1/m1_ioz80_u.sv"
fi
# M68U=1: the sound board with m68u, as the Pocket build has it (default: fx68k)
if [ -n "$M68U" ]; then
    defs="$defs -DM1_SOUND_M68U"
    SND="$SND rtl/m68u/m68u.sv rtl/m1/m2_sound_board_m68u.sv"
fi
# LOG=1: with the recorder (rtl/m1/m1_log.sv); its ring is written to build/sim/m1sys/log_<tag>.bin
[ -n "$LOG" ] && defs="$defs -DM1_LOG"
srcs="$MB $SND $G3D rtl/v60u/v60u.sv rtl/m1/m1_ram.sv rtl/m1/m1_sndrom.sv rtl/m1/m1_log.sv rtl/m1/m1_cheat.sv rtl/m1/m1_testkey.sv rtl/m1/m1_sys.sv \
  $V/m1_tile_decode.sv $V/m1_tile_fetch.sv $V/m1_tile_mixer.sv $V/m1_video_timing.sv $V/m1_palette.sv $V/m1_video.sv \
  $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v $ref/io/m1_ioz80.sv \
  rtl/m1/m1_copro_ifx.sv rtl/m1/m1_resamp.sv rtl/dsb/mpeg_l2_pkg.sv rtl/dsb/mpeg_l2.sv rtl/dsb/m1_dsb.sv $srcs_extra sim/m1sys/tb_m1sys.sv"
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        -I$S/jt12 $defs --top-module tb_m1sys -Mdir $obj $srcs > ${BUILDLOG:-build/sim/m1sys/build.log} 2>&1 \
        || { grep -E '%Error' -A4 ${BUILDLOG:-build/sim/m1sys/build.log} | head -60; exit 1; }
    $obj/Vtb_m1sys $*
" | grep --line-buffered -v -E "^- " | tee ${RUNLOG:-build/sim/m1sys/run.log} | tail -${TAIL:-30}
