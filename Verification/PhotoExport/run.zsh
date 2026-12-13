#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
swiftc Mobile/Phone/PhotoOutbox.swift Verification/PhotoExport/main.swift -o "$temp/photo-export-checks"
"$temp/photo-export-checks"
