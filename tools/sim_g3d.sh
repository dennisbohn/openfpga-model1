#!/bin/sh
# Build one 3D block's testbench in Verilator (Docker) and run it once per line of a run list.
#   tools/sim_g3d.sh <b|c|d> <run list>
#   VFLAGS="-GNBUF=2" OBJ=nbuf2 tools/sim_g3d.sh d <run list>    a variant with other parameters
# Each line of the run list holds the plusargs of one run (+dir=<test directory> and the
# memory timing, see sim/g3d/tb_mem.sv). tools/test_g3d.py writes the lists and the test
# directories (sim/g3d/gen_g3d.py) and sums up the results.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
blk=$1
list=$2
common="rtl/g3d/g3d_tdpram.sv rtl/g3d/g3d_rdq.sv sim/g3d/tb_mem.sv"
case "$blk" in
  b) top=tb_sort;    srcs="$common rtl/g3d/g3d_sortedge.sv sim/g3d/tb_sort.sv" ;;
  c) top=tb_edge;    srcs="$common rtl/g3d/g3d_sortedge.sv sim/g3d/tb_edge.sv" ;;
  d) top=tb_rowfill; srcs="$common rtl/g3d/g3d_rowfill.sv sim/g3d/tb_rowfill.sv" ;;
  *) echo "unknown block $blk"; exit 1 ;;
esac
obj=build/sim/g3d/obj_$blk${OBJ:+_$OBJ}
mkdir -p "$obj"
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -O3 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL $VFLAGS \
        --top-module $top -Mdir $obj $srcs > $obj/build.log 2>&1 \
        || { grep -E '%Error' -A4 $obj/build.log | head -40; exit 1; }
    while read -r args; do
        [ -z \"\$args\" ] && continue
        $obj/V$top \$args | grep -v -E '^- '
    done < $list
"
