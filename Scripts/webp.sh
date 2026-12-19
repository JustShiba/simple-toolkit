#!/bin/bash
set -euo pipefail
arch="$1"
sourceDir="$PWD/Vendor/WebP"
buildDir="$PWD/.build/webp-$arch"
mkdir -p "$buildDir"
if [[ -f "$buildDir/libwebp.a" && -z "$(find "$sourceDir" "$0" -newer "$buildDir/libwebp.a" -print -quit)" ]]; then exit 0; fi
work="$(mktemp -d "$buildDir/objects.XXXXXX")"
cd "$work"
xcrun clang -target "$arch-apple-macos13.0" -O2 -fvisibility=hidden -I"$sourceDir" -c \
    "$sourceDir"/src/{enc,dsp,utils}/*.c "$sourceDir"/sharpyuv/*.c
xcrun libtool -static -o libwebp.a ./*.o
mv libwebp.a "$buildDir/"
rm ./*.o
rmdir "$work"
