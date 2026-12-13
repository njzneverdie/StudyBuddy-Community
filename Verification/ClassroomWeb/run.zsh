#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-classroom-web.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp StudyBuddy/Classroom/{classroom.json,classroom-phone.html} StudyBuddy/Resources/Chihuahua/dog_1_idle.png "$scratch/"
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomHost}.swift StudyBuddy/Classroom/Host/*.swift \
  Verification/ClassroomWeb/Fixture.swift -o "$scratch/fixture"
NODE_PATH="${NODE_PATH:-$(npm root -g)}" node Verification/ClassroomWeb/browser.cjs "$scratch/fixture"
