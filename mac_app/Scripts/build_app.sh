#!/bin/bash
# Builds "Postcard.app" from the App SwiftPM package and signs it.
#
#   Scripts/build_app.sh            release build into mac_app/build/
#   Scripts/build_app.sh --debug    debug build (faster, for trying changes)
#
# Signing uses the first "Apple Development" identity in the keychain, or ad-hoc signing
# if there is none. Override with SIGN_IDENTITY="..." Scripts/build_app.sh

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PKG="$ROOT/App"
OUT="$ROOT/build"
NAME="Postcard"
BUNDLE_ID="com.sujayalaspure.TravelLocationExtractor"
VERSION="0.3.0"
CONFIG="release"
[[ "${1:-}" == "--debug" ]] && CONFIG="debug"

echo "Building ($CONFIG)…"
swift build --package-path "$APP_PKG" -c "$CONFIG" --product TravelLocationExtractor
BIN="$(swift build --package-path "$APP_PKG" -c "$CONFIG" --show-bin-path)/TravelLocationExtractor"

# The `tle` command-line tool ships inside the app (Contents/MacOS/tle) so AI agents can run
# `tle mcp` with no separate install.
echo "Building tle ($CONFIG)…"
CORE_PKG="$ROOT/TLECore"
swift build --package-path "$CORE_PKG" -c "$CONFIG" --product tle
TLE_BIN="$(swift build --package-path "$CORE_PKG" -c "$CONFIG" --show-bin-path)/tle"

APP="$OUT/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/TravelLocationExtractor"
cp "$TLE_BIN" "$APP/Contents/MacOS/tle"
# App icon (regenerate with: swift Scripts/make_icon.swift)
cp "$APP_PKG/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# On-device models for natural-language search (~110 MB, git-ignored; see Models/README.md).
# Without them the app still works; search inside photos and videos is just unavailable.
MODELS="$ROOT/Models"
if [[ -d "$MODELS/mobileclip_s0_image.mlpackage" && -d "$MODELS/mobileclip_s0_text.mlpackage" \
      && -f "$MODELS/vocab.json" && -f "$MODELS/merges.txt" ]]; then
    mkdir -p "$APP/Contents/Resources/Models"
    cp -R "$MODELS/mobileclip_s0_image.mlpackage" "$MODELS/mobileclip_s0_text.mlpackage" \
          "$MODELS/vocab.json" "$MODELS/merges.txt" "$APP/Contents/Resources/Models/"
else
    echo "warning: MobileCLIP models not found in $MODELS; search inside photos/videos will be unavailable."
    echo "         Download them with the commands in Models/README.md."
fi

# SwiftPM resource bundles (e.g. TLECore's SCHEMA.md) must sit next to the executable's bundle resources.
BIN_DIR="$(dirname "$BIN")"
for bundle in "$BIN_DIR"/*.bundle; do
    [[ -e "$bundle" ]] && cp -R "$bundle" "$APP/Contents/Resources/"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>TravelLocationExtractor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleAllowMixedLocalizations</key><true/>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>© 2026 Sujay Alaspure</string>
    <key>NSMicrophoneUsageDescription</key><string>The microphone is used only while you dictate a note.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>Speech recognition turns your dictation into note text.</string>
</dict>
</plist>
PLIST

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
if [[ -n "$IDENTITY" ]]; then
    echo "Signing with: $IDENTITY"
    # Hardened runtime blocks the microphone unless the audio-input entitlement is present.
    ENTITLEMENTS="$(dirname "$APP")/TravelLocationExtractor.entitlements"
    cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
ENT
    # Sign the helper first so the app's signature seals a signed tle.
    codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP/Contents/MacOS/tle"
    codesign --force --deep --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
else
    echo "No Apple Development identity found; signing ad hoc."
    codesign --force --sign - "$APP/Contents/MacOS/tle"
    codesign --force --deep --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"

# Copy (not move) into /Applications so build/ stays intact.
rm -rf "/Applications/$NAME.app"
cp -R "$APP" /Applications/

echo ""
echo "Built: $APP"
echo "Run:   open \"$APP\""
echo "Installed: /Applications/$NAME.app"
