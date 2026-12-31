#!/bin/bash
# Offline integration test. Each argument is an existing local MLX chat model folder.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# == 0 ]]; then
    echo 'Usage: Tests/check-models.sh <model folder> [more model folders]' >&2
    exit 2
fi
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/display.XXXXXX")"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/ChatDisplayProbe.swift -o "$dir/ChatDisplayProbe"
"$dir/ChatDisplayProbe" "$@"
echo "Screenshots saved in $dir"
