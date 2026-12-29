#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -swift-version 5 -module-cache-path .build/Modules -parse-as-library \
    Sources/MLXPro/{ModelManifest,Discovery,CatalogRelease}.swift Scripts/SignCatalog.swift -o .build/SignCatalog
.build/SignCatalog "$@"
