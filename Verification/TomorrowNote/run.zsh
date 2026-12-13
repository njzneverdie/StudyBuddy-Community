#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc StudyBuddy/{Engine,Activity,Pet,Tasks,UI,Window}/*.swift Verification/TomorrowNote/main.swift -o "$scratch/checks"
"$scratch/checks" StudyBuddy/Resources/default_config.json
