#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc Mobile/Shared/ClassroomAvatarView.swift StudyBuddy/Classroom/ClassroomWire.swift StudyBuddy/Classroom/Views/ClassroomLayout.swift \
  StudyBuddy/Classroom/Views/ClassroomScene.swift StudyBuddy/Classroom/ClassroomPanel.swift Verification/ClassroomLayout/main.swift -o "$scratch/checks"
"$scratch/checks" "$@"
