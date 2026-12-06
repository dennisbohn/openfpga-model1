#!/bin/sh
# Run MAME ($local/mame/mame.exe, the folder outside the repository) on Virtua Racing, without window and sound, as fast as it goes.
#   tools/mame_run.sh <script.lua> [more MAME options]     an instrument
#   tools/mame_run.sh -- <MAME options>                     anything else
# MAME is started in build/mamerun and leaves cfg/, nvram/ and snap/ there. The saved backup
# RAM and EEPROM are deleted first: every run starts from a board without them, so that two
# runs do the same.
#
# The ROM set is the unpacked mame/roms/vr (with the I/O board's firmware epr-14869.25 and the
# comm board's epr-15112.17, which MAME's model1io and m1comm devices want); the project root
# stays on the ROM path for anything else.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
local=${M1_LOCAL:-$(cd "$root/.." && pwd)/openfpga-model1-local}   # MAME, ROM sets, references (outside the repository)
# GAME=vf: another game of mame/roms, run in build/mamerun_vf (Virtua Racing's files stay)
game=${GAME:-vr}
run=mamerun; [ "$game" = vr ] || run=mamerun_$game
# RUNDIR=<dir under build/>: run there instead (for runs of the same game in parallel)
[ -n "$RUNDIR" ] && run=$RUNDIR
mkdir -p "$root/build/$run"
cd "$root/build/$run"
[ "$KEEP_NVRAM" = 1 ] || rm -rf nvram   # (KEEP_NVRAM=1: keep the last run's backup RAM, as a restarted machine)
script=""
case "$1" in
  *.lua) script="-autoboot_script $(cygpath -w "$root/$1")"; shift ;;
  --) shift ;;
esac
"$local/mame/mame.exe" $game -rompath "$(cygpath -w "$local/mame/roms");$(cygpath -w "$local")" -skip_gameinfo -video none -sound none \
    -nothrottle -autoboot_delay 0 $script "$@"
