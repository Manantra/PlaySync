#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
app="$root/dist/PlaySync.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
arch=$(uname -m)
codesign --verify --deep --strict "$app"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/PlaySync.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "PlaySync" -srcfolder "$stage" -format UDZO "$root/dist/PlaySync-$version-$arch.dmg"
hdiutil verify "$root/dist/PlaySync-$version-$arch.dmg"
