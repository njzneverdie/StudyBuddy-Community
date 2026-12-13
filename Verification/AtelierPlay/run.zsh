#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
art=${1:-$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddy-Atelier-XXXXXX")}
mkdir -p "$art"
swiftc StudyBuddy/Engine/*.swift StudyBuddy/Activity/*.swift StudyBuddy/Pet/*.swift \
  StudyBuddy/Tasks/*.swift StudyBuddy/UI/*.swift StudyBuddy/Window/*.swift \
  Verification/AtelierPlay/main.swift -o "$scratch/check"
"$scratch/check" StudyBuddy/Resources/default_config.json "$scratch" "$art"
