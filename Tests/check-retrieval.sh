#!/bin/bash
# No document imports or inference. Reuse the synthetic study fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/retrieval.XXXXXX")"
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/RetrievalProbe.swift -o "$dir/RetrievalProbe"
"${PYTHON:-python3}" -IB - <<'PY' | "$dir/RetrievalProbe"
import sys, json
sys.path.insert(0, "Tests")
from retrieval_probe import TEXT, KEYS, EXACT, MEANING
def locations(cases):
    return {q: KEYS.index(key) + 1 for q, key in cases}
print(json.dumps(dict(pages=TEXT, exact=locations(EXACT), meaning=locations(MEANING))))
PY
