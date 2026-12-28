#!/bin/bash
# Đóng gói cho macOS: dist/UTube Rust.app và dist/UTubeRust-<phiên bản>.dmg
# Build nhanh một kiến trúc: ARCHS="aarch64-apple-darwin" installer/mac.sh
set -euo pipefail
cd "$(dirname "$0")/.."

export MACOSX_DEPLOYMENT_TARGET=11.0
ARCHS="${ARCHS:-aarch64-apple-darwin x86_64-apple-darwin}"
TARGET="${CARGO_TARGET_DIR:-target}"
VERSION="$(awk -F'"' '/^version *=/ { print $2; exit }' Cargo.toml)"
APP="dist/UTube Rust.app"
DMG="dist/UTubeRust-$VERSION.dmg"

bins=()
for arch in $ARCHS; do
    # Rust cài không qua rustup thì tự lo phần target
    if command -v rustup >/dev/null; then rustup target add "$arch"; fi
    cargo build --release --target "$arch"
    bins+=("$TARGET/$arch/release/utube-rust")
done

rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${bins[@]}" -output "$APP/Contents/MacOS/utube-rust"

# build.rs ghi app.icns vào OUT_DIR, chỗ này đổi theo bản cargo nên tìm theo tên, lấy tệp mới nhất
icns=""
while IFS= read -r -d '' f; do
    if [[ -z "$icns" || "$f" -nt "$icns" ]]; then icns="$f"; fi
done < <(find "$TARGET" -name app.icns -type f -print0)
[[ -n "$icns" ]] || { echo "Không thấy app.icns trong $TARGET" >&2; exit 1; }
cp "$icns" "$APP/Contents/Resources/app.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>UTube Rust</string>
    <key>CFBundleDisplayName</key><string>UTube Rust</string>
    <key>CFBundleIdentifier</key><string>io.github.davik30062005.utube-rust</string>
    <key>CFBundleExecutable</key><string>utube-rust</string>
    <key>CFBundleIconFile</key><string>app</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ký tạm (ad-hoc): máy Apple Silicon không chạy tệp chưa ký
codesign --force --deep -s - "$APP"
codesign --verify --strict "$APP"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
# hdiutil thỉnh thoảng báo "Resource busy", nhất là trên máy CI: thử lại vài lần
for try in 1 2 3; do
    if hdiutil create -volname "UTube Rust" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$DMG"; then break; fi
    [[ $try -lt 3 ]] || exit 1
    sleep 5
done
echo "Xong: $DMG"
