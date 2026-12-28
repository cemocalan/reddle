#!/bin/bash
# Builds the iPhone app.
#   scripts/ios.sh          for the simulator: .build/ios/Build/Products/Debug-iphonesimulator/Reddle.app
#   scripts/ios.sh TEAM     for your own iPhone, signed with your Apple team: dist/Reddle.ipa
# Set BUNDLE_ID to a unique identifier registered to your team for a device build.
set -euo pipefail
cd "$(dirname "$0")/.."
common=(-project ios/Reddle.xcodeproj -scheme Reddle -derivedDataPath .build/ios -jobs 4 -quiet)
if [ $# = 0 ]; then
  exec xcodebuild "${common[@]}" -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
fi
out=.build/ios-archive
if [ -n "${BUNDLE_ID:-}" ]; then common+=("PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID"); fi
rm -rf "$out" && mkdir -p "$out" dist
xcodebuild "${common[@]}" -configuration Release -destination 'generic/platform=iOS' -archivePath "$out/Reddle.xcarchive" DEVELOPMENT_TEAM="$1" MARKETING_VERSION="${VERSION:-1.0}" CURRENT_PROJECT_VERSION="$(date +%y%m%d%H%M)" archive
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>method</key><string>debugging</string><key>teamID</key><string>$1</string><key>signingStyle</key><string>automatic</string></dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$out/Reddle.xcarchive" -exportPath "$out" -exportOptionsPlist "$out/export.plist" -quiet
mv "$out/Reddle.ipa" dist/Reddle.ipa
echo "Built dist/Reddle.ipa"
