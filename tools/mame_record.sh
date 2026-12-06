#!/bin/sh
# Play Virtua Racing in MAME (window, sound, normal speed) and record the inputs, to replay
# them later with instruments (tools/mame_run.sh ... -playback <name>.inp).
#   tools/mame_record.sh [name]        writes build/mamerun/inp/<name>.inp (default: name)
# Like tools/mame_run.sh it starts from a board without saved backup RAM and EEPROM, so that
# the replay does the same.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
local=${M1_LOCAL:-$(cd "$root/.." && pwd)/openfpga-model1-local}   # MAME, ROM sets, references (outside the repository)
mkdir -p "$root/build/mamerun/inp"
cd "$root/build/mamerun"
rm -rf nvram
"$local/mame/mame.exe" vr -rompath "$(cygpath -w "$local/mame/roms");$(cygpath -w "$local")" -skip_gameinfo -window \
    -input_directory inp -record "${1:-name}.inp"
