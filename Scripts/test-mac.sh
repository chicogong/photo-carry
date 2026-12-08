#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
toolchain_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
args=(--package-path "$project_dir")
if [[ -n "${PHOTOCARRY_BUILD_DIR:-}" ]]; then args+=(--scratch-path "$PHOTOCARRY_BUILD_DIR"); fi
if [[ -d "$toolchain_dir/usr/lib/swift/host/plugins/testing" ]]; then
    args+=(-Xswiftc -plugin-path -Xswiftc "$toolchain_dir/usr/lib/swift/host/plugins/testing")
fi
xcrun swift test "${args[@]}" "$@"

