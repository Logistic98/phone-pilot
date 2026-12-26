#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffprobe >/dev/null || { echo "Optional check requires ffprobe" >&2; exit 1; }
swift build -c release --target StreamCore
bin="$(swift build -c release --show-bin-path)"
swiftc -O -I "$bin" -I "$bin/Modules" "$bin"/StreamCore.build/*.swift.o \
  Sources/PhonePilot/{Control,HIDReportMap,Keymap,Live,Video}.swift Tests/Video/main.swift -o "$bin/VideoCheck"
decoded="$("$bin/VideoCheck" | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ { print $1 "x" $2 }' | uniq -c)"
echo "$decoded"
[[ "$(echo "$decoded" | awk '{print $1, $2}')" == $'12 360x720\n12 720x360\n12 360x720' ]]

# A delayed reader must be able to decode the first keyframe and later frames.
recovered="$("$bin/VideoCheck" --slow | ffprobe -v error -f h264 -show_frames \
  -show_entries frame=width,height -of csv=p=0 - | awk -F, '/^[0-9]+,[0-9]+/ {print $1 "x" $2}' | uniq)"
[[ "$recovered" == $'360x720\n720x360\n360x720' ]]
echo "Slow reader recovered"
