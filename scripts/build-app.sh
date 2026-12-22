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

icon_dir="$(mktemp -d "${TMPDIR:-/tmp}/mouser-icon.XXXXXX")"
trap 'rm -rf "$icon_dir"' EXIT
icon_set="$icon_dir/AppIcon.iconset"
mkdir "$icon_set"
artwork="$ROOT/Sources/MouserAppSupport/Resources/MouserMouseMask.png"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$artwork" --out "$icon_set/icon_${size}x${size}.png" >/dev/null
    double_size=$((size * 2))
    /usr/bin/sips -z "$double_size" "$double_size" "$artwork" --out "$icon_set/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$icon_set" -o "$contents_dir/Resources/AppIcon.icns"
rm -rf "$icon_dir"
trap - EXIT

codesign --force --sign - --identifier ca.glotov.mouser.app "$bundle_dir"
