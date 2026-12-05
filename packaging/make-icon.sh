#!/bin/sh
# Rebuild the macOS app icon (Resources/AppIcon.icns) from its SVG masters.
#
#   packaging/icon/AppIcon.svg         full artwork, used from 64 px up
#   packaging/icon/AppIcon-small.svg   simplified artwork for 16 and 32 px
#
# Both follow Apple's icon grid: a 1024x1024 transparent canvas with the artwork on an
# 824x824 rounded plate, drop shadow included. To change the design, edit
# packaging/icon/make_icon.py and run this script; it regenerates the SVGs too.
#
# Requires librsvg (brew install librsvg) and python3. The .icns is committed, so a normal
# build (scripts/build-app.sh) needs neither.
set -eu
cd "$(dirname "$0")/.."

command -v rsvg-convert >/dev/null 2>&1 || { echo "rsvg-convert not found (brew install librsvg)" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 not found" >&2; exit 1; }

icon_dir="packaging/icon"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 "$icon_dir/make_icon.py" "$icon_dir/AppIcon.svg"
python3 "$icon_dir/make_icon.py" "$icon_dir/AppIcon-small.svg" --small

for size in 16 32; do
  rsvg-convert -w "$size" -h "$size" "$icon_dir/AppIcon-small.svg" -o "$tmp/p$size.png"
done
for size in 64 128 256 512 1024; do
  rsvg-convert -w "$size" -h "$size" "$icon_dir/AppIcon.svg" -o "$tmp/p$size.png"
done

python3 "$icon_dir/make_icns.py" "$tmp" Resources/AppIcon.icns
cp "$tmp/p1024.png" Resources/AppIcon.png

echo "wrote Resources/AppIcon.icns and Resources/AppIcon.png"
