#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp Sources/GoogleImages.js "$tmp/"
for test in GiphyTests ResolutionTests; do
    swiftc -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
        Sources/{Giphy,ImageDownload,MemeDrag,Search,SourceImages}.swift \
        "Tests/$test.swift" -o "$tmp/$test"
    "$tmp/$test"
done
