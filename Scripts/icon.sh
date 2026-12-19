#!/bin/bash
set -euo pipefail
out="${1:?missing icon output directory}"
mkdir -p "$out/AppIcon.iconset"
xcrun swiftc -swift-version 6 -parse-as-library Sources/SimpleToolkit/Interface/Brand.swift \
    Scripts/Icon.swift -o "$out/RenderIcon"
"$out/RenderIcon" "$out/AppIcon.iconset"
iconutil -c icns "$out/AppIcon.iconset" -o "$out/Fox.icns"
