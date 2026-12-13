#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-widget-push.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp StudyBuddy/Classroom/classroom.json "$work/"
swiftc -parse-as-library StudyBuddy/Classroom/{ClassroomWire,ClassroomHost}.swift \
  StudyBuddy/Classroom/Host/*.swift Verification/ClassroomWeb/Fixture.swift -o "$work/host"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -keyout "$work/tls.key" -out "$work/tls.crt" >/dev/null 2>&1
node Verification/ClassroomWidgetPush/flow.mjs "$work/host" "$work/tls.key" "$work/tls.crt"
