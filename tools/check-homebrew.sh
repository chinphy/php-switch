#!/bin/zsh
# Use a private Homebrew prefix and home. The tiny local test formulae
# exercise real brew commands with no dependency on installed PHP versions.
set -eu
setopt EXTENDED_GLOB
cd "${0:A:h:h}"
base="$(mktemp -d "$PWD/.compile.homebrew.XXXXXXXX")"
trap 'if [[ "$base" == "$PWD"/.compile.homebrew.* ]]; then /usr/bin/trash "$base"; fi' EXIT
fixture="$base/isolated"
prefix="$fixture/brew"
home="$fixture/home"
brew=/opt/homebrew/bin/brew
[[ -x "$brew" ]] || brew=/usr/local/bin/brew
repo="$(HOMEBREW_NO_AUTO_UPDATE=1 "$brew" --repository)"
mkdir -p "$fixture"/{tmp,logs,cache} "$home"/{.config,.php-switch} "$prefix"/{bin,Cellar,etc,opt,var}
mkdir -p "$prefix"/Library/Taps/{homebrew/homebrew-core,shivammathur/homebrew-php}/Formula
cp -p "$repo/bin/brew" "$prefix/bin/brew"
cp -cR "$repo/Library/Homebrew" "$prefix/Library/"
function isolatedRun() {
    /usr/bin/env -i HOME="$home" USER="$USER" LOGNAME="$USER" XDG_CONFIG_HOME="$home/.config" \
        PATH="$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 TMPDIR="$fixture/tmp/" \
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_NO_ANALYTICS=1 \
        HOMEBREW_TEMP="$fixture/tmp" HOMEBREW_CACHE="$fixture/cache" HOMEBREW_LOGS="$fixture/logs" "$@"
}
for dir in "$prefix" "$prefix"/Library/Taps/*/*; do
    isolatedRun /usr/bin/git -C "$dir" init -q
done
[[ "$(isolatedRun "$prefix/bin/brew" --prefix)" == "$prefix" ]]
[[ "$(isolatedRun "$prefix/bin/brew" --cellar)" == "$prefix/Cellar" ]]
swiftc -swift-version 5 -target arm64-apple-macosx14.0 src/*.swift~src/App.swift \
    tools/{BrewFixture,BrewTests}.swift -o "$base/BrewTests"
(cd "$fixture"; isolatedRun "$base/BrewTests")
