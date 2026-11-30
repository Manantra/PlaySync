#!/bin/bash
# Build the pinned payload and retain the matching SDK source and notices.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
sdk_commit=9e7b5f8ccae6f4bf684de32c5c425d9edbfaeea5
source_archive="$root/.build/sdk-v0.39-source.tar.gz"
output="$root/.build/payload-bundle"
mkdir -p "$root/.build" "$output"
if [[ ! -f "$source_archive" ]]; then
  curl --fail --location --output "$source_archive.tmp" "https://api.github.com/repos/ps5-payload-dev/sdk/tarball/$sdk_commit"
  mv "$source_archive.tmp" "$source_archive"
fi
echo "cb79ec933bb02d6e8369e37d7680daee5cf8705973e161e3583c95719e5bc2e8  $source_archive" | shasum -a 256 -c
./scripts/build-payload.sh
cp payload/PlaySync.elf "$output/"
cp "$source_archive" "$output/"
tar -xOzf "$source_archive" ps5-payload-dev-sdk-9e7b5f8/LICENSE > "$output/SDK-LICENSE"
mkdir -p "$output/source/payload" "$output/source/scripts"
cp payload/playsync.c payload/Makefile payload/README.md "$output/source/payload/"
cp scripts/build-payload.sh "$output/source/scripts/"
cp LICENSE NOTICE "$output/source/"
cat > "$output/source/README.md" <<'DOC'
Build the console service on macOS with Homebrew llvm@18:
    ./scripts/build-payload.sh
The script checks the pinned official SDK archive and builds payload/PlaySync.elf.
The accompanying SDK source archive preserves its original licenses and notices.
To build SDK from that source instead, see its README and Makefile.
DOC
cat > "$output/BUILD-INFO.txt" <<INFO
PlaySync console service 1.1.0
SDK release: v0.39
SDK commit: $sdk_commit
SDK binary archive SHA-256: 88caff348c5f14e7092895823ae84facdaf43d2580663344f839d4cc4b973f0e
SDK source: https://github.com/ps5-payload-dev/sdk/tree/$sdk_commit
Compiler: $("${LLVM_CONFIG:-$(brew --prefix llvm@18)/bin/llvm-config}" --version)
SDK source is included; original notices remain in the archive.
The SDK is mainly GPL-3.0-or-later; individual files specify exceptions.
INFO
(cd "$output" && shasum -a 256 PlaySync.elf sdk-v0.39-source.tar.gz > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
