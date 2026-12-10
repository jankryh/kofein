#!/bin/bash
# Builds build/Kofein.app (arm64). Version from ./VERSION, build number auto-increments in ./BUILD_NUMBER.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Kofein.app

VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD=$(( $(cat BUILD_NUMBER 2>/dev/null || echo 0) + 1 ))
echo "$BUILD" > BUILD_NUMBER
BUILD_DATE="$(date '+%Y-%m-%d %H:%M')"
COMMIT=""
if git rev-parse --short HEAD >/dev/null 2>&1; then COMMIT="$(git rev-parse --short HEAD)"; fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target arm64-apple-macos13.0 \
  -framework AppKit -framework ServiceManagement -framework IOKit -framework Security -framework CryptoKit -framework Carbon -framework UserNotifications \
  Sources/KofeinCore/Core.swift Sources/main.swift -o "$APP/Contents/MacOS/Kofein"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kofein</string>
  <key>CFBundleDisplayName</key><string>Kofein</string>
  <key>CFBundleIdentifier</key><string>cz.kryhut.kofein</string>
  <key>CFBundleExecutable</key><string>Kofein</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>KofeinBuildDate</key><string>${BUILD_DATE}</string>
  <key>KofeinCommit</key><string>${COMMIT}</string>
  <key>KofeinRepo</key><string>${KOFEIN_REPO:-jankryh/kofein}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>cs</string><string>sk</string></array>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Jan Kryhut</string>
  <key>CFBundleIconFile</key><string>Kofein</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>cz.kryhut.kofein</string>
    <key>CFBundleURLSchemes</key><array><string>kofein</string></array>
  </dict></array>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

cp Resources/Kofein.icns "$APP/Contents/Resources/Kofein.icns"
cp Resources/update_public_key.txt "$APP/Contents/Resources/update_public_key.txt"
cp Tools/kofein "$APP/Contents/Resources/kofein" && chmod 755 "$APP/Contents/Resources/kofein"
for lang in en cs sk; do
  mkdir -p "$APP/Contents/Resources/$lang.lproj"
  plutil -lint -s "Resources/$lang.lproj/Localizable.strings"
  cp "Resources/$lang.lproj/Localizable.strings" "$APP/Contents/Resources/$lang.lproj/"
done

# Code signing:
#   - Developer ID (preferred): set SIGN_IDENTITY, or it is auto-detected from the keychain
#     ("Developer ID Application: …"). Signed with hardened runtime + secure timestamp,
#     which is what notarization requires.
#   - Otherwise ad-hoc (local builds only; Gatekeeper will warn on other Macs).
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [[ -n "$SIGN_IDENTITY" && "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
  echo "Signed with: $SIGN_IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (no Developer ID found)"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP — Kofein ${VERSION} (build ${BUILD}, ${BUILD_DATE})"
