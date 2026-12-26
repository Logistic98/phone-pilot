#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
.build/release/Checks
/usr/bin/plutil -lint Resources/Info.plist
icon="$(/usr/bin/plutil -extract CFBundleIconFile raw -o - Resources/Info.plist)"
[[ -s "Resources/$icon" ]]
tmp="$(mktemp -d)"
trap 'rm -r "$tmp"' EXIT
/usr/bin/iconutil -c iconset "Resources/$icon" -o "$tmp/PhonePilot.iconset"
for size in 16 32 128 256 512; do
  for suffix in '' '@2x'; do
    [[ -s "$tmp/PhonePilot.iconset/icon_${size}x${size}${suffix}.png" ]]
  done
done
echo "Icon resources verified"
for file in script/*.sh; do /bin/bash -n "$file"; done
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
hello='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'
actual="$(printf '%s\n' "$hello" | .build/release/phonectl mcp | /usr/bin/plutil -extract result.serverInfo.version raw -o - -)"
[[ "$actual" == "$version" ]] || { echo "MCP version mismatch" >&2; exit 1; }
echo "App and MCP version $version verified"
