#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D PDF_READER_ONLY \
    Sources/MLXPro/{TextQuality,PDFReader}.swift Tests/PDFReaderTests.swift -o .build/PDFReaderTests
.build/PDFReaderTests
