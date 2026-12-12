#!/bin/sh
# Reproduce the former underwater frames 214 and 247 using local NSEvents.
set -eu
cd "$(dirname "$0")/.."
for tool in ffmpeg ffprobe; do
    command -v "$tool" >/dev/null || { echo "$tool is required" >&2; exit 1; }
done
make
mkdir -p .artifacts
out=$(mktemp -d .artifacts/headsea.XXXXXX)
echo "Recording to $out"
cp tests/headsea.txt "$out/events.txt"
build/Ocean.app/Contents/MacOS/Ocean --frames 720 --fps 30 --size 1280x720 \
    --wind 1 --wave 1.7 --time 10 --events "$out/events.txt" \
    --record "$out/ocean.mp4" --trace "$out/state.csv"
ffmpeg -nostdin -v error -xerror -i "$out/ocean.mp4" -f null -
frames=$(ffprobe -v error -select_streams v:0 -count_frames -show_entries stream=nb_read_frames \
    -of default=nw=1:nk=1 "$out/ocean.mp4")
[ "$frames" = 720 ] || { echo "Unexpected video frame count: $frames" >&2; exit 1; }
shasum -a 256 "$out/events.txt" "$out/ocean.mp4" "$out/state.csv" > "$out/record.sha256"
shasum -a 256 -c "$out/record.sha256"
LC_ALL=C awk -F, '
    NR == 1 { if ($4 != "y" || $6 != "water") exit 1; next }
    {
        if ($1 != NR-2 || $4 !~ /^-?[0-9]+[.][0-9]+$/ || $6 !~ /^-?[0-9]+[.][0-9]+$/ ||
            $10 != 1 || $11 != 1.7) { print "Invalid trace at line", NR; exit 1 }
        gap = $4 - $6
        if (NR == 2 || gap < minimum) minimum = gap
        if ($1 == 51) { x = $3; z = $5 }
        if ($1 == 214) distance = sqrt(($3-x)^2 + ($5-z)^2)
    }
    END {
        printf "Trace: %d frames, minimum clearance %.5f m, approach %.1f m\n", NR-1, minimum, distance
        # Allow for the two 5-decimal fields in the trace.
        if (NR != 721 || minimum < 0.71998 || distance < 65) exit 1
    }
' "$out/state.csv"
