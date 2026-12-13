#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyClassroomMail.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp StudyBuddy/Classroom/classroom.json "$work/"
xcrun swiftc -parse-as-library StudyBuddy/Classroom/{ClassroomWire,ClassroomHost}.swift \
  StudyBuddy/Classroom/Host/*.swift Verification/ClassroomWeb/Fixture.swift -o "$work/host"
python3 -B Verification/ClassroomMail/check.py "$work/host"
