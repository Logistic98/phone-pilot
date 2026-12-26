#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
config="${CONFIGURATION:-release}"
target="$PWD/dist"
if [[ "$mode" == install ]]; then
  config=release
  target="$HOME/Applications"
fi
flags=(-c "$config")
if [[ "$config" == release ]]; then
  flags+=(-Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
fi
swift build "${flags[@]}" --product PhonePilot
swift build "${flags[@]}" --product phonectl
bin="$(swift build -c "$config" --show-bin-path)"
if [[ "$config" == release ]] && LC_ALL=C grep -aFq -e "$HOME/" -e "$PWD/" "$bin/PhonePilot" "$bin/phonectl"; then
  echo "Local path found in release executable" >&2
  exit 1
fi
app="$target/PhonePilot.app"
if [[ -e "$app" ]]; then
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
  expected="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Resources/Info.plist)"
  [[ "$id" == "$expected" ]] || { echo "Existing app has a different identifier. Move it aside before installing." >&2; exit 1; }
fi
if [[ "$mode" != build ]]; then
  for pid in $(pgrep -x PhonePilot || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/PhonePilot" ]]; then
      kill -TERM "$pid"
    fi
  done
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/PhonePilot.icns "$app/Contents/Resources/"
for tool in PhonePilot phonectl; do
  install -m 755 "$bin/$tool" "$app/Contents/MacOS/$tool"
  /usr/bin/codesign --force --sign - "$app/Contents/MacOS/$tool"
done
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict "$app"
touch "$app"
if [[ "$mode" != build ]]; then /usr/bin/open -n "$app"; fi
echo "$app"
