#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--release" ) ]]; then
    echo "Usage: ./build.sh [--release]" >&2
    exit 2
fi
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/FastPull Meme.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp Sources/GoogleImages.js "$bundle/Contents/Resources/GoogleImages.js"
cp LICENSE Resources/PoweredByGIPHY.png Resources/Wojak.png "$bundle/Contents/Resources/"
executable="$bundle/Contents/MacOS/FastPullMeme"
compile() {
    swiftc -parse-as-library -O -target "$1-apple-macosx14.0" Sources/*.swift -o "$2"
}
if [[ ${1:-} == "--release" ]]; then
    compile arm64 "$staging/arm64"
    compile x86_64 "$staging/x86_64"
    lipo -create "$staging/arm64" "$staging/x86_64" -output "$executable"
else
    compile "$(uname -m)" "$executable"
fi
codesign --force --sign - "$bundle"
codesign --verify --strict --all-architectures "$bundle"
mkdir -p dist
if [[ ${1:-} == "--release" ]]; then
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    archive="FastPull-Meme-$version-macOS-universal.zip"
    ditto -c -k --keepParent --norsrc --noextattr "$bundle" "$staging/$archive"
    ditto -x -k "$staging/$archive" "$staging/check"
    unpacked="$staging/check/FastPull Meme.app"
    codesign --verify --strict --all-architectures "$unpacked"
    archs="$(lipo -archs "$unpacked/Contents/MacOS/FastPullMeme")"
    for arch in arm64 x86_64; do
        if [[ " $archs " != *" $arch "* ]]; then
            echo "Missing $arch in release archive" >&2
            exit 1
        fi
    done
    mv "$staging/$archive" dist/
    (cd dist && shasum -a 256 "$archive" > "$archive.sha256")
    printf '%s\n' "$PWD/dist/$archive"
    exit 0
fi
ditto "$bundle" "dist/FastPull Meme.app"
printf '%s\n' "$PWD/dist/FastPull Meme.app"
