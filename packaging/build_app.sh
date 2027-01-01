#!/usr/bin/env bash
# Builds dist/TokenSpeed.app: release, arm64 + x86_64, ad-hoc signed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
APP="$ROOT/dist/TokenSpeed.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$ROOT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

FLAGS=(-c release --product TokenSpeed --arch arm64 --arch x86_64)
swift build "${FLAGS[@]}"
BINARY="$APP/Contents/MacOS/TokenSpeed"
cp "$(swift build "${FLAGS[@]}" --show-bin-path)/TokenSpeed" "$BINARY"
# Local symbols carry this Mac's folder names.
strip -S -x "$BINARY"
# SwiftPM records the deployment target as the SDK version, and macOS picks an app's look by that number.
MINIMUM="$(otool -l "$BINARY" | awk '/LC_BUILD_VERSION/ {found = 1} found && $1 == "minos" {print $2; exit}')"
vtool -set-build-version macos "$MINIMUM" "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$WORK/stamped" "$BINARY"
mv "$WORK/stamped" "$BINARY"
chmod +x "$BINARY"

cp -R "$ROOT/Plugins" "$APP/Contents/Resources/Plugins"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"

xcrun --sdk macosx swift "$ROOT/packaging/make_icon.swift" "$WORK/icon.png"
mkdir "$WORK/AppIcon.iconset"
for size in 16 32 128 256 512; do
  sips -z $size $size "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleExecutable</key><string>TokenSpeed</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>com.tokenspeed.app</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>TokenSpeed</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION)"
