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
  -framework AppKit -framework ServiceManagement -framework IOKit \
  Sources/main.swift -o "$APP/Contents/MacOS/Kofein"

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
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Jan Kryhut</string>
  <key>CFBundleIconFile</key><string>Kofein</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

cp Resources/Kofein.icns "$APP/Contents/Resources/Kofein.icns"

# ad-hoc podpis (lokální build, bez Developer ID)
codesign --force --sign - "$APP"
echo "Built $APP — Kofein ${VERSION} (build ${BUILD}, ${BUILD_DATE})"
