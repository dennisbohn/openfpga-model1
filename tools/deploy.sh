#!/bin/sh
# Package the core and copy it onto the Pocket's SD card (Pocket in USB mode or card reader).
# Usage: tools/deploy.sh <SD card root>, e.g. tools/deploy.sh /i  (Git Bash for drive I:)
# Only this core's own folders and files are written; everything else on the card stays.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
card=${1:?usage: tools/deploy.sh <SD card root>}
[ -d "$card/Cores" ] && [ -d "$card/Platforms" ] || { echo "$card does not look like a Pocket SD card"; exit 1; }

sh "$root/tools/package.sh" > /dev/null
src="$root/build/sdcard"
# everything but the saves, only what changed since the last copy (tools/card_sync.py: the card is
# slow and the game archives rarely change); saves only where the card has none yet
python "$root/tools/card_sync.py" "$src" "$card" --saves
sync
cmp -s "$src/Cores/Chainy.Model1/bitstream.rbf_r" "$card/Cores/Chainy.Model1/bitstream.rbf_r"
echo "Deployed to $card:"
(cd "$src" && find . -type f | sed 's|^\./|  |' | sort)
