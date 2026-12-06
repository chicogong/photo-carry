#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/dist/iphone"
mkdir -p "$out"
# Match a device type to an installed runtime, then test only on a new disposable simulator.
match=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime: continue
    version = tuple(map(int, runtime.rsplit("iOS-", 1)[1].split("-")))
    for d in devices:
        kind = d.get("deviceTypeIdentifier", "")
        if "SimDeviceType.iPhone-" in kind and d.get("isAvailable"):
            choices.append((version, kind, runtime))
if not choices: sys.exit("没有可用的 iPhone 模拟器运行时")
_, kind, runtime = max(choices)
print(kind, runtime)')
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
