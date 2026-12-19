#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build=".build/bundle"
dist="${OUTPUT_DIR:-dist}"
name="Simple Toolkit.app"
app="$build/$name"
mkdir -p "$dist"
if [[ -d "$app" ]]; then mv "$app" "$build/replaced-$(uuidgen).bundle"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
Scripts/icon.sh "$build"
cp "$build/Fox.icns" "$app/Contents/Resources/"

cp -R Sources/SimpleToolkit/Resources/*.lproj "$app/Contents/Resources/"
cat Vendor/WebP/{COPYING,PATENTS,AUTHORS} > "$app/Contents/Resources/WebP-License.txt"
for arch in arm64 x86_64; do
    echo "Building $arch"
    Scripts/webp.sh "$arch"
    xcrun swiftc -swift-version 6 -parse-as-library -Osize -whole-module-optimization \
        -I Vendor/WebP/include ".build/webp-$arch/libwebp.a" -Xlinker -dead_strip \
        -target "$arch-apple-macos13.0" -module-name SimpleToolkit \
        Sources/SimpleToolkit/*.swift Sources/SimpleToolkit/*/*.swift \
        -o "$build/SimpleToolkit-$arch"
done
lipo -create "$build/SimpleToolkit-arm64" "$build/SimpleToolkit-x86_64" -output "$app/Contents/MacOS/SimpleToolkit"
strip -x "$app/Contents/MacOS/SimpleToolkit"
Scripts/sign.sh "$app"
chmod -R u+rwX,go+rX "$app"
codesign --verify --strict --verbose=2 "$app"
if [[ -d "$dist/$name" ]]; then mv "$dist/$name" "$build/previous-$(uuidgen).bundle"; fi
mv "$app" "$dist/"
ditto -c -k --sequesterRsrc --keepParent "$dist/$name" "$dist/Simple-Toolkit.zip"
du -sh "$dist/$name" "$dist/Simple-Toolkit.zip"
