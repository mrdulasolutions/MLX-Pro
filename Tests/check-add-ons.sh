#!/bin/bash
# Exercise removal with generated files. No models, system Trash or saved chats required.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/add-ons.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/AddOnRemovalProbe.swift -o "$dir/AddOnRemovalProbe"
"$dir/AddOnRemovalProbe"
