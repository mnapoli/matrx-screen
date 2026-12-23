#!/bin/sh
# Builds matrx-screen for Apple and Intel Macs, macOS 13 and later. Needs Xcode or its command line tools.
set -e
cd "$(dirname "$0")"
parts=$(mktemp -d)
trap 'rm -rf "$parts"' EXIT
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -enable-bare-slash-regex -target $arch-apple-macos13 -o "$parts/$arch" main.swift claude.swift discord.swift &
done
wait
lipo -create "$parts/arm64" "$parts/x86_64" -output "$parts/matrx-screen"
codesign --force --sign - --identifier fr.mnapoli.matrx-screen "$parts/matrx-screen"
mv "$parts/matrx-screen" matrx-screen
