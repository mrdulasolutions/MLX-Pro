#!/bin/bash
# Dependency-light checks for a clean checkout. SwiftPM may fetch pinned packages on the first build.
set -euo pipefail
cd "$(dirname "$0")/.."
python="${PYTHON:-python3}"
"$python" -IBS Tests/check-source.py
for suite in context_window knowledge mcp_client runtime tool_policy; do
    "$python" -IBS -m unittest discover -s Tests -p "test_$suite.py"
done

scratch="$(mktemp -d "${TMPDIR:-/tmp}/mlx-pro-check.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
xcodebuild -quiet -project "MLX Pro.xcodeproj" -scheme "MLX Pro" \
    -configuration Debug -destination 'platform=macOS,arch=arm64' \
    -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$scratch/Derived" CODE_SIGNING_ALLOWED=NO \
    COMPILER_INDEX_STORE_ENABLE=NO build
app="$scratch/Derived/Build/Products/Debug/MLX Pro.app"
test -x "$app/Contents/MacOS/MLX Pro"
test -f "$app/Contents/Resources/Runtime/engine.py"
test -f "$app/Contents/Resources/Assets.car"
Tests/check-replies.sh
echo "PASS unsigned macOS build and local source checks"
