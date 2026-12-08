#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
fixture_dir="$(mktemp -d "${PHOTOCARRY_UI_TEST_PARENT:-${TMPDIR:-/tmp}}/photocarry-ui.XXXXXX")"
trap 'rm -rf "$fixture_dir"' EXIT
app="$fixture_dir/PhotoCarrySmoke.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$fixture_dir/screens"
ditto "$project_dir/App/Samples" "$fixture_dir/沿途 · 示例图库"
ditto "$project_dir/App/Samples" "$app/Contents/Resources/Samples"
cp "$project_dir/App/Brand.png" "$app/Contents/Resources/"
cp "$project_dir/App/Mac-Info.plist" "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string app.photocarry.verification "$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string Smoke "$app/Contents/Info.plist"
sources=("$project_dir"/Sources/PhotoCore/*.swift)
for file in "$project_dir"/Sources/PhotoCarryApp/*.swift; do
    if [[ "$(basename "$file")" != App.swift ]]; then sources+=("$file"); fi
done
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos27.2" "${sources[@]}" "$project_dir/Tests/NativeUI/Smoke.swift" -lsqlite3 -framework AVKit -o "$app/Contents/MacOS/Smoke"
# LaunchServices gives the smoke window the same activation path as a normally opened app.
launch=(open -W -n -a "$app" --stdout "$fixture_dir/ui.log" --stderr "$fixture_dir/ui.err")
if [[ -n "${PHOTOCARRY_UI_READONLY_ROOT:-}" ]]; then
    launch+=(--env "PHOTOCARRY_UI_READONLY_ROOT=$PHOTOCARRY_UI_READONLY_ROOT")
fi
"${launch[@]}" --args "$fixture_dir/沿途 · 示例图库" "$fixture_dir/screens"
cat "$fixture_dir/ui.log"
cat "$fixture_dir/ui.err" >&2
# open reports launch success. The application reports completion after its last assertion.
grep -q '^UI_SMOKE PASS ' "$fixture_dir/ui.log"
if [[ -n "${1:-}" ]]; then
    if [[ -e "$1" ]]; then echo "截图输出目录已存在，请选择新目录。" >&2; exit 2; fi
    ditto "$fixture_dir/screens" "$1"
fi
