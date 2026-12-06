#!/bin/sh
# The sound board with fx68k and with m68u side by side on the same input, compared on every
# clock (sim/m68u/tb_board2.sv).
#   tools/sim_board2.sh [+rx=FILE] [+seconds=S] [+lat=N] [+raw=FILE] [+keep=1]
#   IACK_VPA=1 tools/sim_board2.sh ...    both boards without DTACK in the interrupt acknowledge
# The input is recorded once from the whole system (the bytes the V60 sends the board):
#   NOSOUND=1 sh tools/sim_m1sys.sh +frames=1050 +coin=400
#   cp build/sim/m1sys/sound_rx.txt build/m68u/sound_rx.txt
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
python tools/m68u_ucode.py
python tools/mister_sound.py > /dev/null
[ -f build/image/vr.img ] || python tools/make_image.py
out=build/sim/board2${IACK_VPA:+_vpa}
mkdir -p $out
S=third_party/sega-model1-mister/rtl/sound
srcs="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv $S/m2_i8251.sv $(ls $S/jt12/*.v | tr '\n' ' ') \
  $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m1_mpcm_pair.sv \
  rtl/m1/m2_sound_board_pair.sv rtl/m1/m2_sound_board_m68u.sv rtl/m68u/m68u.sv sim/m68u/tb_board2.sv"
defs=""
if [ -n "$IACK_VPA" ]; then
    # board A: the pair board with fx68k and the same change (no DTACK in the acknowledge),
    # derived here for the simulation only
    defs="-DIACK_VPA"
    sed -e 's/module m2_sound_board_pair #(/module m2_sound_board_fxvpa #(/'         -e 's/          if (as \&\& ds) begin/          if (as \&\& ds \&\& !iack) begin/'         rtl/m1/m2_sound_board_pair.sv > $out/m2_sound_board_fxvpa.sv
    grep -q "as && ds && !iack" $out/m2_sound_board_fxvpa.sv || { echo "the board is not as it was"; exit 1; }
    srcs="$srcs $out/m2_sound_board_fxvpa.sv"
fi
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-BLKANDNBLK -Wno-ALWCOMBORDER --no-assert-case \
        -I$S/jt12 $defs --top-module tb_board2 -Mdir $out/obj $srcs > $out/build.log 2>&1 \
        || { grep -E '%Error' -A4 $out/build.log | head -60; exit 1; }
    mkdir -p /tmp/run && cp $S/fx68k/microrom.mem $S/fx68k/nanorom.mem /tmp/run/ && ln -s /work/build /work/rtl /tmp/run/
    cd /tmp/run && /work/$out/obj/Vtb_board2 $*
" | grep -v -E "^- " | tee $out/run.log | tail -${TAIL:-20}
