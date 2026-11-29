#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
version=v0.39
archive="$root/.build/sdk-$version.zip"
sdk="$root/.build/sdk-$version/ps5-payload-sdk"
mkdir -p "$root/.build"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --output "$archive" "https://github.com/ps5-payload-dev/sdk/releases/download/$version/ps5-payload-sdk.zip"
fi
echo "88caff348c5f14e7092895823ae84facdaf43d2580663344f839d4cc4b973f0e  $archive" | shasum -a 256 -c
mkdir -p "$(dirname "$sdk")"
unzip -oq "$archive" -d "$(dirname "$sdk")"
export PS5_PAYLOAD_SDK="$sdk"
if [[ -z "${LLVM_CONFIG:-}" ]]; then
  export LLVM_CONFIG="$(brew --prefix llvm@18)/bin/llvm-config"
fi
make -B -C payload "${1:-all}"
