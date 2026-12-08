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
args+=(--arch arm64)
swift build "${args[@]}"
binaries="$(swift build "${args[@]}" --show-bin-path)"
temp_bundle="$(mktemp -d "$destination/.photocarry-build.XXXXXX")"
trap 'rm -rf "$temp_bundle"' EXIT
contents="$temp_bundle/PhotoCarry.app/Contents"
mkdir -p "$contents"/{MacOS,Helpers,Resources}
cp "$binaries/PhotoCarryDesktop" "$contents/MacOS/PhotoCarry"
# SwiftUI's video player resolves its AVKit superclass at runtime on macOS.
for arch in $(lipo -archs "$contents/MacOS/PhotoCarry"); do
    if ! otool -arch "$arch" -l "$contents/MacOS/PhotoCarry" | awk '
        $1 == "cmd" { command = $2 }
        command == "LC_LOAD_DYLIB" && $1 == "name" && $2 ~ /\/AVKit\.framework\// { found = 1 }
        END { exit !found }'; then
        echo "构建失败：$arch 可执行文件缺少 AVKit 播放依赖。" >&2
        exit 1
    fi
done
cp "$binaries/photocarry" "$contents/Helpers/photocarry"
xcrun strip -S -x "$contents/MacOS/PhotoCarry" "$contents/Helpers/photocarry"
cp "$project_dir/App/Mac-Info.plist" "$contents/Info.plist"
cp "$project_dir/App/PhotoCarry.icns" "$project_dir/App/Brand.png" "$contents/Resources/"
cp "$project_dir/LICENSE" "$project_dir/NOTICE" "$contents/Resources/"
ditto "$project_dir/App/Samples" "$contents/Resources/Samples"
codesign --force --sign - "$contents/Helpers/photocarry"
codesign --force --sign - "$temp_bundle/PhotoCarry.app"
codesign --verify --deep --strict "$temp_bundle/PhotoCarry.app"
mv "$temp_bundle/PhotoCarry.app" "$destination/PhotoCarry.app"
echo "$destination/PhotoCarry.app"

