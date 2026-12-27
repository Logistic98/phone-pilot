#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
archive="PhonePilot-$version-macOS-universal.zip"
mkdir -p dist
out="$PWD/dist"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
app="$temp/PhonePilot.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
export COPYFILE_DISABLE=1
install -m 644 Resources/Info.plist "$app/Contents/"
install -m 644 Resources/PhonePilot.icns "$app/Contents/Resources/"

# Start with an empty bundle. Never copy a local installation or its metadata.
for arch in arm64 x86_64; do
  flags=(-c release --scratch-path "$temp/build" --triple "$arch-apple-macosx"
         -Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
  for tool in PhonePilot phonectl; do
    swift build "${flags[@]}" --product "$tool"
  done
  bin="$(swift build "${flags[@]}" --show-bin-path)"
  for tool in PhonePilot phonectl; do
    /usr/bin/strip -S -x -o "$temp/$tool-$arch" "$bin/$tool"
  done
done

for tool in PhonePilot phonectl; do
  exe="$app/Contents/MacOS/$tool"
  /usr/bin/lipo -create "$temp/$tool-arm64" "$temp/$tool-x86_64" -output "$exe"
  /usr/bin/lipo "$exe" -verify_arch arm64 x86_64
  chmod 755 "$exe"
  /usr/bin/codesign --force --sign - "$exe"
done
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict --all-architectures "$app"
if LC_ALL=C grep -aFrl -e "$HOME/" -e "$PWD/" -e "$temp/" "$app"; then
  echo "Local path found in release bundle" >&2
  exit 1
fi

# Exclude extended attributes, account IDs and AppleDouble entries.
(cd "$temp" && /usr/bin/zip -q -X -r "$archive" PhonePilot.app)
mv "$temp/$archive" "$out/$archive"
(cd "$out" && /usr/bin/shasum -a 256 "$archive" > "$archive.sha256")
echo "$out/$archive"
