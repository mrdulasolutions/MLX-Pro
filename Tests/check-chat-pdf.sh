#!/bin/bash
# Synthetic transcripts only. This check never opens a user's saved history.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/transcript.XXXXXX")"
echo "$dir"
for check in DocumentCheckProbe ChatPDFProbe; do
    bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
        Sources/MLXPro/*.swift "Tests/$check.swift" -o "$dir/$check"
    "$dir/$check"
done
