#!/bin/bash
# Builds a release binary and wraps it into dist/MacNotch.app.
set -euo pipefail

cd "$(dirname "$0")"

APP="dist/MacNotch.app"

echo "Building release binary..."
swift build -c release

echo "Creating $APP..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MacNotch" "$APP/Contents/MacOS/MacNotch"
sed -e 's/\$(EXECUTABLE_NAME)/MacNotch/g' -e 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.macnotch.app/g' \
    Sources/MacNotch/Info.plist > "$APP/Contents/Info.plist"
# Info.plist uses an Xcode placeholder for the bundle ID; fill it in for SwiftPM builds.
plutil -replace CFBundleIdentifier -string com.macnotch.app "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature: enough to run locally, not for sharing with others.
# The fixed designated requirement (match by bundle ID, not by binary hash)
# helps macOS keep privacy permissions (Accessibility) across rebuilds.
codesign --force --sign - \
    --identifier com.macnotch.app \
    --requirements '=designated => identifier "com.macnotch.app"' \
    "$APP"

echo "Done: $APP"
