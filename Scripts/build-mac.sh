#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
destination="${1:-$project_dir/dist}"
scratch="${PHOTOCARRY_BUILD_DIR:-$project_dir/.build}"
mkdir -p "$destination"
if [[ -e "$destination/PhotoCarry.app" ]]; then
    echo "输出目录已有 PhotoCarry.app，请选择新的输出目录。" >&2
    exit 2
fi
args=(--package-path "$project_dir" --scratch-path "$scratch" -c release)
if [[ "${PHOTOCARRY_UNIVERSAL:-0}" == 1 ]]; then args+=(--arch arm64 --arch x86_64); fi
swift build "${args[@]}"
binaries="$(swift build "${args[@]}" --show-bin-path)"
temp_bundle="$(mktemp -d "$destination/.photocarry-build.XXXXXX")"
trap 'rm -rf "$temp_bundle"' EXIT
contents="$temp_bundle/PhotoCarry.app/Contents"
mkdir -p "$contents"/{MacOS,Helpers,Resources}
cp "$binaries/PhotoCarryDesktop" "$contents/MacOS/PhotoCarry"
cp "$binaries/photocarry" "$contents/Helpers/photocarry"
cp "$project_dir/App/Mac-Info.plist" "$contents/Info.plist"
cp "$project_dir/App/PhotoCarry.icns" "$project_dir/App/Brand.png" "$contents/Resources/"
ditto "$project_dir/App/Samples" "$contents/Resources/Samples"
codesign --force --sign - "$contents/Helpers/photocarry"
codesign --force --sign - "$temp_bundle/PhotoCarry.app"
codesign --verify --deep --strict "$temp_bundle/PhotoCarry.app"
mv "$temp_bundle/PhotoCarry.app" "$destination/PhotoCarry.app"
echo "$destination/PhotoCarry.app"

