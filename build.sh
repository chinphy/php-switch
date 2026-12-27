#!/bin/zsh
set -eu
cd "${0:A:h}"
target="${1:-$PWD}/PHP Switch.app"
if [[ -e "$target" ]]; then
    print -u2 "已存在 $target，请选择空的输出目录。"
    exit 1
fi
staging="$(mktemp -d "$PWD/.compile.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/PHP Switch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$staging/AppIcon.iconset"
cp Info.plist "$app/Contents/"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -O -whole-module-optimization src/*.swift -o "$app/Contents/MacOS/PHPSwitch"
swift Icon.swift "$staging/AppIcon.iconset"
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" "$staging/AppIcon.iconset"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
mkdir -p "${target:h}"
mv "$app" "$target"
print "已构建 $target"
