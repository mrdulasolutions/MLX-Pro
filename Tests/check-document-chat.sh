#!/bin/bash
# Entirely synthetic scan and private history. No live user server, chats or documents.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/document-chat.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/{PDFReaderTests,DocumentChatProbe}.swift -o "$dir/DocumentChatProbe"
"$dir/DocumentChatProbe"
