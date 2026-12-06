#!/bin/sh
# rtl/m1/m1_testkey.sv (the test switch and SERVICE on the pad's keys) in Verilator (Docker): sim/testkey/tb_testkey.sv.
#   tools/sim_testkey.sh
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p build/sim/testkey
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_testkey -Mdir build/sim/testkey/obj \
        rtl/m1/m1_testkey.sv sim/testkey/tb_testkey.sv > build/sim/testkey/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/testkey/build.log | head -40; exit 1; }
    build/sim/testkey/obj/Vtb_testkey
" | grep -v -E "^- "
