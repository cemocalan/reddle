#!/bin/bash
# Builds dist/Reddle.app. Set SIGN_ID to a codesigning identity to sign with it. The default signs for this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${VERSION:-1.0}"
artwork=ios/Reddle/Assets.xcassets/AppIcon.appiconset/icon.png
swift build -c release & build=$!
if [ ! -f .build/Reddle.icns ] || [ scripts/icon.swift -nt .build/Reddle.icns ] || [ "$artwork" -nt .build/Reddle.icns ]; then
  mkdir -p .build
  swift scripts/icon.swift .build/Reddle.iconset
  iconutil -c icns .build/Reddle.iconset -o .build/Reddle.icns
fi
wait $build
bin="$(swift build -c release --show-bin-path)"
out=dist/Reddle.app
rm -rf "$out" && mkdir -p "$out/Contents/MacOS" "$out/Contents/Helpers" "$out/Contents/Resources/skill/reddle"
cp "$bin/ReddleApp" "$out/Contents/MacOS/Reddle"
cp "$bin/reddle" "$out/Contents/Helpers/reddle"
cp .build/Reddle.icns "$out/Contents/Resources/"
cp LICENSE "$out/Contents/Resources/"
cp skill/reddle/SKILL.md "$out/Contents/Resources/skill/reddle/"
cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.reddle.mac</string>
  <key>CFBundleName</key><string>Reddle</string>
  <key>CFBundleDisplayName</key><string>Reddle</string>
  <key>CFBundleExecutable</key><string>Reddle</string>
  <key>CFBundleIconFile</key><string>Reddle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>app.reddle.mac</string>
    <key>CFBundleURLSchemes</key><array><string>reddle</string></array>
  </dict></array>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --options runtime --sign "${SIGN_ID:--}" "$out/Contents/Helpers/reddle"
codesign --force --options runtime --sign "${SIGN_ID:--}" "$out"
codesign --verify --strict "$out"
echo "Built $out"
