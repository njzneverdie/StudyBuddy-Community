#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-relay.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -warnings-as-errors -parse-as-library StudyBuddy/Classroom/ClassroomRelayWatchdog.swift \
  Verification/ClassroomRelay/Checks.swift -o "$scratch/check"
"$scratch/check"
python3 - "$scratch/classroom.json" <<'PY'
import json, pathlib, sys
rules = json.loads(pathlib.Path("StudyBuddy/Classroom/classroom.json").read_text())
rules.update(directoryURL="https://directory.example.test", tunnelRetrySeconds=1, tunnelMaxRetrySeconds=2, tunnelStartupSeconds=3,
             displayRefreshSeconds=1, directoryRenewSeconds=1)
pathlib.Path(sys.argv[1]).write_text(json.dumps(rules))
PY
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  StudyBuddy/Classroom/{ClassroomInternet,ClassroomRelayWatchdog,ClassroomWire,ClassroomTransport,ClassroomCloseJournal,ClassroomPresenceReporter}.swift \
  Verification/ClassroomRelay/Internet.swift -o "$scratch/internet"
"$scratch/internet" "$scratch"
