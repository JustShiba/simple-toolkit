#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -swift-version 6 -parse-as-library -Osize -whole-module-optimization \
    Sources/SimpleToolkit/Core/{Localization,ScrollProfile}.swift Sources/SimpleToolkit/Integration/ScrollEngine.swift \
    Scripts/ScrollBenchmark.swift -o .build/ScrollBenchmark
.build/ScrollBenchmark
