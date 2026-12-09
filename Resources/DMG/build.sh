#!/bin/zsh
# Draws the disk image window's background with Vitro itself: Resources/DMG/background.tiff (640 x 400 pt, 1x and 2x).
# Needs a release build (swift build -c release). The scene it draws is left at .build/dmg/background.json, to open in Vitro.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=.build/dmg
mkdir -p "$OUT"
swiftc -O Resources/DMG/glow.swift -o "$OUT/glow"
# A rainbow glow behind Applications (wider than tall, so its middle colours show past the folder) and Vitro's own behind it.
"$OUT/glow" "$OUT/glow-rainbow.png" rainbow 960 230 70 34 300
"$OUT/glow" "$OUT/glow-vitro.png" vitro 320 230 70 34
python3 -I Resources/DMG/scene.py "$OUT/background.json" "$OUT/glow-rainbow.png" "$OUT/glow-vitro.png"
rm -rf "$OUT/render"
.build/release/Vitro --stackfile "$OUT/background.json" "$OUT/render" >/dev/null
cp "$OUT/render/without.png" "$OUT/background@2x.png"
sips -z 400 640 "$OUT/background@2x.png" --out "$OUT/background.png" >/dev/null
tiffutil -cathidpicheck "$OUT/background.png" "$OUT/background@2x.png" -out Resources/DMG/background.tiff 2>/dev/null
echo "Resources/DMG/background.tiff"
