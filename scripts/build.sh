#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
export MACOSX_DEPLOYMENT_TARGET=13.0
uv sync --locked --python 3.12
swift build -c release
bin="$(swift build -c release --show-bin-path)"
mkdir -p dist
uv run --no-sync pyinstaller --noconfirm --clean --onefile \
  --name presence-worker --distpath "$root/.build/worker" \
  --workpath "$root/.build/pyinstaller" --specpath "$root/.build" backend/worker.py
app="$root/dist/PlaySync.app"
# Do not carry an ELF over from an earlier local build.
if [[ -f "$app/Contents/Resources/PlaySync.elf" ]]; then
  rm "$app/Contents/Resources/PlaySync.elf"
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/PlaySync" "$app/Contents/MacOS/"
cp "$root/.build/worker/presence-worker" "$app/Contents/MacOS/"
payload="$root/local-assets/PlaySync.elf"
if [[ "${INCLUDE_LOCAL_PAYLOAD:-0}" == 1 && -f "$payload" ]]; then
  echo "dfe143b4d101725530e35e3b975e817853be6076094db7e5e66abb5024cc6013  $payload" | shasum -a 256 -c
  cp "$payload" "$app/Contents/Resources/PlaySync.elf"
fi
cp LICENSE NOTICE "$app/Contents/Resources/"
cp assets/playsync.svg "$app/Contents/Resources/"
swift scripts/icon.swift "$app/Contents/Resources/PlaySync.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PlaySync</string>
<key>CFBundleIdentifier</key><string>io.github.manantra.playsync</string>
<key>CFBundleName</key><string>PlaySync</string>
<key>CFBundleDisplayName</key><string>PlaySync</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleVersion</key><string>3</string>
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
