#!/bin/sh
# Synthesize one block alone for the Pocket's FPGA (5CEBA4F23C8, Quartus Prime Lite 18.1.1 in
# Docker) to measure its ALMs, block RAM, DSP blocks and Fmax. All ports except the clocks are
# virtual pins, so a block with more ports than the package has pins still fits.
#
#   tools/measure.sh <block>          build build/measure/<block>/ and print the result
#   tools/measure.sh list             the blocks this script knows
#   MEASURE_PERF=1 tools/measure.sh <block>   with the Pocket project's timing settings
#
# The blocks of the MiSTer core are read from third_party/sega-model1-mister; our own from rtl/.
# The result is printed by tools/measure_report.py (also: tools/measure_report.py --all).
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
ref=third_party/sega-model1-mister
image="raetro/quartus:pocket"
blk=$1

FP="$ref/rtl/tgp/fp_mul.sv $ref/rtl/tgp/fp_add.sv $ref/rtl/tgp/fp_div.sv"
MB="$ref/rtl/tgp/mb86233_pkg.sv $FP $ref/rtl/tgp/mb86233_alu.sv $ref/rtl/tgp/mb86233_agu.sv \
    $ref/rtl/tgp/mb86233_seq.sv $ref/rtl/tgp/mb86233_regs.sv $ref/rtl/tgp/mb86233_mem.sv \
    $ref/rtl/tgp/mb86233_dec.sv $ref/rtl/tgp/mb86233_xfer.sv $ref/rtl/tgp/mb86233_core.sv"
V=$ref/rtl/video
GEO="$V/m1_geometry.sv $V/m1_geo_walk.sv $V/m1_geo_clip.sv $V/m1_geo_planes.sv $V/m1_geo_xform.sv \
     $V/m1_geo_project.sv $V/m1_geo_recip.sv $V/m1_geo_det.sv $V/m1_geo_norm.sv $V/m1_geo_rsqrt.sv \
     $V/m1_geo_color.sv $V/m1_fp_pool.sv $V/fp_to_int.sv"
FILL="$V/m1_recip_rom.sv $V/m1_raster_div.sv $V/m1_raster_fill.sv"

