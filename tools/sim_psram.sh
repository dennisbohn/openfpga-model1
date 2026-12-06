#!/bin/sh
# Check the PSRAM controller (rtl/psram/psram_burst.sv) against the chip model in Verilator
# (Docker): sim/psram/tb_psram.sv with sim/psram/psram_model.sv. Runs
#   full      the whole test with the default board (chip clock 9.0 ns after clk, cap 1)
#   acfg      the same with dies that also take asynchronous register writes in synchronous mode
#   late      the whole test with a later chip clock (12.5 ns) and cap 2
#   sweep9    every capture setting with the default board (only cap 1 can read)
#   sweep12   every capture setting with the later chip clock (only cap 2 can read)
#   wlat      a chip that takes write data one edge later than the datasheet says, with the
#             controller's write adjust at +1
#   rlat      a chip that drives read data one edge later, with capture 3 instead of 1
#   copy      rtl/psram/psram_copy.sv: 16 MB from an SDRAM model into a chip, all words checked
#   top       the Pocket test build's top (rtl/psram/psram_test.sv, sim/psram/tb_psram_test.sv):
#             two chips, phase sweep, choice, long test, buttons; its screen as PNG files
#   tools/sim_psram.sh [run ...]      (all runs without arguments; logs in build/psram/sim/)
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
runs=${*:-"full acfg late sweep9 sweep12 wlat rlat copy top"}
mkdir -p build/psram/sim
python tools/psram_screen.py > /dev/null
if command -v cygpath >/dev/null 2>&1; then mount=$(cygpath -w "$root"); else mount=$root; fi
vflags="--binary --timing -j 0 -O2 --timescale 1ns/1ps -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-INITIALDLY"
MSYS_NO_PATHCONV=1 docker run --rm -v "$mount:/work" -w /work --entrypoint sh verilator/verilator:v5.050 -c "
    set -e
    case '$runs' in *full*|*acfg*|*late*|*sweep*|*lat*)
        mkdir -p build/psram/sim/obj
        verilator $vflags --top-module tb_psram -Mdir build/psram/sim/obj \
            sim/psram/psram_pkg.sv sim/psram/psram_model.sv rtl/psram/psram_burst.sv sim/psram/tb_psram.sv \
            > build/psram/sim/obj/build.log 2>&1 || { grep -E '%Error' -A4 build/psram/sim/obj/build.log | head -40; exit 1; } ;;
    esac
    case '$runs' in *copy*)
        mkdir -p build/psram/sim/obj_copy
        verilator $vflags --top-module tb_psram_copy -Mdir build/psram/sim/obj_copy \
            sim/psram/psram_pkg.sv sim/psram/psram_model.sv sim/psram/psram_board.sv \
            rtl/psram/psram_burst.sv rtl/psram/psram_copy.sv sim/psram/tb_psram_copy.sv \
            > build/psram/sim/obj_copy/build.log 2>&1 || { grep -E '%Error' -A4 build/psram/sim/obj_copy/build.log | head -40; exit 1; } ;;
    esac
    case '$runs' in *top*)
        mkdir -p build/psram/sim/obj_top
        verilator $vflags --top-module tb_psram_test -Mdir build/psram/sim/obj_top \
            sim/psram/psram_pkg.sv sim/psram/psram_model.sv sim/psram/psram_board.sv \
            rtl/psram/psram_burst.sv rtl/psram/psram_tester.sv rtl/psram/psram_dps.sv rtl/psram/psram_screen_rom.sv \
            rtl/psram/psram_test.sv sim/psram/tb_psram_test.sv \
            > build/psram/sim/obj_top/build.log 2>&1 || { grep -E '%Error' -A4 build/psram/sim/obj_top/build.log | head -40; exit 1; } ;;
    esac
    for r in $runs; do
        bin=build/psram/sim/obj/Vtb_psram
        case \$r in
        full)    args='' ;;
        acfg)    args='+acfg_sync' ;;
        late)    args='+tck=12.5 +cap=2' ;;
        sweep9)  args='+capsweep' ;;
        sweep12) args='+capsweep +tck=12.5' ;;
        wlat)    args='+wlat=1 +wadj=1 +nreq=5000' ;;
        rlat)    args='+rlat=1 +cap=3 +nreq=5000' ;;
        copy)    args=''; bin=build/psram/sim/obj_copy/Vtb_psram_copy ;;
        top)     args=''; bin=build/psram/sim/obj_top/Vtb_psram_test ;;
        *) echo \"unknown run \$r\"; exit 1 ;;
        esac
        echo \"=== \$r: \$args\"
        \$bin \$args > build/psram/sim/\$r.log 2>&1 || true
        grep -E 'ERROR|configured|timing|random|row bound|park|CAPSWEEP|RESULT|model:|register writes|accesses of|board|woken|fatal|Fatal|sweep map|  cap|choice|long test|B:|buttons|after the change|wrote|time limit|copy:|PSRAM configured|word |sums:' build/psram/sim/\$r.log | head -80
    done
"
case "$runs" in *top*)
    python - <<'EOF'
import os, struct, zlib
for name in ("screen_long", "screen_manual"):
    p = os.path.join("build", "psram", "sim", name + ".ppm")
    if not os.path.exists(p):
        continue
    data = open(p, "rb").read()
    head, _, rest = data.partition(b"\n255\n")
    w, h = map(int, head.split()[1:3])
    raw = b"".join(b"\x00" + rest[y * w * 3:(y + 1) * w * 3] for y in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + \
          chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    open(p[:-4] + ".png", "wb").write(png)
    print("png:", p[:-4] + ".png")
EOF
;; esac
