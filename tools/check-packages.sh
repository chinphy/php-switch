#!/bin/zsh
set -eu
cd "${0:A:h:h}"
scratch="$(mktemp -d "$PWD/.compile.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 src/{Runtime,ExtensionConfig,ExtensionManager,PIEIndex,PackageCatalog,PackageBuild,PackageManager}.swift tools/{PackageFixture,PackageTests}.swift -o "$scratch/PackageTests"
"$scratch/PackageTests"
