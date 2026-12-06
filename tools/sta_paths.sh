#!/bin/sh
# The worst setup paths of a finished Pocket build, grouped by start and end register, and the worst one in
# detail (cell and wire delays): which paths a seed failed on.
#   tools/sta_paths.sh <build name>      e.g. tools/sta_paths.sh e8n3   (build/<name>/fpga, after its build)
# Runs quartus_sta (Docker) in the build's folder, about a minute; writes build/<name>/wpaths.log and
# build/<name>/fpga/wdetail.txt. It may run beside a build of another folder (4 GB).
# CORNER=0c: the slow 0 C model instead of the slow 85 C one (the seed loop's worst slack is the worst of all
# corners; at 1.1 V the 0 C model is often the worse one - temperature inversion).
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
name=$1
[ -f "build/$name/fpga/output_files/ap_core.sta.summary" ] || { echo "build/$name has no finished build"; exit 1; }
cat > "build/$name/fpga/wpaths.tcl" <<'TCL'
project_open ap_core
create_timing_netlist -model slow
if {[info exists ::env(CORNER)] && $::env(CORNER) ne ""} {
    foreach_in_collection oc [get_available_operating_conditions] {
        if {[string match "*slow*_$::env(CORNER)" $oc]} { set_operating_conditions $oc }
    }
}
read_sdc
update_timing_netlist
foreach_in_collection p [get_timing_paths -setup -npaths 300] {
    post_message -type info [format "path %7.3f ns  %s  ->  %s" [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]]]
}
report_timing -setup -npaths 1 -detail full_path -file wdetail.txt
delete_timing_netlist
project_close
TCL
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
MSYS_NO_PATHCONV=1 docker run --rm -e CORNER="$CORNER" -v "$mount:/build" -w "/build/build/$name/fpga" raetro/quartus:pocket \
    sh -c "quartus_sta -t wpaths.tcl > /build/build/$name/wpaths.log 2>&1"
python -I - "build/$name" <<'PY'
import collections, re, sys
d = sys.argv[1]
cut = lambda s: re.sub(r"\[\d+\]|~DUPLICATE", "", s.replace("core_top:ic|m1_pocket:m1|", "").replace("m1_sys:sys|", ""))[-70:]
rows = []
for l in open(d + "/wpaths.log", encoding="latin-1"):
    m = re.search(r"path\s+(-?[\d.]+) ns\s+(\S+)\s+->\s+(\S+)", l)
    if m:
        rows.append((float(m.group(1)), cut(m.group(2)), cut(m.group(3))))
print("%d paths, %d negative; worst slack, paths, from -> to:" % (len(rows), sum(1 for r in rows if r[0] < 0)))
groups = collections.OrderedDict()
for s, a, b in rows:
    groups.setdefault((a, b), [s, 0])[1] += 1
for (a, b), (s, n) in list(groups.items())[:16]:
    print("  %7.3f %3d  %s -> %s" % (s, n, a, b))
print("the worst path (time, step, kind, node):")
for l in open(d + "/fpga/wdetail.txt", encoding="latin-1"):
    c = [x.strip() for x in l.split(";")]
    if len(c) > 7 and re.match(r"[\d.]+$", c[1]) and c[4] in ("IC", "CELL", "uTco", "uTsu"):
        print("  %7s %6s %-5s %s" % (c[1], c[2], c[4], c[7].replace("ic|m1|sys|", "")[-80:]))
PY
