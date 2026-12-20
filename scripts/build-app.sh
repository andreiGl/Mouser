#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
SCRATCH_PATH="${MOUSER_SCRATCH_PATH:-$ROOT/.build}"
BUILD_DIR="${MOUSER_BUILD_DIR:-$ROOT/build}"

build_args=(
    --package-path "$ROOT"
    --scratch-path "$SCRATCH_PATH"
    --arch arm64
    --configuration release
)

export MACOSX_DEPLOYMENT_TARGET=12.0
xcrun swift build "${build_args[@]}"
bin_path="$(xcrun swift build "${build_args[@]}" --show-bin-path)"
bundle_dir="$BUILD_DIR/Mouser.app"
contents_dir="$bundle_dir/Contents"
mkdir -p "$contents_dir/MacOS" "$contents_dir/Resources"
cp "$bin_path/Mouser" "$contents_dir/MacOS/Mouser"
chmod 755 "$contents_dir/MacOS/Mouser"
cp "$ROOT/Support/Info.plist" "$contents_dir/Info.plist"
cp -R "$bin_path/Mouser_MouserAppSupport.bundle" "$contents_dir/Resources/"
codesign --force --sign - --identifier ca.glotov.mouser.app "$bundle_dir"
