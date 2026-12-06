#!/bin/sh
# tools/seed_loop.sh <prefix> <keep name> <seed ...>: one Quartus build after another (never two at once); the first that
# fits and meets timing (every slack in the timing summary >= 0) is reversed into build/keep_<keep name>/bitstream.rbf_r
# and the loop stops. Each seed synthesizes rtl/ afresh: do not edit rtl/ while it runs.
root=$(cd "$(dirname "$0")/.." && pwd)
here=$(cd "$(dirname "$0")" && pwd)
cd "$root"
pre=$1; keep=$2; shift 2
for s in "$@"; do
    echo "seed $s ($(date +%H:%M))"
    id=$(sh "$here/exp_start.sh" "$pre$s" "$s" ${QSF_SED:+"$QSF_SED"} | tail -1)
    docker wait "$id" > /dev/null
    f=build/$pre$s/fpga/output_files
    if [ ! -f "$f/ap_core.rbf" ]; then
        echo "  failed: $(grep -m1 'Error' "build/$pre$s/quartus.log")"
        # a design that does not fit does not fit with another seed either
        grep -q 'Error (170012)' "build/$pre$s/quartus.log" && { echo "does not fit: stopped"; exit 1; }
        continue
    fi
    worst=$(awk '/^Slack/ { if (min == "" || $3 < min) min = $3 } END { print min }' "$f/ap_core.sta.summary")
    echo "  worst slack $worst, $(grep 'Logic utilization' "$f/ap_core.fit.summary"), $(grep 'Total RAM Blocks' "$f/ap_core.fit.summary")"
    if awk "BEGIN { exit !($worst >= 0) }"; then
        mkdir -p "build/keep_$keep"
        python -I tools/reverse_rbf.py "$f/ap_core.rbf" "build/keep_$keep/bitstream.rbf_r"
        echo "  PASS -> build/keep_$keep/bitstream.rbf_r ($(date +%H:%M))"
        exit 0
    fi
done
echo "no seed passed ($(date +%H:%M))"
