#!/bin/zsh
set -eu
setopt EXTENDED_GLOB
cd "${0:A:h:h}"
scratch="$(mktemp -d "$PWD/.compile.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -target arm64-apple-macosx14.0 src/*.swift~src/App.swift tools/{NavigationFixture,NavigationTests}.swift -o "$scratch/NavigationTests"
cd "$scratch"
./NavigationTests
