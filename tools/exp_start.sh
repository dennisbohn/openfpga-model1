#!/bin/sh
# Start a detached build of a copy of core/src/fpga at build/<name>/fpga; prints the container id.
# Usage: exp_start.sh <name> <seed> [sed expression ...]   then: docker wait <id>
# (Used by tools/seed_loop.sh. Both lived in the session's scratch folder until 2026-12-02, when that folder
# lost this file in the middle of a seed loop.)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
name=$1; seed=$2; shift 2
t=build/$name/fpga
rm -rf build/$name
mkdir -p "$t"
# the microprograms the simulations use, regenerated and copied in (a stale geo_um.mem in core/src/fpga
# once made every device build run an old geometry microprogram)
python tools/geo_ucode.py > /dev/null && python tools/g3d_sortedge_ucode.py > /dev/null
for f in geo_um.mem geo_rf.mem geo_um0.mem geo_um1.mem geo_um2.mem geo_um3.mem g3d_div255.mem; do cp build/geo/$f core/src/fpga/$f; done
cp rtl/g3d/g3d_sortedge_ucode.mem core/src/fpga/
cp rtl/dsb/mpeg_tab.mem core/src/fpga/     # (made by tools/mpeg_hw.py, which needs MAME's mpeg_audio.cpp)
for f in um0.mem um1.mem um2.mem um3.mem optab.mem rf.mem; do cp rtl/v60u/$f core/src/fpga/$f; done
for f in m68u_um0.mem m68u_um1.mem m68u_um2.mem m68u_um3.mem m68u_dtab.mem m68u_sync.mem; do cp rtl/m68u/$f core/src/fpga/$f; done
for f in core/src/fpga/*; do
    case "$(basename "$f")" in db|incremental_db|output_files) ;; *) cp -r "$f" "$t/" ;; esac
done
sed -i "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $seed/" "$t/ap_core.qsf"
for e in "$@"; do sed -i "$e" "$t/ap_core.qsf"; done
[ -n "$NOSTART" ] && exit 0                     # (tools/map_only.sh: the copy only)
MSYS_NO_PATHCONV=1 docker run -d --rm -v "$(cygpath -w "$root"):/build" -w /build/build/$name/fpga raetro/quartus:pocket \
    sh -c "quartus_sh --flow compile ap_core > /build/build/$name/quartus.log 2>&1"
