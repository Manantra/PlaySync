#!/bin/bash
# Validate the two release installers before uploading them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
artifacts="$(cd "${1:?artifact directory required}" && pwd)"
version="${2:?version required}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
expected=$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$root/pyproject.toml")
[[ "$version" == "$expected" ]] || { echo "Version mismatch"; exit 1; }
digest=f7c6aa1d6eb5cacb7c050bf1e4dce0f488e49a2cf614e49ba3e4727542ad7ddf
for arch in arm64 x86_64; do
  (
    cd "$artifacts/PlaySync-macOS-$arch"
    dmg="PlaySync-$version-$arch.dmg"
    # Accept exactly one checksum for the expected filename, not arbitrary paths.
    [[ $(wc -l < "$dmg.sha256" | tr -d ' ') == 1 ]]
    expected_line=$(shasum -a 256 "$dmg")
    [[ "$(cat "$dmg.sha256")" == "$expected_line" ]]
    hdiutil verify "$dmg" >/dev/null 2>&1
    mount=$(mktemp -d)
    trap 'hdiutil detach "$mount" -quiet 2>/dev/null || true; rmdir "$mount" 2>/dev/null || true' EXIT
    hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
    app="$mount/PlaySync.app"
    # Verify both the real install target and the packaged Finder design.
    [[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]]
    test -s "$mount/.DS_Store"
    test -s "$mount/.background.tiff"
    cmp "$mount/.VolumeIcon.icns" "$app/Contents/Resources/PlaySync.icns"
    codesign --verify --deep --strict "$app"
    [[ "$(lipo -archs "$app/Contents/MacOS/PlaySync")" == "$arch" ]]
    [[ "$(lipo -archs "$app/Contents/MacOS/presence-worker")" == "$arch" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == io.github.manantra.playsync ]]
    echo "$digest  $app/Contents/Resources/PlaySync.elf" | shasum -a 256 -c
    (cd "$app/Contents/Resources/PayloadSources"; shasum -a 256 -c SHA256SUMS; test -s SDK-LICENSE; test -s source/payload/playsync.c)
    for lang in en de; do
      for file in Localizable.strings InfoPlist.strings; do
        plutil -lint "$app/Contents/Resources/$lang.lproj/$file"
        cmp "$app/Contents/Resources/$lang.lproj/$file" "$root/Localization/$lang.lproj/$file"
      done
    done
    echo "Verified $arch installer"
  )
done
