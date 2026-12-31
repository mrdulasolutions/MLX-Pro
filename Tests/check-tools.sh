#!/bin/bash
# Use temporary app settings, a local MCP fixture, and the installed Qwen starter.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/tools.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/ToolAccessProbe.swift -o "$dir/ToolAccessProbe"
"$dir/ToolAccessProbe" "$PWD/Tests/tool_mesh.py" "$@"
