#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
export MACOSX_DEPLOYMENT_TARGET=13.0
uv sync --locked --python 3.12
swift build -c release
bin="$(swift build -c release --show-bin-path)"
output="${PLAYSYNC_OUTPUT_DIR:-$root/dist}"
mkdir -p "$output"
uv run --no-sync pyinstaller --noconfirm --clean --onefile \
  --name presence-worker --distpath "$root/.build/worker" \
  --workpath "$root/.build/pyinstaller" --specpath "$root/.build" backend/worker.py
app="$output/PlaySync.app"
# Avoid carrying a payload or its source bundle over from an earlier build.
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
rm -f "$app/Contents/Resources/PlaySync.elf"
if [[ -d "$app/Contents/Resources/PayloadSources" ]]; then
  rm -rf "$app/Contents/Resources/PayloadSources"
fi
cp "$bin/PlaySync" "$app/Contents/MacOS/"
cp "$root/.build/worker/presence-worker" "$app/Contents/MacOS/"
if [[ -n "${PLAYSYNC_PAYLOAD_BUNDLE:-}" ]]; then
  bundle="$PLAYSYNC_PAYLOAD_BUNDLE"
  (cd "$bundle" && shasum -a 256 -c SHA256SUMS)
  # Pin the precise candidate, rather than rebuilding independently on each Mac.
  echo "f7c6aa1d6eb5cacb7c050bf1e4dce0f488e49a2cf614e49ba3e4727542ad7ddf  $bundle/PlaySync.elf" | shasum -a 256 -c
  cp "$bundle/PlaySync.elf" "$app/Contents/Resources/PlaySync.elf"
  mkdir -p "$app/Contents/Resources/PayloadSources"
  cp "$bundle"/{sdk-v0.39-source.tar.gz,SDK-LICENSE,BUILD-INFO.txt} "$app/Contents/Resources/PayloadSources/"
  (cd "$app/Contents/Resources/PayloadSources" && shasum -a 256 ../PlaySync.elf sdk-v0.39-source.tar.gz > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
  ditto "$bundle/source" "$app/Contents/Resources/PayloadSources/source"
elif [[ "${INCLUDE_NATIVE_PAYLOAD:-0}" == 1 ]]; then
  make -C payload
  cp payload/PlaySync.elf "$app/Contents/Resources/PlaySync.elf"
fi
cp LICENSE NOTICE "$app/Contents/Resources/"
for lang in en de; do
  ditto "Localization/$lang.lproj" "$app/Contents/Resources/$lang.lproj"
done
cp assets/playsync.svg "$app/Contents/Resources/"
swift scripts/icon.swift "$app/Contents/Resources/PlaySync.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PlaySync</string>
<key>CFBundleIdentifier</key><string>io.github.manantra.playsync</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>de</string></array>
<key>CFBundleName</key><string>PlaySync</string>
<key>CFBundleDisplayName</key><string>PlaySync</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.7.5</string>
<key>CFBundleVersion</key><string>13</string>
<key>PlaySyncReleaseChannel</key><string>beta</string>
<key>CFBundleIconFile</key><string>PlaySync.icns</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSLocalNetworkUsageDescription</key><string>PlaySync connects to your PlayStation on your local network.</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/presence-worker"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '\nBuilt %s\n' "$app"
