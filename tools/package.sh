#!/bin/sh
# Assemble the SD card layout in build/sdcard/ from core/:
#   Cores/Chainy.Model1/              core JSONs, bitstream.rbf_r, icon.bin, info.txt, updaters.json (the
#                                     plugin that builds the game files, which pupdate offers when the core
#                                     is first installed, and the AI tools the core was built with)
#   Platforms/segamodel1.json             platform definition
#   Platforms/_images/segamodel1.bin      platform image
#   Assets/segamodel1/Chainy.Model1/      per game "<name>.json" (what the file browser shows: which files the
#                                     game takes) and "<name>.mra" (how <game>.bin is made from the MAME set)
#   Assets/segamodel1/common/             per game <game>.m1g (the description: which ROM file goes where, the
#                                     game's configuration; tools/gamefile.py), <game>_input.bin (the input
#                                     rules, where the game has some) and <game>.bin, the game's memory image
#                                     (tools/build_roms.py from the user's own MAME set; never part of a
#                                     release - the users make it with the plugin or that script)
#   Presets/Chainy.Model1/            per game the key names (Input/) and, where it differs, the core menu
#                                     (Interact/)
# Copy the contents of build/sdcard/ onto the root of the Pocket's SD card (tools/deploy.sh).
# RELEASE=1: the release package - no game images (<game>.bin: ROM data, the users make them with the plugin).
# RELEASE or not, never any saves (a package copied over a card must not replace anybody's; the core has the Pocket
# make them, rtl/m1/m1_savesize.sv); build/release/Chainy.Model1_<version>.zip with core.json's version.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
local=${M1_LOCAL:-$(cd "$root/.." && pwd)/openfpga-model1-local}   # MAME, ROM sets, references (outside the repository)
core="$root/core"
out=${OUT:-"$root/build/sdcard"}       # (OUT=<dir>: somewhere else, to look at a package before it replaces the last one)
name="Chainy.Model1"

