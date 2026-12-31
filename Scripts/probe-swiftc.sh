#!/bin/bash
# The probes compile app sources with a separate @main. Reuse the same
# Swift packages, architecture and lockfile as the Xcode target.
set -euo pipefail
lock="MLX Pro.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
key="$(shasum -a 256 "$lock" | cut -d' ' -f1)-$(xcodebuild -version | tail -1 | tr -d ' ')"
out="$PWD/.build/ProbeLibraries/$key"
if [[ ! -f "$out/VecturaNLKit.o" || ! -f "$out/VecturaKit.o" ]]; then
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/mlx-pro-libraries.XXXXXXXX")"
    trap 'rm -rf -- "$scratch"' EXIT
    xcodebuild -quiet -project "MLX Pro.xcodeproj" -scheme "MLX Pro" \
        -configuration Debug -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$scratch/Derived" -onlyUsePackageVersionsFromResolvedFile \
        CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build
    mkdir -p "$out"
    cp -R "$scratch"/Derived/Build/Products/Debug/Vectura{,NL}Kit.{swiftmodule,o} "$out/"
    rm -rf -- "$scratch"
    trap - EXIT
fi
exec xcrun swiftc -I "$out" "$out/VecturaKit.o" "$out/VecturaNLKit.o" "$@"
