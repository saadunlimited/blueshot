#!/bin/bash
# Builds a downloadable Blueshot release: one app that runs on Apple Silicon and Intel Macs (macOS 14+),
# zipped into dist/Blueshot-<version>.zip. Works with just the Xcode Command Line Tools.
#
#   ./release.sh            # version from Resources/Info.plist
#   ./release.sh 1.2        # set the version for this build
#
# Signing (optional, but without it other Macs block the app until the user clicks
# System Settings → Privacy & Security → Open Anyway):
#   DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"   sign for distribution
#   NOTARY_PROFILE=blueshot-notary                                 also notarize + staple
# Create the notary profile once with:
#   xcrun notarytool store-credentials blueshot-notary --apple-id you@example.com --team-id TEAMID
set -euo pipefail
cd "$(dirname "$0")"

PLIST=Resources/Info.plist
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"

# 1. Universal binary. `swift build --arch a --arch b` needs full Xcode, so build each architecture and merge.
for ARCH in arm64 x86_64; do
    echo "Building $ARCH…"
    swift build -c release --triple "$ARCH-apple-macosx14.0" --scratch-path ".build/rel-$ARCH" 2>&1 \
        | grep -vE "^\[[0-9]+/[0-9]+\]" || true
    [ -x ".build/rel-$ARCH/release/Blueshot" ] || { echo "$ARCH build failed"; exit 1; }
done
mkdir -p build
BIN=build/Blueshot-universal
lipo -create .build/rel-arm64/release/Blueshot .build/rel-x86_64/release/Blueshot -output "$BIN"

# 2. App bundle.
APP=build/release/Blueshot.app
rm -rf build/release && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Blueshot"
cp "$PLIST" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET"
"$BIN" --write-iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# 3. Sign.
if [ -n "${DEVELOPER_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP"
else
    echo "note: DEVELOPER_ID not set, so the app is ad-hoc signed (fine for testing; other Macs will warn)"
    codesign --force --sign - --identifier io.github.saadunlimited.blueshot "$APP"
fi
codesign --verify --strict "$APP"

# 4. Zip, notarize, staple.
mkdir -p dist
ZIP="dist/Blueshot-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
if [ -n "${DEVELOPER_ID:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "Notarizing (usually a few minutes)…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP" && ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
    spctl --assess --type execute "$APP" && echo "Gatekeeper accepts it"
fi

echo
echo "Built $ZIP ($(lipo -archs "$APP/Contents/MacOS/Blueshot"), version $VERSION)"
echo "sha256: $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
