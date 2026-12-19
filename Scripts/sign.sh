#!/bin/bash
set -euo pipefail

app="${1:?missing app bundle}"
if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
    exec /usr/bin/codesign --force --options runtime --entitlements Resources/SimpleToolkit.entitlements --sign "$CODE_SIGN_IDENTITY" "$app"
fi

# Ad-hoc signing changes the designated requirement each time the executable
# changes. Sign local builds with the same per-developer certificate instead.
# No change to system trust, login keychain or global security settings.
umask 077
identity="$HOME/Library/Application Support/Simple Toolkit/Signing"
cache="$HOME/Library/Caches/local.simpletoolkit.mac/build"
mkdir -p "$identity" "$cache"
if [[ ! -O "$identity" || -L "$identity" ]]; then
    echo "Expected a private signing directory owned by the current user." >&2
    exit 1
fi
chmod 700 "$identity"
privateKey="$identity/build-key.pem"
certificate="$identity/build-certificate.pem"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/SimpleToolkit.sign.XXXXXXXX")"
cleanup() {
    for generated in key.pem cert.pem rcodesign tool.tar.gz; do
        if [[ -f "$scratch/$generated" ]]; then unlink "$scratch/$generated"; fi
    done
    rmdir "$scratch" 2>/dev/null || true
}
trap cleanup EXIT

# This build-only tool can sign with a private PEM without installing a root.
# Pin the official release archive. Subsequent builds work offline.
version=0.29.0
name="apple-codesign-$version-macos-universal"
digest=d98372d5524226ccf9dc0eda03d4e4f5826182dabb2fc3f2bd303ed9113a748d
if [[ ! -f "$cache/$name.tar.gz" ]]; then
    curl -fsSL --proto '=https' --proto-redir '=https' \
        "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/$version/$name.tar.gz" \
        -o "$scratch/tool.tar.gz"
    mv "$scratch/tool.tar.gz" "$cache/$name.tar.gz"
fi
echo "$digest  $cache/$name.tar.gz" | /usr/bin/shasum -a 256 -c -
/usr/bin/tar -xzf "$cache/$name.tar.gz" -C "$scratch" --strip-components 1 "$name/rcodesign"

if [[ ! -f "$certificate" && ! -f "$privateKey" ]]; then
    /usr/bin/openssl req -new -x509 -sha256 -newkey rsa:3072 -nodes -days 3650 \
        -subj '/CN=Simple Toolkit Local Build' \
        -addext 'basicConstraints=critical,CA:FALSE' \
        -addext 'keyUsage=critical,digitalSignature' \
        -addext 'extendedKeyUsage=critical,codeSigning' \
        -keyout "$scratch/key.pem" -out "$scratch/cert.pem"
    mv "$scratch/key.pem" "$privateKey"
    mv "$scratch/cert.pem" "$certificate"
fi
[[ -f "$privateKey" && -f "$certificate" ]] || { echo "Incomplete local signing identity" >&2; exit 1; }
"$scratch/rcodesign" sign --pem-file "$privateKey" --pem-file "$certificate" \
    --timestamp-url none --code-signature-flags runtime --entitlements-xml-path Resources/SimpleToolkit.entitlements "$app"
