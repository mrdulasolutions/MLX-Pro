#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library \
    Sources/MLXPro/{ChatStream,ReplyMarkdown,ReplyRenderer}.swift Tests/ReplyMarkdownTests.swift -o .build/ReplyMarkdownTests
.build/ReplyMarkdownTests
