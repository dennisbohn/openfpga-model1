#!/bin/sh
# The worst setup paths of a block built by tools/measure.sh (slow 85 C corner).
#   tools/measure_paths.sh <block> [paths]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
blk=$1
n=${2:-12}
dir="$root/build/measure/$blk"
cat > "$dir/paths.tcl" <<EOF
project_open $blk
create_timing_netlist -model slow
read_sdc
update_timing_netlist
foreach_in_collection p [get_timing_paths -setup -npaths $n] {
    post_message -type info [format "path %7.3f ns  %s  ->  %s" [get_path_info \$p -slack] [get_node_info -name [get_path_info \$p -from]] [get_node_info -name [get_path_info \$p -to]]]
}
delete_timing_netlist
project_close
EOF
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/build" -w "/build/build/measure/$blk" raetro/quartus:pocket \
    quartus_sta -t paths.tcl > "$dir/paths.log" 2>&1 || true
grep -E "Info: path" "$dir/paths.log" | sed 's/^ *Info: //'
