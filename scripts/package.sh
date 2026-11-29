#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
output="${PLAYSYNC_OUTPUT_DIR:-$root/dist}"
app="$output/PlaySync.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
arch=$(uname -m)
codesign --verify --deep --strict "$app"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/PlaySync.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "PlaySync" -srcfolder "$stage" -format UDZO "$output/PlaySync-$version-$arch.dmg"
hdiutil verify "$output/PlaySync-$version-$arch.dmg"

(cd "$output" && shasum -a 256 "PlaySync-$version-$arch.dmg" > "PlaySync-$version-$arch.dmg.sha256")
