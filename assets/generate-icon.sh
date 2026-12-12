#!/bin/sh
# Run from the project root. Only macOS tools are needed.
set -eu
work=$1
setdir="$work/Ocean.iconset"
mkdir -p "$setdir"

# Leave a macOS icon margin. sips ignores SVG text offsets in em and CSS
# font stacks, so resolve the baseline (32 + 0.35 * 26) and font locally.
sed -e 's/viewBox="0 0 64 64"/viewBox="-8 -8 80 80"/' \
    -e 's/y="32" dy="0.35em"/y="41.1"/' \
    -e 's/font-family="[^"]*"/font-family="Helvetica Neue"/' \
    assets/icon.svg > "$work/Ocean.svg"

for size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((size * scale))
        suffix=""
        if [ "$scale" = 2 ]; then suffix="@2x"; fi
        sips -s format png -z "$pixels" "$pixels" "$work/Ocean.svg" \
            --out "$setdir/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$setdir" -o "$2"
