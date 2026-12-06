#!/bin/sh
# Synthesis only (quartus_map) of a copy of core/src/fpga at build/<name>/fpga, in the foreground (about 5
# minutes): its "Estimate of Logic utilization (ALMs needed)" compares RTL variants without a 15 minute fit
# (2026-12-05: e18n 17,261, a fit of 1,847 LABs; e19n 17,458 needed 1,864 LABs of 1,848).
# Usage: map_only.sh <name> [sed expression for ap_core.qsf ...]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
name=$1; shift
NOSTART=1 sh tools/exp_start.sh "$name" 1 "$@"
t=build/$name/fpga
MSYS_NO_PATHCONV=1 docker run --rm -v "$(cygpath -w "$root"):/build" -w /build/build/$name/fpga raetro/quartus:pocket \
    sh -c "quartus_map ap_core > /build/build/$name/quartus.log 2>&1" || { grep -m3 Error "build/$name/quartus.log"; exit 1; }
grep -E "Estimate of Logic utilization|Total block memory bits|Dedicated logic registers" "$t/output_files/ap_core.map.summary" "$t/output_files/ap_core.map.rpt" | head -4