[ -f "$core/output/bitstream.rbf_r" ] || { echo "core/output/bitstream.rbf_r is missing: run tools/build_pocket.sh"; exit 1; }
# the games: every games/<game>/roms.json whose set is in mame/roms (GAMES="vr vf" to choose)
setof() { python -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('set', sys.argv[2]))" "$root/games/$1/roms.json" "$1"; }
games=${GAMES:-$(for g in "$root"/games/*/roms.json; do n=$(basename "$(dirname "$g")"); [ -d "$local/mame/roms/$(setof "$n")" ] && echo "$n"; done)}
for g in $games; do
    python "$root/tools/gamefile.py" $g > /dev/null
done
[ -f "$core/dist/icon.bin" ] || python "$root/tools/pocket_images.py"

rm -rf "$out"
mkdir -p "$out/Cores/$name" "$out/Platforms/_images" "$out/Assets/segamodel1/$name" "$out/Assets/segamodel1/common"
for f in audio.json core.json data.json input.json interact.json variants.json video.json info.txt updaters.json; do
    cp "$core/$f" "$out/Cores/$name/"
done
# (Analogue's limits, core.json docs: the description was 100 characters long until 2026-12-30)
python -c "
import json, sys
m = json.load(open(sys.argv[1], encoding='utf-8'))['core']['metadata']
for k, n in (('shortname', 31), ('description', 63), ('author', 31), ('url', 63), ('version', 31), ('date_release', 10)):
    assert len(m[k]) <= n, f'core.json: {k} has {len(m[k])} characters, at most {n} are allowed'
" "$out/Cores/$name/core.json"
cp "$core/dist/icon.bin" "$out/Cores/$name/"
# The core's own menu is what the Pocket shows when it does not take a game's (Wing War, 2026-12-04: the user saw
# Monitor and Selection Helper there, which do nothing in that game). Every game has its own menu file, so the
# fallback carries only what is right in every game: Reset Game and the Test button. (core/interact.json stays the
# base the racing games' menus are made from.)
python -c "
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
d['interact']['variables'] = [v for v in d['interact']['variables'] if v['name'] in ('Reset Game', 'Test button')]
assert len(d['interact']['variables']) == 2
json.dump(d, open(sys.argv[1], 'w', encoding='utf-8'), indent=0)
" "$out/Cores/$name/interact.json"
cp "$core/output/bitstream.rbf_r" "$out/Cores/$name/"
cp "$core/dist/platforms/segamodel1.json" "$out/Platforms/"
cp "$core/dist/platforms/_images/segamodel1.bin" "$out/Platforms/_images/"
for g in $games; do
    title=$(python -c "import json,sys; print(json.load(open(sys.argv[1]))['game'])" "$root/games/$g/roms.json")
    cp "$root/build/image/$title.json" "$out/Assets/segamodel1/$name/"
    cp "$root/mra/$title.mra" "$out/Assets/segamodel1/$name/"       # (tools/mra.py: for tools that build ROMs from MRAs)
    cp "$root/build/image/$g.m1g" "$out/Assets/segamodel1/common/"
    # the game's image <game>.bin (tools/build_roms.py, the tool the users get, here from the unpacked sets; a
    # variant's other files are its parent's).
    if [ -z "$RELEASE" ]; then
        mkdir -p "$root/build/image/bin"
        cp "$root/build/image/$g.m1g" "$root/build/image/bin/"
        python "$root/tools/build_roms.py" "$root/build/image/bin" "$local"/mame/roms/*/ --game "$g" --force > /dev/null
        cp "$root/build/image/bin/$g.bin" "$out/Assets/segamodel1/common/"
    fi
    # the game's own Controls menu (key names): Analogue's input.json docs, "Per-Asset" - the file the Pocket
    # looks for is Presets/<core>/Input/<slot 0's path below Assets>.json; a variant without one takes its set's
    ctl="$root/games/$g/input.json"; [ -f "$ctl" ] || ctl="$root/games/$(setof "$g")/input.json"
    if [ -f "$ctl" ]; then
        mkdir -p "$out/Presets/$name/Input/segamodel1/$name"
        cp "$ctl" "$out/Presets/$name/Input/segamodel1/$name/$title.json"
    fi
    # ... and its own core menu: the game's (games/<game>/interact.json) or the core's, with the game's TEST-MENU
    # SETTINGS (games/<set>/settings.json, tools/settings.py: the table <set>_settings.bin, data slot 6, and an entry
    # each) and its CHEATS (games/<game>/cheats.xml, a MAME cheat file, tools/cheats.py: the rules <game>_cheats.bin,
    # data slot 4, and a check box each) added. A game whose settings have no MONITOR (all but Virtua Racing) loses
    # the core menu's Monitor ("Aspect Ratio" until 2026-12-03; the game's test menu calls it MONITOR): it is always shown 4:3. Values are kept per game in Settings/<core>/Interact/...
    # The entries' order: below, THE ORDER.
    sg=$(setof "$g")
    ctl="$root/games/$g/interact.json"; [ -f "$ctl" ] || ctl="$root/games/$sg/interact.json"
    sjs=""; cjs=""; ilj=""
    [ -f "$root/games/$g/input_layer.json" ] && ilj="$root/games/$g/input_layer.json"
    if [ -f "$root/games/$sg/settings.json" ]; then
        python "$root/tools/settings.py" "$sg" > /dev/null
        cp "$root/build/image/${sg}_settings.bin" "$out/Assets/segamodel1/common/"
        sjs="$root/games/$sg/settings.json"
    fi
    # (CHEATS=0: a package for a build without the cheats, VERILOG_MACRO M1_NO_CHEATS=1)
    if [ "$CHEATS" != 0 ] && [ -f "$root/games/$g/cheats.xml" ]; then
        python "$root/tools/cheats.py" "$g" > /dev/null
        cp "$root/build/image/${g}_cheats.bin" "$out/Assets/segamodel1/common/"
        cjs="$root/build/image/${g}_cheats.json"
    fi
    # (every game has its own file: the checks below are made for each)
    if true; then
        [ -f "$ctl" ] || ctl="$root/core/interact.json"
        mkdir -p "$out/Presets/$name/Interact/segamodel1/$name"
        python -c "
import json, os, sys
menu = json.load(open(sys.argv[1], encoding='utf-8'))
base = menu['interact']['variables']
# THE ORDER (the user, 2026-12-03): the game's settings as on the game's own settings screen (the order of
# settings.json; Virtua Racing's Monitor entry where its MONITOR field stands), then the core's own entries, the
# cheats, and the Test button last - with the settings in the menu it is hardly needed any more. Before it
# Reset Game (2026-12-04; the user was caught in a test page and had to load the game again)
LAST = ('Reset Game', 'Test button')
test = [v for v in base if v['name'] in LAST]
assert [v['name'] for v in test] == list(LAST), 'the menu ends with Reset Game and the Test button'
aspect = [v for v in base if v['name'] == 'Monitor']
assert len(aspect) <= 1 and not any(v['name'] == 'Aspect Ratio' for v in base)
# (Reset Game first: the user, 2026-12-04 - right below the Pocket's own Load Game)
var = [test[0]]
if sys.argv[2]:
    own = iter(json.load(open(sys.argv[3], encoding='utf-8')))
    for f in json.load(open(sys.argv[2], encoding='utf-8'))['settings']:
        var += aspect if f.get('monitor') else [next(own)]
    assert next(own, None) is None
else:
    var += aspect
var += [v for v in base if v['name'] not in LAST + ('Monitor',)]
# (Smooth Steering - the d-pad's wheel and flight stick over a number of frames - is gone since 2026-12-06)
assert not any(v['name'] == 'Smooth Steering' for v in var), 'Smooth Steering is gone'
if sys.argv[4]:
    var += json.load(open(sys.argv[4], encoding='utf-8'))
# STATS=1 (a test build with VERILOG_MACRO M1_STATS=1): the frame times line (rtl/m1/m1_stats.sv), m1_pocket
# 5000_0008 - bit 0 the line, bit 2 the blanking interrupt not held back for string instructions (to compare)
if os.environ.get('STATS'):
    var.append({'name': 'Overlay (Test)', 'id': 0x300, 'type': 'list', 'enabled': True, 'persist': False,
                'writeonly': True, 'address': '0x50000008', 'defaultval': 1,
                'options': [{'value': 1, 'name': 'On'}, {'value': 5, 'name': 'On, IRQ hold off'},
                            {'value': 0, 'name': 'Off'}]})
var += test[1:]
menu['interact']['variables'] = var
assert len(var) <= 16, 'the menu has more than 16 entries'
assert len({v['id'] for v in var}) == len(var), 'two entries with one id'
assert all(len(v['name']) <= 23 for v in var), 'a name longer than 23 characters'
# (a line per value, no indentation: with indent=4 Wing War's menu - six lists, 76 options - was a file of 13.8 KB
# and 620 JSON tokens, every other game's at most 5.4 KB and 265, and Wing War's was the one menu the Pocket did
# not take: it showed the core's own, 2026-12-04, also after the list of 17 options had been cut to 16. Analogue's
# docs name no limit on the file; which of the two it is, is being measured on the Pocket - build/menutest)
json.dump(menu, open(sys.argv[5], 'w', encoding='utf-8'), indent=0)
" "$ctl" "$sjs" "$root/build/image/${sg}_settings.json" "$cjs" "$out/Presets/$name/Interact/segamodel1/$name/$title.json" "$ilj"
    fi
done
# the input helper's rules for the game (games/vr/input_layer.json), a file of their own
for g in $games; do
    if [ -f "$root/games/$g/input_layer.json" ]; then
        python "$root/tools/inlayer.py" "$root/games/$g/input_layer.json" > /dev/null
        cp "$root/build/image/${g}_input.bin" "$out/Assets/segamodel1/common/"
    fi
done
python "$root/tools/inlayer.py" > /dev/null         # (the simulation's table, build/image/inlayer.mem: Virtua Racing's)
# Saves: the core enters their sizes, so the Pocket makes the files at the first Quit (rtl/m1/m1_savesize.sv; core
# 1.0.0 needed empty ones). The saves' slots have parameter bit 2 clear (0x20), so their names are the ones the instance JSON
# gives (tools/gamefile.py), in Saves/segamodel1/common; with bit 2 set the Pocket clones slot 0's name and
# path (the instance JSON's, in the core's folder) and never found these files (2026-11-22). tools/deploy.sh keeps saves
# that are already on the card.

echo "SD card layout in $out:"
find "$out" -type f | sed "s|^$out/|  |" | sort
if [ -n "$RELEASE" ]; then
    ver=$(python -c "import json,sys; print(json.load(open(sys.argv[1]))['core']['metadata']['version'])" "$core/core.json")
    mkdir -p "$root/build/release"
    zip="$root/build/release/${name}_$ver.zip"
    # (the zip of a version that is out is never replaced: raise core.json's version, or delete the zip by hand)
    [ ! -e "$zip" ] || { echo "$zip is there already: not replaced"; exit 1; }
    python - "$out" "$zip" <<'PY'
import os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
files = sorted(os.path.relpath(os.path.join(d, f), src).replace(os.sep, "/") for d, _, fs in os.walk(src) for f in fs)
assert not any(f.startswith("Saves/") or (f.startswith("Assets/segamodel1/common/") and f.endswith(".bin")
               and not f.endswith(("_input.bin", "_cheats.bin", "_settings.bin"))) for f in files), "ROM data or saves"
with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as z:
    for f in files:
        z.write(os.path.join(src, f), f)
print(f"release package: {dst} ({len(files)} files, {os.path.getsize(dst) >> 10} KB)")
PY
fi
