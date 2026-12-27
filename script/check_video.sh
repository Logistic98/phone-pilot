#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffprobe >/dev/null || { echo "Optional check requires ffprobe" >&2; exit 1; }
swift build -c release --target StreamCore
bin="$(swift build -c release --show-bin-path)"
swiftc -O -I "$bin" -I "$bin/Modules" "$bin"/StreamCore.build/*.swift.o \
  Sources/PhonePilot/{Control,Realtime,HIDReportMap,Keymap,Live,Video,VideoScale}.swift \
  Sources/phonectl/Client.swift Tests/Video/main.swift -o "$bin/VideoCheck"
decoded="$("$bin/VideoCheck" | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ { print $1 "x" $2 }' | uniq -c)"
echo "$decoded"
[[ "$(echo "$decoded" | awk '{print $1, $2}')" == $'12 360x720\n12 720x360\n12 360x720' ]]

# A delayed reader must be able to decode the first keyframe and later frames.
recovered="$("$bin/VideoCheck" --slow | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ {print $1 "x" $2}' | uniq)"
[[ "$recovered" == $'360x720\n720x360\n360x720' ]]
echo "Slow reader recovered"

fast="$("$bin/VideoCheck" --fast | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ { print $1 "x" $2 }' | uniq -c)"
echo "$fast"
[[ "$(echo "$fast" | awk '{print $1, $2}')" == $'6 480x960\n6 960x480\n6 480x960' ]]
echo "Fast stream verified"

paced="$("$bin/VideoCheck" --paced | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ { print $1 "x" $2 }' | uniq)"
[[ "$paced" == $'480x960\n960x480\n480x960' ]]
echo "Single-frame relay recovered after blocked output"

"$bin/VideoCheck" --local
"$bin/VideoCheck" --local --tablet
echo "Tablet BGRA rotation 480x640 -> 640x480 -> 480x640 verified"
echo "Local BGRA, pool reuse, motion and idle refresh verified"
