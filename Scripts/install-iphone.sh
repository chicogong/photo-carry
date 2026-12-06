#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 2 ]]; then
    echo '用法：Scripts/install-iphone.sh 开发团队ID 已配对iPhone的UDID' >&2
    echo '可在 Xcode 的 Signing & Capabilities 和 xcrun devicectl list devices 中查看。' >&2
    exit 2
fi
team=$1
phone=$2
bundle=${PHOTOCARRY_BUNDLE_ID:-app.photocarry.portable}
out="$PWD/dist/iphone/signed"
xcodebuild -project PhotoCarry.xcodeproj -scheme PhotoCarry -configuration Release \
    -destination "id=$phone" -derivedDataPath "$out" -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build
xcrun devicectl device install app --device "$phone" "$out/Build/Products/Release-iphoneos/PhotoCarry.app"
xcrun devicectl device process launch --device "$phone" "$bundle"
