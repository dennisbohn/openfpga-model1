#!/bin/sh
# Compile the PSRAM test build for the Pocket (rtl/psram/psram_test.sv instead of the Model 1,
# core_top.v with PSRAM_TEST defined) and write its bit-reversed bitstream to
# build/psram/bitstream.rbf_r. The normal project in core/src/fpga is not touched: it is copied
# to build/psram/fpga (same depth below the project root, so its relative paths still hold),
# the copy's settings get the define, the PSRAM sources, pll_cram, the IO register assignments
# and core/psram_test.sdc, and the Model 1 sources are left out. Quartus Prime Lite 18.1.1 in
# Docker, a few minutes.
#   tools/build_psramtest.sh
# Then tools/package_psramtest.sh makes the SD card layout.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
src="$root/core/src/fpga"
dst="$root/build/psram/fpga"
image="raetro/quartus:pocket"
cd "$root"
python tools/psram_screen.py > /dev/null

rm -rf "$dst"
mkdir -p "$dst"
cp "$src/ap_core.qpf" "$dst/"
cp -r "$src/apf" "$src/core" "$dst/"
# the normal project's sources minus the Model 1 (everything from rtl/ and ref/) and minus its
# PSRAM constraints (this build has its own, core/psram_test.sdc)
grep -v -E '\.\./\.\./\.\./(rtl|ref)/|core/psram\.sdc' "$src/ap_core.qsf" > "$dst/ap_core.qsf"
cat >> "$dst/ap_core.qsf" <<'EOF'

# ---- PSRAM test build (tools/build_psramtest.sh)
set_global_assignment -name VERILOG_MACRO "PSRAM_TEST=1"
set_global_assignment -name SYSTEMVERILOG_FILE ../../../rtl/psram/psram_burst.sv
set_global_assignment -name SYSTEMVERILOG_FILE ../../../rtl/psram/psram_tester.sv
set_global_assignment -name SYSTEMVERILOG_FILE ../../../rtl/psram/psram_dps.sv
set_global_assignment -name SYSTEMVERILOG_FILE ../../../rtl/psram/psram_screen_rom.sv
set_global_assignment -name SYSTEMVERILOG_FILE ../../../rtl/psram/psram_test.sv
set_global_assignment -name QIP_FILE core/pll_cram.qip
set_global_assignment -name SDC_FILE core/psram_test.sdc
# the PSRAM pins come from (and A/DQ go to) registers in the IO cells
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_a[*]
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_dq[*]
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_adv_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_cre
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_ce0_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_ce1_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_oe_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_we_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_ub_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram0_lb_n
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to cram0_dq[*]
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_a[*]
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_dq[*]
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_adv_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_cre
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_ce0_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_ce1_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_oe_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_we_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_ub_n
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to cram1_lb_n
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to cram1_dq[*]
EOF

if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
log="$root/build/psram/quartus.log"
if ! MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/build" -w /build/build/psram/fpga "$image" \
    quartus_sh --flow compile ap_core > "$log" 2>&1; then
    grep -E "^Error" "$log" | head -20
    echo "Build failed, full log: $log"
    exit 1
fi
grep -E "Quartus Prime Shell was successful" "$log" | tail -1
python -I tools/reverse_rbf.py "$dst/output_files/ap_core.rbf" build/psram/bitstream.rbf_r
grep -E "Logic utilization|Total block memory bits|Total RAM Blocks|Total DSP Blocks|Total PLLs" \
    "$dst/output_files/ap_core.fit.summary"
awk '/^Type/ { split($0, t, "Model "); split(t[2], k, " ") }
     /^Slack/ { if (!(k[1] in min) || $3 < min[k[1]]) { min[k[1]] = $3; at[k[1]] = t[2] } }
     END { for (c in min) printf "Worst %-22s: %s ns (%s)%s\n", c, min[c], at[c], min[c] < 0 ? "  <-- TIMING FAILED" : "" }' \
    "$dst/output_files/ap_core.sta.summary"
# the controllers' and testers' size (Fitter, resource use by entity)
grep -E "^; +\|(psram_burst|psram_tester|psram_test|psram_dps|psram_screen_rom):" "$dst/output_files/ap_core.fit.rpt" | \
    awk -F';' '{ gsub(/^ +| +$/, "", $2); gsub(/ /, "", $3); gsub(/ /, "", $4); printf "  %-40s ALMs %-10s M10K %s\n", $2, $3, $9 }' | head -12
