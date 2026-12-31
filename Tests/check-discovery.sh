#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/discovery.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/DiscoveryProbe.swift -o "$dir/DiscoveryProbe"
"$dir/DiscoveryProbe" "$@"
