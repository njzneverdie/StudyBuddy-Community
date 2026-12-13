#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-classroom-resume.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp StudyBuddy/Classroom/classroom.json "$scratch/"
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomHost}.swift StudyBuddy/Classroom/Host/*.swift \
  Verification/ClassroomResume/Checks.swift -o "$scratch/check"
for mode in suspend crash; do
  "$scratch/check" "$scratch/$mode" "$mode"
  "$scratch/check" "$scratch/$mode" restore
done
"$scratch/check" "$scratch/faults" faults
