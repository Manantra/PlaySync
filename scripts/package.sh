#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
output="$(cd "${PLAYSYNC_OUTPUT_DIR:-$root/dist}" && pwd)"
app="$output/PlaySync.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
arch=$(uname -m)
codesign --verify --deep --strict "$app"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

# Draw a native-resolution and Retina background and combine both sizes.
swift scripts/installer-background.swift "$stage/background.png"
tiffutil -cathidpicheck "$stage/background.1x.png" "$stage/background.2x.png" -out "$stage/background.tiff"

# dmgbuild writes the Finder layout without opening windows or relying on
# GUI automation. Do not hide the app extension via FinderInfo: that would
# invalidate strict code-signing verification.
uv run --locked dmgbuild -s scripts/dmg-settings.py \
  -D "app=$app" -D "background=$stage/background.tiff" --no-hidpi \
  "PlaySync" "$stage/PlaySync-$version-$arch.dmg"
hdiutil verify "$stage/PlaySync-$version-$arch.dmg"
mv "$stage/PlaySync-$version-$arch.dmg" "$output/PlaySync-$version-$arch.dmg"

(cd "$output" && shasum -a 256 "PlaySync-$version-$arch.dmg" > "PlaySync-$version-$arch.dmg.sha256")
