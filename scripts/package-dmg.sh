#!/bin/bash
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'Usage: %s <Mouser.app> <output.dmg>\n' "$0" >&2
  exit 64
fi

APP="$1"
DMG="$2"
IDENTITY="${MOUSER_SIGNING_IDENTITY:-}"
EXPECTED_ID="ca.glotov.mouser.app"

[[ "$IDENTITY" =~ ^[0-9a-fA-F]{40}$ ]] || {
  printf 'Set MOUSER_SIGNING_IDENTITY to the certificate SHA-1 fingerprint.\n' >&2
  exit 64
}
[ -d "$APP" ] || { printf 'App bundle not found: %s\n' "$APP" >&2; exit 66; }
[ -f "$APP/Contents/Info.plist" ] || { printf 'Missing app metadata.\n' >&2; exit 66; }
[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" = "$EXPECTED_ID" ] || {
  printf 'Unexpected bundle identifier.\n' >&2
  exit 65
}
[ -x "$APP/Contents/MacOS/Mouser" ] || { printf 'Missing Mouser executable.\n' >&2; exit 66; }
ICON_NAME="$(/usr/bin/plutil -extract CFBundleIconFile raw "$APP/Contents/Info.plist" 2>/dev/null)" || {
  printf 'Missing application icon metadata.\n' >&2
  exit 66
}
[ "$ICON_NAME" = AppIcon ] || { printf 'Unexpected application icon name.\n' >&2; exit 65; }
[ -s "$APP/Contents/Resources/AppIcon.icns" ] || { printf 'Missing application icon resource.\n' >&2; exit 66; }
[[ "$DMG" == *.dmg ]] || { printf 'Output path must end in .dmg.\n' >&2; exit 64; }
[ ! -e "$DMG" ] || { printf 'Refusing to overwrite existing file: %s\n' "$DMG" >&2; exit 73; }

TEMP_DIR="$(mktemp -d)"
STAGE="$TEMP_DIR/content"
MOUNT="$TEMP_DIR/mounted"
IMAGE="$TEMP_DIR/Mouser.dmg"
MOUNTED=0
mkdir "$STAGE" "$MOUNT"

cleanup() {
  result=$?
  if [ "$MOUNTED" -eq 1 ] && ! hdiutil detach "$MOUNT" -quiet; then
    printf 'Unable to detach the image. Temporary files remain in %s\n' "$TEMP_DIR" >&2
    exit 1
  fi
  rm -rf "$TEMP_DIR"
  exit "$result"
}
trap cleanup EXIT

/usr/bin/ditto "$APP" "$STAGE/Mouser.app"
/bin/ln -s /Applications "$STAGE/Applications"
codesign --force --sign "$IDENTITY" --deep --timestamp=none "$STAGE/Mouser.app"
codesign --force --sign "$IDENTITY" --identifier "$EXPECTED_ID" --timestamp=none "$STAGE/Mouser.app"
codesign --verify --deep --strict "$STAGE/Mouser.app"

FINGERPRINT="$(printf '%s' "$IDENTITY" | /usr/bin/tr '[:upper:]' '[:lower:]')"
RAW_REQUIREMENT="$(codesign --display -r- "$STAGE/Mouser.app" 2>&1)" || {
  printf 'Unable to read the designated signing requirement.\n' >&2
  exit 65
}
REQUIREMENT="$(printf '%s\n' "$RAW_REQUIREMENT" | /usr/bin/sed -n -e 's/^# designated => //p' -e 's/^designated => //p' | /usr/bin/tr '[:upper:]' '[:lower:]')"
EXPECTED_PATTERN="^identifier \"$EXPECTED_ID\" and certificate (root|leaf) = [Hh]\"$FINGERPRINT\"$"
if [[ ! "$REQUIREMENT" =~ $EXPECTED_PATTERN ]]; then
  printf 'Unexpected signing requirement: %s\n' "$RAW_REQUIREMENT" >&2
  exit 65
fi

hdiutil create -fs HFS+ -format UDZO -volname Mouser -srcfolder "$STAGE" "$IMAGE"
hdiutil verify "$IMAGE" -quiet
hdiutil attach "$IMAGE" -readonly -nobrowse -mountpoint "$MOUNT" -quiet
MOUNTED=1
codesign --verify --deep --strict "$MOUNT/Mouser.app"
/usr/bin/plutil -lint "$MOUNT/Mouser.app/Contents/Info.plist"
[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$MOUNT/Mouser.app/Contents/Info.plist")" = "$EXPECTED_ID" ]
[ "$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$MOUNT/Mouser.app/Contents/Info.plist")" = "12.0" ]
[ "$(/usr/bin/plutil -extract CFBundleIconFile raw "$MOUNT/Mouser.app/Contents/Info.plist")" = "AppIcon" ]
[ -s "$MOUNT/Mouser.app/Contents/Resources/AppIcon.icns" ]
/usr/bin/cmp -s "$STAGE/Mouser.app/Contents/Resources/AppIcon.icns" "$MOUNT/Mouser.app/Contents/Resources/AppIcon.icns"
[ "$(stat -f '%Lp' "$MOUNT/Mouser.app/Contents/MacOS/Mouser")" = 755 ]
[ "$(readlink "$MOUNT/Applications")" = /Applications ]
codesign --display --verbose=4 "$MOUNT/Mouser.app"
/usr/bin/shasum -a 256 "$MOUNT/Mouser.app/Contents/MacOS/Mouser"
hdiutil detach "$MOUNT" -quiet
MOUNTED=0

# Publish the image only after every check passes.
mv -n "$IMAGE" "$DMG"
[ ! -e "$IMAGE" ] || { printf 'Refusing to overwrite existing file: %s\n' "$DMG" >&2; exit 73; }
printf 'DMG=%s\n' "$DMG"
/usr/bin/shasum -a 256 "$DMG"
