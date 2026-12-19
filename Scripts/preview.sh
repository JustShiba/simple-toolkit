#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
Scripts/icon.sh .build/preview-assets
Scripts/webp.sh "$(uname -m)"
xcrun swiftc -D TOOLKIT_PREVIEW -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macos13.0" \
    -I Vendor/WebP/include ".build/webp-$(uname -m)/libwebp.a" \
    Sources/SimpleToolkit/{Core,Integration,Interface,Services}/*.swift \
    Sources/SimpleToolkit/Toolkit.swift Scripts/Preview.swift -o .build/preview
.build/preview
