#!/bin/sh
# rtl/m1/m1_eeset.sv in Verilator (Docker) against tools/sim_eeset.py's model: a game's settings table, an EEPROM
# image, the core menu's values -> the image written and the values read back, and the game's own write (snoop).
#   tools/sim_eeset.sh           the cases
#   tools/sim_eeset.sh sweep     ... with every moment of a second restart during a change's pass (minutes)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p build/sim/eeset
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    verilator --binary --timing -j 0 -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL --top-module tb_eeset \
        -Mdir build/sim/eeset/obj rtl/m1/m1_eeset.sv sim/eeset/tb_eeset.sv > build/sim/eeset/build.log 2>&1 \
        || { grep -E '%Error' -A4 build/sim/eeset/build.log | head -40; exit 1; }
" > /dev/null
python -I tools/sim_eeset.py "$mount" "$@"