# per block: top = top-level module, mhz = the clock asked for, clks = clock ports, srcs = sources
extra=""
params=""       # top-level parameters, NAME=VALUE
case "$blk" in
  list)
    sed -n 's/^  \([a-z0-9_]*\)) *top=.*/\1/p' "$0"; exit 0 ;;
  m1_tgp) top=m1_tgp; mhz=74.25; clks="clk ucode_clk"
    srcs="$MB $ref/rtl/tgp/m1_tgp.sv" ;;
  tgp_old) top=m1_tgp; mhz=40; clks="clk ucode_clk"       # the MiSTer core's coprocessor at the Pocket's 40 MHz
    srcs="$MB $ref/rtl/tgp/m1_tgp.sv" ;;
  tgp) top=m1_tgp; mhz=40; clks="clk ucode_clk"           # ours (rtl/tgp, 2026-11-29), the divider still the MiSTer core's
    T=rtl/tgp
    srcs="$T/mb86233_pkg.sv $T/tgp_fp_mul.sv $T/tgp_fp_add.sv $ref/rtl/tgp/fp_div.sv $T/mb86233_alu.sv $T/mb86233_agu.sv           $T/mb86233_seq.sv $T/mb86233_regs.sv $T/mb86233_mem.sv $T/mb86233_dec.sv $T/mb86233_xfer.sv $T/mb86233_core.sv           $T/m1_tgp.sv" ;;
  m1_video) top=m1_video; mhz=74.25; clks="clk"
    srcs="$V/m1_tile_decode.sv $V/m1_tile_fetch.sv $V/m1_tile_mixer.sv $V/m1_video_timing.sv $V/m1_palette.sv $V/m1_video.sv" ;;
  m2_sound_board) top=m2_sound_board; mhz=74.25; clks="clk"
    S=$ref/rtl/sound
    srcs="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv $S/m2_i8251.sv $(cd "$root" && ls $S/jt12/*.v | tr '\n' ' ') \
          $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv $S/m2_sound_board.sv"
    extra="$S/fx68k/microrom.mem $S/fx68k/nanorom.mem" ;;
  m1_sound_board) top=m2_sound_board; mhz=74.25; clks="clk"      # the board as the Pocket core has it
    S=$ref/rtl/sound
    srcs="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv $S/m2_i8251.sv $(cd "$root" && ls $S/jt12/*.v | tr '\n' ' ') \
          $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m2_sound_board.sv"
    extra="$S/fx68k/microrom.mem $S/fx68k/nanorom.mem"
    params="TICK_NUM=20 TICK_DEN=40" ;;
  m1_sound_board_pair) top=m2_sound_board_pair; mhz=74.25; clks="clk"   # ... with both MultiPCM in one m1_mpcm_pair
    S=$ref/rtl/sound
    srcs="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv $S/m2_i8251.sv $(cd "$root" && ls $S/jt12/*.v | tr '\n' ' ') \
          $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m1_mpcm_pair.sv rtl/m1/m2_sound_board_pair.sv"
    extra="$S/fx68k/microrom.mem $S/fx68k/nanorom.mem"
    params="TICK_NUM=20 TICK_DEN=40" ;;
  m1_sound_board_m68u) top=m2_sound_board_m68u; mhz=74.25; clks="clk"   # ... and with m68u for its 68000
    S=$ref/rtl/sound
    python "$root/tools/m68u_ucode.py" > /dev/null
    srcs="rtl/m68u/m68u.sv $S/m2_i8251.sv $(cd "$root" && ls $S/jt12/*.v | tr '\n' ' ') \
          $S/m1_ym_timer.sv $S/m2_multipcm.sv $S/m2_pcm_fetch.sv $S/m2_pcm_rate.sv rtl/m1/m1_mpcm_pair.sv rtl/m1/m2_sound_board_m68u.sv"
    extra="$(cd "$root" && ls rtl/m68u/*.mem | tr '\n' ' ')"
    params="TICK_NUM=20 TICK_DEN=40" ;;
  m68u) top=m68u; mhz=74.25; clks="clk"                           # the microprogrammed 68000 alone
    python "$root/tools/m68u_ucode.py" > /dev/null
    srcs="rtl/m68u/m68u.sv"
    extra="$(cd "$root" && ls rtl/m68u/*.mem | tr '\n' ' ')" ;;
  fx68k) top=fx68k; mhz=74.25; clks="clk"                         # the MiSTer core's 68000 alone
    S=$ref/rtl/sound
    srcs="$S/fx68k/fx68k.sv $S/fx68k/fx68kAlu.sv $S/fx68k/uaddrPla.sv"
    extra="$S/fx68k/microrom.mem $S/fx68k/nanorom.mem" ;;
  m2_multipcm) top=m2_multipcm; mhz=74.25; clks="clk"            # one original chip alone (the pair replaces two)
    srcs="$ref/rtl/sound/m2_multipcm.sv" ;;
  m1_mpcm_pair) top=m1_mpcm_pair; mhz=74.25; clks="clk"
    srcs="$ref/rtl/sound/m2_multipcm.sv rtl/m1/m1_mpcm_pair.sv" ;;
  s32_v60) top=s32_v60; mhz=30; clks="clk"
    C=$ref/rtl/cpu/v60
    srcs="$C/v60_bus.sv $C/v60.sv $C/v60_fp.sv $C/v60_ifetch.sv $C/v60_alu.sv $C/v60_shift.sv" ;;
  m1_raster3d) top=m1_raster3d; mhz=74.25; clks="clk scan_clk"
    M=$ref/rtl/mem
    srcs="$FP $GEO $V/fp_from_int.sv $V/m1_lightbank.sv $V/m1_listwalk.sv $V/m1_quad_payload.sv \
          $V/m1_ddram_payload.sv $V/m1_fb_flush.sv $V/m1_fb_read.sv $M/m2_ddr3.sv $M/m2_ddr3_arb.sv \
          $M/m1_ddram_mux.sv $V/m1_quad_store.sv $FILL $V/m1_raster_band.sv $V/m1_raster3d.sv $V/m1_p6_arb.sv" ;;
  m1_raster_fill) top=m1_raster_fill; mhz=74.25; clks="clk"
    srcs="$FILL" ;;
  m1_geometry) top=m1_geometry; mhz=74.25; clks="clk"
    srcs="$FP $GEO" ;;
  m1_ioz80) top=m1_ioz80; mhz=74.25; clks="clk"
    Z=$ref/rtl/cpu/tv80
    srcs="$Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v $ref/rtl/io/m1_ioz80.sv" ;;
  z80u) top=z80u; mhz=74.25; clks="clk"                          # the I/O board's Z80, microprogrammed
    python "$root/tools/z80u_ucode.py" > /dev/null
    srcs="rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv" ;;
  m1_eeset) top=m1_eeset; mhz=74.25; clks="clk"                  # the game settings in the I/O board's EEPROM
    srcs="rtl/m1/m1_eeset.sv" ;;
  mpeg_l2) top=mpeg_l2; mhz=74.25; clks="clk"                    # the music board's MPEG decoder
    python "$root/tools/mpeg_hw.py" rtl > /dev/null
    extra="rtl/dsb/mpeg_tab.mem"
    srcs="rtl/dsb/mpeg_l2_pkg.sv rtl/dsb/mpeg_l2.sv" ;;
  tv80s) top=tv80s; mhz=74.25; clks="clk"                        # the MiSTer core's Z80 alone
    Z=$ref/rtl/cpu/tv80
    srcs="$Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v" ;;
  m1_ioz80_u) top=m1_ioz80_u; mhz=74.25; clks="clk"              # the I/O board with z80u
    python "$root/tools/z80u_ucode.py" > /dev/null
    python "$root/tools/z80u_board.py" > /dev/null
    srcs="rtl/z80u/z80u_urom.sv rtl/z80u/z80u.sv rtl/m1/m1_ioz80_u.sv" ;;
  fpe_add) top=fpe_add; mhz=74.25; clks="clk"                    # the geometry engines' adder (shifts as multiplications)
    python "$root/tools/make_fpe_add.py" > /dev/null
    srcs="rtl/fpe/fpe_add.sv" ;;
  fpe_add_old) top=fpe_add; mhz=74.25; clks="clk"                # ... as it was before 2026-12-03 (barrel shifters)
    srcs="build/before_2p/fpe_add.sv" ;;
  tgp_oldadd) top=m1_tgp; mhz=40; clks="clk ucode_clk"           # the coprocessor with its adder of before 2026-12-03
    T=rtl/tgp
    srcs="$T/mb86233_pkg.sv $T/tgp_fp_mul.sv build/before_2p/tgp_fp_add.sv $ref/rtl/tgp/fp_div.sv $T/mb86233_alu.sv $T/mb86233_agu.sv           $T/mb86233_seq.sv $T/mb86233_regs.sv $T/mb86233_mem.sv $T/mb86233_dec.sv $T/mb86233_xfer.sv $T/mb86233_core.sv           $T/m1_tgp.sv" ;;
  fp_add) top=fp_add; mhz=74.25; clks="clk"
    srcs="$ref/rtl/tgp/fp_add.sv" ;;
  fp_mul) top=fp_mul; mhz=74.25; clks="clk"
    srcs="$ref/rtl/tgp/fp_mul.sv" ;;
  fp_div) top=fp_div; mhz=74.25; clks="clk"
    srcs="$ref/rtl/tgp/fp_div.sv" ;;
  fpe) top=fpe; mhz=74.25; clks="clk"
    srcs="$ref/rtl/tgp/fp_mul.sv $ref/rtl/tgp/fp_div.sv $V/fp_to_int.sv $(cd "$root" && ls rtl/fpe/*.sv | tr '\n' ' ')" ;;
  g3d_geo) top=g3d_geo; mhz=74.25; clks="clk"          # 3D layer stage A: walker, two engines
    python "$root/tools/geo_ucode.py" > /dev/null
    srcs="$ref/rtl/tgp/fp_mul.sv $ref/rtl/tgp/fp_div.sv $V/fp_to_int.sv $(cd "$root" && ls rtl/fpe/*.sv | tr '\n' ' ') \
          rtl/g3d/g3d_tdpram.sv rtl/g3d/g3d_walker.sv rtl/g3d/g3d_eport.sv rtl/g3d/g3d_colour.sv rtl/g3d/g3d_geo.sv"
    extra="build/geo/geo_um.mem build/geo/geo_rf.mem build/geo/g3d_div255.mem" ;;
  v60u) top=v60u; mhz=74.25; clks="clk"
    srcs="$(cd "$root" && ls rtl/v60u/*.sv | tr '\n' ' ')"
    extra="$(cd "$root" && ls rtl/v60u/*.mem 2>/dev/null | tr '\n' ' ')" ;;
  m1_sys) top=m1_sys; mhz=74.25; clks="clk"
    Z=$ref/rtl/cpu/tv80
    srcs="rtl/v60u/v60u.sv rtl/m1/m1_ram.sv rtl/m1/m1_sys.sv \
          $V/m1_tile_decode.sv $V/m1_tile_fetch.sv $V/m1_tile_mixer.sv $V/m1_video_timing.sv $V/m1_palette.sv $V/m1_video.sv \
          $Z/tv80_alu.v $Z/tv80_reg.v $Z/tv80_mcode.v $Z/tv80_core.v $Z/tv80s.v $ref/rtl/io/m1_ioz80.sv \
          $ref/rtl/tgp/m1_copro_if.sv"
    extra="$(cd "$root" && ls rtl/v60u/*.mem 2>/dev/null | tr '\n' ' ')" ;;
  g3d_sort) top=g3d_sort; mhz=80; clks="clk"           # 3D layer stage B (rtl/g3d)
    srcs="rtl/g3d/g3d_tdpram.sv rtl/g3d/g3d_rdq.sv rtl/g3d/g3d_sort.sv" ;;
  g3d_edge) top=g3d_edge; mhz=80; clks="clk"           # 3D layer stage C, with the row table
    srcs="rtl/g3d/g3d_tdpram.sv rtl/g3d/g3d_edge.sv"
    extra="rtl/g3d/g3d_edge_ucode.mem" ;;
  g3d_sortedge) top=g3d_sortedge; mhz=80; clks="clk"   # 3D layer stages B and C on one engine
    srcs="rtl/g3d/g3d_tdpram.sv rtl/g3d/g3d_sortedge.sv"
    extra="rtl/g3d/g3d_sortedge_ucode.mem" ;;
  g3d_mem) top=g3d_mem; mhz=80; clks="clk"             # the 3D layer's memory distributor
    srcs="rtl/g3d/g3d_mem.sv" ;;
  g3d_rowfill) top=g3d_rowfill; mhz=80; clks="clk"     # 3D layer stage D, four line buffers
    srcs="rtl/g3d/g3d_rdq.sv rtl/g3d/g3d_rowfill.sv" ;;
  psram_burst) top=psram_burst_core; mhz=74.25; clks="clk"     # one PSRAM chip's controller, capture/adjust fixed
    srcs="rtl/psram/psram_burst.sv sim/psram/psram_burst_core.sv" ;;
  *) echo "unknown block '$blk' (tools/measure.sh list)"; exit 1 ;;
