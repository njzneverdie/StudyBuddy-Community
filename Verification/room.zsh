#!/bin/zsh
set -eu
cd "${0:A:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc StudyBuddy/Engine/StudyRoom.swift Verification/RoomLoop/main.swift -o "$scratch/room"
"$scratch/room"
