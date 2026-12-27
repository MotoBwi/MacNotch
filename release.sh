#!/bin/bash
# Builds a signed, notarized, installable DMG: dist/MacNotch.dmg
#
# Needs:
#   1. A "Developer ID Application" certificate in the login keychain.
#   2. Notary credentials saved once with:
#        xcrun notarytool store-credentials MacNotch --apple-id <you@example.com> --team-id <TEAMID>
#
# Usage:
#   ./release.sh                     # sign + notarize
#   SKIP_NOTARIZE=1 ./release.sh     # sign only (for testing)
#
# Optional env:
#   SIGN_IDENTITY   certificate name (default: first Developer ID Application found)
#   NOTARY_PROFILE  keychain profile name (default: MacNotch)
set -euo pipefail

cd "$(dirname "$0")"

APP="dist/MacNotch.app"
DMG="dist/MacNotch.dmg"
NOTARY_PROFILE="${NOTARY_PROFILE:-MacNotch}"
SIGN_IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning \
    | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"')}"

if [ -z "$SIGN_IDENTITY" ]; then
    echo "No Developer ID Application certificate found." >&2
    exit 1
fi
echo "Signing with: $SIGN_IDENTITY"

# 1. Universal release binary (Apple Silicon + Intel).
echo "Building universal binary..."
# Build each architecture separately (multi-arch in one call needs full Xcode),
# then merge them with lipo.
# A separate scratch folder per arch keeps their build databases apart.
swift build -c release --triple arm64-apple-macosx15.0 --scratch-path .build/release-arm64
swift build -c release --triple x86_64-apple-macosx15.0 --scratch-path .build/release-x86_64
# Ask SwiftPM where each binary is (the folder layout differs between toolchains).
ARM_DIR=$(swift build -c release --triple arm64-apple-macosx15.0 --scratch-path .build/release-arm64 --show-bin-path)
X86_DIR=$(swift build -c release --triple x86_64-apple-macosx15.0 --scratch-path .build/release-x86_64 --show-bin-path)
BIN=".build/MacNotch-universal"
lipo -create -output "$BIN" "$ARM_DIR/MacNotch" "$X86_DIR/MacNotch"

# 2. App bundle.
rm -rf "$APP" "$DMG"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacNotch"
sed -e 's/\$(EXECUTABLE_NAME)/MacNotch/g' -e 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.macnotch.app/g' \
    Sources/MacNotch/Info.plist > "$APP/Contents/Info.plist"
# Info.plist uses an Xcode placeholder for the bundle ID; fill it in for SwiftPM builds.
plutil -replace CFBundleIdentifier -string com.macnotch.app "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 3. Sign the app with Hardened Runtime (required for notarization).
codesign --force --options runtime --timestamp \
    --entitlements MacNotch.entitlements \
    --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

# 4. DMG with a drag-to-Applications shortcut.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "MacNotch" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"

# 5. Notarize and staple.
if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
    echo "Skipped notarization. Signed DMG: $DMG"
    exit 0
fi
echo "Submitting to Apple notary service (can take a few minutes)..."
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"

echo "Done: $DMG (signed + notarized)"
