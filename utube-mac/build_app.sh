#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.0.0"
APP="dist/UTube Mac.app"
DMG="dist/UTubeMac-$VERSION.dmg"
BIN="build/utube-mac"
ARCH="$(uname -m)"

mkdir -p build /tmp/swift-module-cache
swiftc -O \
    -target "${ARCH}-apple-macosx12.0" \
    -module-cache-path /tmp/swift-module-cache \
    -framework AppKit \
    -framework AVFoundation \
    -framework CoreMedia \
    -framework CoreGraphics \
    -framework QuartzCore \
    -framework MediaPlayer \
    -framework MediaToolbox \
    -framework Carbon \
    -framework AudioToolbox \
    -framework Network \
    -o "$BIN" \
    Sources/UTubeMac/*.swift

strip -x "$BIN" || true

rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/utube-mac"
"$BIN" --write-icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>UTube Mac</string>
    <key>CFBundleDisplayName</key><string>UTube Mac</string>
    <key>CFBundleIdentifier</key><string>io.github.utube-mac.native</string>
    <key>CFBundleExecutable</key><string>utube-mac</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
</dict>
</plist>
PLIST

codesign --force --deep -s - "$APP"
codesign --verify --strict "$APP"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "UTube Mac" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$DMG"
echo "Done: $APP and $DMG"
