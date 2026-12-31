#!/bin/bash
# One isolated app session. Own temporary HOME for the Python workers and adapters.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/training.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/{TrainingFlowProbe,PDFReaderTests}.swift -o "$dir/TrainingFlowProbe"
"$dir/TrainingFlowProbe"
