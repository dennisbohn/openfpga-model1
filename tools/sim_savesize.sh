#!/bin/sh
# rtl/m1/m1_savesize.sv (the save files' sizes in the Pocket's data slot table) with the core's own core_bridge_cmd.v in
# Verilator (Docker): sim/savesize/tb_savesize.sv. Then the same without its writes, as the core was until 1.0.0.
#   tools/sim_savesize.sh
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p build/sim/savesize
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 2 -Wno-fatal -Wno-WIDTH --top-module tb_savesize -Mdir build/sim/savesize/obj \
        rtl/m1/m1_savesize.sv core/src/fpga/apf/common.v \
        core/src/fpga/core/core_bridge_cmd.v sim/savesize/tb_savesize.sv > build/sim/savesize/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/savesize/build.log | head -40; exit 1; }
    build/sim/savesize/obj/Vtb_savesize; echo '--- without m1_savesize:'; build/sim/savesize/obj/Vtb_savesize +off
" | grep -v -E "^- "
