#!/bin/zsh
# Use private launchd labels and configs only. Never address a real brew service.
set -eu
setopt EXTENDED_GLOB
cd "${0:A:h:h}"
scratch="$(mktemp -d "$PWD/.compile.fpm.XXXXXXXX")"
function cleanupFPMFixtures() {
    if [[ -f "$scratch/labels" ]]; then
        while IFS= read -r label; do
            [[ "$label" == local.chinphy.PHPSwitch.test.[A-F0-9\-]## ]] || continue
            if /bin/launchctl print "gui/$UID/$label" >/dev/null 2>&1; then
                /bin/launchctl bootout "gui/$UID/$label" || return 1
            fi
        done < "$scratch/labels"
    fi
    if [[ "$scratch" == "$PWD"/.compile.fpm.* ]]; then /usr/bin/trash "$scratch"; fi
}
trap cleanupFPMFixtures EXIT
swiftc -swift-version 5 -warnings-as-errors -target arm64-apple-macosx14.0 src/*.swift~src/App.swift \
    tools/{FPMFixture,FPMTests,FPMPortTests}.swift -o "$scratch/FPMTests"
(cd "$scratch"; ./FPMTests)
