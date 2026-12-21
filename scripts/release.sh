#!/bin/bash
# Builds a local DMG and submits it to Apple for notarization. Does not publish it.
# Use a Developer ID Application certificate and a profile from notarytool store-credentials.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${DEVELOPER_ID:?Set DEVELOPER_ID to your Developer ID Application signing identity}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile name}"

mkdir -p build
output="$(mktemp -d "$PWD/build/release.XXXXXX")"
stage="$output/volume"
mkdir "$stage"

xcodebuild -project QR.xcodeproj -scheme QR -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$PWD/build/ReleaseData" \
    CODE_SIGNING_ALLOWED=NO build

app="$stage/QR.app"
ditto "$PWD/build/ReleaseData/Build/Products/Release/QR.app" "$app"
lipo "$app/Contents/MacOS/QR" -verify_arch arm64 x86_64
codesign --force --options runtime --timestamp --entitlements Config/QR.entitlements \
    --sign "$DEVELOPER_ID" "$app"
codesign --verify --strict --verbose "$app"

ln -s /Applications "$stage/Applications"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
image="$output/QR-$version.dmg"
hdiutil create -volname QR -srcfolder "$stage" -format UDZO "$image"
codesign --timestamp --sign "$DEVELOPER_ID" "$image"
codesign --verify --strict --verbose "$image"
xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$image"
xcrun stapler validate "$image"
printf 'Notarized disk image at %s\n' "$image"
