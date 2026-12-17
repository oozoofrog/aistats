#!/bin/bash
# Build, inside-out sign, notarize, staple (BOTH .app and .dmg), and Gatekeeper-verify
# a Universal (arm64 + x86_64) Cydeck release DMG from a clean git ref.
set -euo pipefail

REF="${1:?Usage: scripts/release-dmg.sh <git-ref> <output-dir>}"
OUT_DIR="${2:?Usage: scripts/release-dmg.sh <git-ref> <output-dir>}"
IDENTITY="${CYDECK_SIGN_IDENTITY:-670AE36017DF75E6282F167B3EC174FEE7CEDC68}"
ASC_HELPER="${CYDECK_ASC_HELPER:-$HOME/.agents/skills/app-store-release/scripts/asc_credentials.py}"

mkdir -p "$OUT_DIR/src" "$OUT_DIR/tmp" "$OUT_DIR/stage"
git archive "$REF" | tar -x -C "$OUT_DIR/src"
cd "$OUT_DIR/src"

echo "=== 1. Universal Release Build (arm64 + x86_64) ==="
TMPDIR="$OUT_DIR/tmp" swift build --scratch-path "$OUT_DIR/univ" -c release --arch arm64 --arch x86_64 --product cydeck
TMPDIR="$OUT_DIR/tmp" swift build --scratch-path "$OUT_DIR/univ" -c release --arch arm64 --arch x86_64 --product CydeckMenu
BIN=$(TMPDIR="$OUT_DIR/tmp" swift build --scratch-path "$OUT_DIR/univ" -c release --arch arm64 --arch x86_64 --show-bin-path)

echo "=== 2. Stage Universal Cydeck.app ==="
APP="$OUT_DIR/stage/Cydeck.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/CydeckMenu" "$APP/Contents/MacOS/CydeckMenu"
cp "$BIN/cydeck" "$APP/Contents/MacOS/cydeck"
cp -R "$BIN/Cydeck_CydeckMenu.bundle" "$APP/Contents/Resources/"
if [ -d "$BIN/Swiftal_SwiftalMetal.bundle" ]; then
  cp -R "$BIN/Swiftal_SwiftalMetal.bundle" "$APP/Contents/Resources/"
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
CLI_VER=$("$APP/Contents/MacOS/cydeck" version)
test "$VER" = "$CLI_VER"
lipo -archs "$APP/Contents/MacOS/CydeckMenu"
lipo -archs "$APP/Contents/MacOS/cydeck"

echo "=== 3. Inside-Out Developer ID Signing ==="
codesign --force --timestamp --sign "$IDENTITY" "$APP/Contents/Resources/Cydeck_CydeckMenu.bundle"
if [ -d "$APP/Contents/Resources/Swiftal_SwiftalMetal.bundle" ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$APP/Contents/Resources/Swiftal_SwiftalMetal.bundle"
fi
codesign --force --options runtime --timestamp --identifier com.oozoofrog.cydeck.cli --sign "$IDENTITY" "$APP/Contents/MacOS/cydeck"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/MacOS/CydeckMenu"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --strict "$APP/Contents/Resources/Cydeck_CydeckMenu.bundle"
if [ -d "$APP/Contents/Resources/Swiftal_SwiftalMetal.bundle" ]; then
  codesign --verify --strict "$APP/Contents/Resources/Swiftal_SwiftalMetal.bundle"
fi

echo "=== 4. Notarize & Staple Cydeck.app (so extracted .app carries offline ticket) ==="
APP_ZIP="$OUT_DIR/Cydeck-$VER-app.zip"
rm -f "$APP_ZIP"
ditto -c -k --keepParent "$APP" "$APP_ZIP"
python3 "$ASC_HELPER" exec --key team-admin -- \
  /bin/sh -c 'xcrun notarytool submit "$1" --key "$ASC_KEY_FILEPATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait' _ "$APP_ZIP"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
syspolicy_check distribution "$APP"

echo "=== 5. Package, Sign, Notarize & Staple Universal DMG ==="
DMG_ROOT="$OUT_DIR/dmg-root"
rm -rf "$DMG_ROOT"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/Cydeck.app"
ln -s /Applications "$DMG_ROOT/Applications"
DMG="$OUT_DIR/Cydeck-$VER-universal.dmg"
rm -f "$DMG"
hdiutil create -volname "Cydeck $VER" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"
python3 "$ASC_HELPER" exec --key team-admin -- \
  /bin/sh -c 'xcrun notarytool submit "$1" --key "$ASC_KEY_FILEPATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait' _ "$DMG"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "=== 6. Final Gatekeeper & Stapled App Verification Inside DMG ==="
spctl -a -t open --context context:primary-signature -v "$DMG"
MNT="$OUT_DIR/mnt"
rm -rf "$MNT"
mkdir -p "$MNT"
hdiutil attach "$DMG" -mountpoint "$MNT" -nobrowse -readonly
trap 'hdiutil detach "$MNT" 2>/dev/null || true' EXIT
xcrun stapler validate "$MNT/Cydeck.app"
syspolicy_check distribution "$MNT/Cydeck.app"
spctl -a -t exec -vv "$MNT/Cydeck.app"
hdiutil detach "$MNT"
trap - EXIT

echo "=== 7. Package the signed CLI for local MCP clients ==="
python3 scripts/package-mcpb.py "$APP" "$OUT_DIR"
MCPB="$OUT_DIR/Cydeck-$VER-universal.mcpb"
python3 scripts/release-manifest.py "$DMG"
FEED="$OUT_DIR/cydeck-update.json"
shasum -a 256 "$DMG" "$MCPB" "$FEED" | tee "$OUT_DIR/sha256.txt"
echo "Attach all three files to the GitHub release: $DMG $MCPB $FEED"