esac

dir="$root/build/measure/$blk"
rm -rf "$dir"
mkdir -p "$dir"
for f in $extra; do cp "$root/$f" "$dir/"; done

period=$(awk "BEGIN { printf \"%.3f\", 1000 / $mhz }")
{
    echo "set_global_assignment -name FAMILY \"Cyclone V\""
    echo "set_global_assignment -name DEVICE 5CEBA4F23C8"
    echo "set_global_assignment -name TOP_LEVEL_ENTITY $top"
    echo "set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files"
    echo "set_global_assignment -name MIN_CORE_JUNCTION_TEMP 0"
    echo "set_global_assignment -name MAX_CORE_JUNCTION_TEMP 85"
    echo "set_global_assignment -name TIMING_ANALYZER_MULTICORNER_ANALYSIS ON"
    echo "set_global_assignment -name OPTIMIZATION_TECHNIQUE ${MEASURE_TECH:-BALANCED}"     # MEASURE_TECH=AREA
    echo "set_global_assignment -name MUX_RESTRUCTURE ON"
    echo "set_global_assignment -name NUM_PARALLEL_PROCESSORS 4"
    if [ -n "$MEASURE_PERF" ]; then
        # the timing settings of the Pocket cores' project (Screamer's ap_core.qsf)
        echo "set_global_assignment -name OPTIMIZATION_MODE \"HIGH PERFORMANCE EFFORT\""
        echo "set_global_assignment -name PHYSICAL_SYNTHESIS_COMBO_LOGIC ON"
        echo "set_global_assignment -name PHYSICAL_SYNTHESIS_REGISTER_RETIMING ON"
        echo "set_global_assignment -name ADV_NETLIST_OPT_SYNTH_WYSIWYG_REMAP ON"
        echo "set_global_assignment -name PRE_MAPPING_RESYNTHESIS ON"
        echo "set_global_assignment -name ROUTER_LCELL_INSERTION_AND_LOGIC_DUPLICATION ON"
    fi
    echo "set_global_assignment -name SDC_FILE measure.sdc"
    for p in $params; do echo "set_parameter -name ${p%%=*} ${p#*=}"; done
    for f in $srcs; do
        case "$f" in
          *.sv) echo "set_global_assignment -name SYSTEMVERILOG_FILE ../../../$f" ;;
          *)    echo "set_global_assignment -name VERILOG_FILE ../../../$f" ;;
        esac
    done
} > "$dir/$blk.qsf"
echo "PROJECT_REVISION = \"$blk\"" > "$dir/$blk.qpf"
{
    for c in $clks; do
        echo "create_clock -name $c -period $period [get_ports $c]"
    done
    echo "derive_clock_uncertainty"
    set -- $clks
    if [ $# -gt 1 ]; then
        g=""
        for c in $clks; do g="$g -group $c"; done
        echo "set_clock_groups -asynchronous $g"
    fi
} > "$dir/measure.sdc"

if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
# Every port except the clocks becomes a virtual pin. The ports are listed after elaboration:
# a wildcard assignment takes the clocks along, and the timing analysis then treats them as
# ripple clocks.
cat > "$dir/pins.tcl" <<EOF
load_package flow
project_open $blk
execute_module -tool map -args "--analysis_and_elaboration"
set clks [list $clks]
foreach_in_collection id [get_names -filter * -node_type pin -observable_type pre_synthesis] {
    set n [get_name_info -info full_path \$id]
    if {[lsearch -exact \$clks \$n] < 0} {
        set_instance_assignment -name VIRTUAL_PIN ON -to \$n
    }
}
export_assignments
project_close
EOF
if ! MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/build" -w "/build/build/measure/$blk" "$image" \
        sh -c "quartus_sh -t pins.tcl && quartus_sh --flow compile $blk" > "$dir/quartus.log" 2>&1; then
    echo "$blk: build failed, $dir/quartus.log"
    grep -E "^Error" "$dir/quartus.log" | head -12
    exit 1
fi
python "$root/tools/measure_report.py" "$blk"
