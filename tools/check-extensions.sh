#!/bin/zsh
set -eu
setopt EXTENDED_GLOB
cd "${0:A:h:h}"
scratch="$(mktemp -d "$PWD/.compile.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 src/{Runtime,ExtensionConfig,ExtensionManager,PIEIndex,PackageCatalog}.swift tools/ExtensionTests.swift -o "$scratch/ExtensionTests"
"$scratch/ExtensionTests"
swiftc -swift-version 5 -D UI_TEST -target arm64-apple-macosx14.0 src/*.swift~src/App.swift tools/{ExtensionTests,UITest}.swift -o "$scratch/UITest"
cd "$scratch"
./UITest
