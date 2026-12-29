#!/bin/zsh
set -eu
cd "${0:A:h:h}"
scratch="$(mktemp -d "$PWD/.compile.runtime.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -warnings-as-errors src/{Runtime,ExtensionConfig}.swift tools/RuntimeTests.swift -o "$scratch/RuntimeTests"
"$scratch/RuntimeTests"
