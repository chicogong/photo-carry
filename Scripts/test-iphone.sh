#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/dist/iphone"
mkdir -p "$out"
# A clean runner can have the runtime installed without any pre-created phones.
match=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
for runtime in json.load(sys.stdin)["runtimes"]:
    if runtime["identifier"].endswith(".iOS-27-2") and runtime["isAvailable"]:
        phones = [d["identifier"] for d in runtime["supportedDeviceTypes"] if ".iPhone-" in d["identifier"]]
        if phones:
            preferred = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
            print(preferred if preferred in phones else phones[0], runtime["identifier"])
            break
else:
    sys.exit("请先安装支持 iPhone 的 iOS 27.2 模拟器运行时")')
read -r kind runtime <<< "$match"
phone=$(xcrun simctl create "PhotoCarry UI" "$kind" "$runtime")
trap 'xcrun simctl shutdown "$phone" >/dev/null 2>&1 || true; xcrun simctl delete "$phone"' EXIT
xcrun simctl boot "$phone"
xcrun simctl bootstatus "$phone" -b
result=$(mktemp -d "$out/test.XXXXXX")/Phone.xcresult
status=0
xcodebuild -project PhotoCarry.xcodeproj -scheme PhotoCarry -destination "id=$phone" \
    -derivedDataPath "$out/simulator" -resultBundlePath "$result" -parallel-testing-enabled NO test || status=$?
if [[ -d "$result" ]]; then
    xcrun xcresulttool export attachments --path "$result" --output-path "$out/screens" || true
fi
exit "$status"
