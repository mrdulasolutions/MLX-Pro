#!/bin/bash
# No personal chats or files. Optionally pass a known looping local Qwen adapter for a read-only load test.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/chat-recovery.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/ChatRecoveryProbe.swift -o "$dir/ChatRecoveryProbe"
python3 -IB Tests/chat_retry.py "$dir/ChatRecoveryProbe" "$@"
