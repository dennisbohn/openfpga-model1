#!/bin/sh
# Compile the Pocket core (core/src/fpga, Quartus Prime Lite 18.1.1 in Docker) and write the
# bit-reversed bitstream the Pocket loads to core/output/bitstream.rbf_r. About ten minutes.
#   tools/build_pocket.sh
#   NOSOUND=1 tools/build_pocket.sh      without the sound board (m1_sys SOUND=0), 3D layer on
# The project root is mounted, because the sources are in rtl/ and third_party/; the ROM contents of
# v60u (rtl/v60u/*.mem), of the sound 68000 (m68u's microprogram, rtl/m68u/*.mem), of the music board's MPEG
# decoder (rtl/dsb/mpeg_tab.mem) and of the 3D layer (the geometry microprogram, its register file and division
# table, the sort/edge microprogram) are made and copied next to the project, where Quartus looks for them
# (copies only: .gitignore leaves core/src/fpga/*.mem out of the repository; tools/exp_start.sh does the same). The build options go into
# core/src/fpga/m1_build.vh, which rtl/m1/m1_pocket.sv includes.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
fpga="$root/core/src/fpga"
image="raetro/quartus:pocket"
cd "$root"
python tools/v60u_ucode.py
cp rtl/v60u/*.mem "$fpga/"
python tools/mister_sound.py > /dev/null
# the sound board's 68000 is m68u (rtl/m68u, VERILOG_MACRO M1_SOUND_M68U in ap_core.qsf)
python tools/m68u_ucode.py > /dev/null
cp rtl/m68u/m68u_*.mem "$fpga/"
python tools/geo_ucode.py > /dev/null
python tools/g3d_sortedge_ucode.py > /dev/null
cp build/geo/geo_*.mem build/geo/g3d_div255.mem rtl/g3d/g3d_sortedge_ucode.mem "$fpga/"
cp rtl/dsb/mpeg_tab.mem "$fpga/"            # (made by tools/mpeg_hw.py, which needs MAME's mpeg_audio.cpp)
{
    echo '// Build options of the Model 1 core, written by tools/build_pocket.sh (NOSOUND=1: M1_NO_SOUND).'
    if [ -n "$NOSOUND" ]; then echo '`define M1_NO_SOUND'; fi
} > "$fpga/m1_build.vh"
if [ -n "$NOSOUND" ]; then echo "Build without the sound board (NOSOUND)"; fi
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
mkdir -p build core/output
log="$root/build/quartus.log"
if ! MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/build" -w /build/core/src/fpga "$image" \
    quartus_sh --flow compile ap_core > "$log" 2>&1; then
    grep -E "^Error" "$log" | head -20
    echo "Build failed, full log: $log"
    exit 1
fi
grep -E "Quartus Prime Shell was successful" "$log" | tail -1
python -I tools/reverse_rbf.py "$fpga/output_files/ap_core.rbf" core/output/bitstream.rbf_r
# resources and the worst slack of each check across all clocks and corners
grep -E "Logic utilization|Total block memory bits|Total RAM Blocks|Total DSP Blocks|Total PLLs" \
    "$fpga/output_files/ap_core.fit.summary"
awk '/^Type/ { split($0, t, "Model "); split(t[2], k, " ") }
     /^Slack/ { if (!(k[1] in min) || $3 < min[k[1]]) { min[k[1]] = $3; at[k[1]] = t[2] } }
     END { for (c in min) printf "Worst %-22s: %s ns (%s)%s\n", c, min[c], at[c], min[c] < 0 ? "  <-- TIMING FAILED" : "" }' \
    "$fpga/output_files/ap_core.sta.summary"
# the overview graphic of the FPGA's resources (docs/resources.svg from this build)
python tools/make_budget_svg.py | tail -3
