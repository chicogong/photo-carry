#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/dist/iphone"
mkdir -p "$out"
xcodebuild -project PhotoCarry.xcodeproj -scheme PhotoCarry -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$out/device" CODE_SIGNING_ALLOWED=NO build
stage=$(mktemp -d "$out/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
ditto "$out/device/Build/Products/Release-iphoneos/PhotoCarry.app" "$stage/Payload/PhotoCarry.app"
xcrun strip -S -x "$stage/Payload/PhotoCarry.app/PhotoCarry"
ditto -c -k --keepParent "$stage/Payload" "$stage/PhotoCarry-unsigned.ipa"
mv "$stage/PhotoCarry-unsigned.ipa" "$out/PhotoCarry-unsigned.ipa"
