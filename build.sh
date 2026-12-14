#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/FastPull Meme.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp Sources/GoogleImages.js "$bundle/Contents/Resources/GoogleImages.js"
swiftc -parse-as-library -O -target "$(uname -m)-apple-macosx14.0" \
    Sources/*.swift -o "$bundle/Contents/MacOS/FastPullMeme"
codesign --force --sign - "$bundle"
mkdir -p dist
ditto "$bundle" "dist/FastPull Meme.app"
printf '%s\n' "$PWD/dist/FastPull Meme.app"
