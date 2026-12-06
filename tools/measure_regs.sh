#!/bin/sh
# The registers of a block built by tools/measure.sh, counted by name (bit indices removed):
# where a block's flip-flops are.
#   tools/measure_regs.sh <block> [lines]
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
blk=$1
n=${2:-60}
dir="$root/build/measure/$blk"
cat > "$dir/regs.tcl" <<EOF
project_open $blk
create_timing_netlist -model slow
foreach_in_collection r [get_registers *] {
    post_message -type info "reg [get_register_info -name \$r]"
}
delete_timing_netlist
project_close
EOF
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/build" -w "/build/build/measure/$blk" raetro/quartus:pocket \
    quartus_sta -t regs.tcl > "$dir/regs.log" 2>&1 || true
grep -E "Info: reg " "$dir/regs.log" | sed -e 's/^ *Info: reg //' -e 's/\[[0-9]*\]//g' -e 's/~[A-Za-z0-9_]*//g' -e 's/_rtl_0.*//' \
    | sort | uniq -c | sort -rn | head -$n
