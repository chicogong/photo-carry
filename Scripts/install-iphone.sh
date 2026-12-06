#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
team=${1:-${DEVELOPMENT_TEAM:-}}
if [[ -z "$team" || $# -gt 2 ]]; then
    echo '用法：Scripts/install-iphone.sh 开发团队ID [手机UDID]' >&2
    echo 'Xcode 的 Signing & Capabilities 显示团队。多部手机时可从 Xcode 的设备窗口复制 UDID。' >&2
    exit 2
fi
phone=${2:-}
if [[ -z "$phone" ]]; then
    phone=$(xcrun devicectl list devices -j - | python3 -c '
import json, sys
phones = set()
for device in json.load(sys.stdin)["result"]["devices"]:
    properties = device.get("properties", {})
    hw = device.get("hardwareProperties") or properties.get("hardware", {})
    link = device.get("connectionProperties") or properties.get("connection", {})
    state = device.get("deviceProperties") or properties.get("state", {})
    mode = state.get("developerModeStatus", "")
    enabled = mode == "enabled" or (isinstance(mode, dict) and "enabled" in mode)
    if (hw.get("deviceType", "").lower() == "iphone" and hw.get("reality") == "physical"
        and link.get("pairingState") == "paired" and link.get("transportType")
        and enabled and hw.get("udid")):
        phones.add(hw["udid"])
if len(phones) != 1:
    sys.exit("请连接并配对一部启用了开发者模式的 iPhone。多部手机时请指定 UDID。")
print(phones.pop())')
fi
bundle=${PHOTOCARRY_BUNDLE_ID:-app.photocarry.portable}
out="$PWD/dist/iphone/signed"
xcodebuild -project PhotoCarry.xcodeproj -scheme PhotoCarry -configuration Release \
    -destination "id=$phone" -derivedDataPath "$out" -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build
xcrun devicectl device install app --device "$phone" "$out/Build/Products/Release-iphoneos/PhotoCarry.app"
xcrun devicectl device process launch --device "$phone" "$bundle"
