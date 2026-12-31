#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
config="${1:-Release}"
xcodebuild -project "MLX Pro.xcodeproj" -scheme "MLX Pro" -configuration "$config" -destination 'platform=macOS,arch=arm64' -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$PWD/.build/Derived" build
app="$PWD/.build/Derived/Build/Products/$config/MLX Pro.app"
codesign --verify --deep --strict "$app"
echo "$app"
