#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-classroom-phone.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
# The mock exchange validates request generation without contacting a real directory.
python3 - "$scratch/classroom.json" <<'PYCONFIG'
import json, pathlib, sys
rules = json.loads(pathlib.Path("StudyBuddy/Classroom/classroom.json").read_text())
rules["directoryURL"] = "https://directory.example.test"
pathlib.Path(sys.argv[1]).write_text(json.dumps(rules))
PYCONFIG
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomTransport}.swift StudyBuddy/Classroom/Host/{ClassroomRoster,ClassroomVoice}.swift \
  Mobile/Shared/ClassroomWidgetSubscription.swift Mobile/Phone/ClassroomPhoneClient.swift Verification/ClassroomPhone/Checks.swift -o "$scratch/check"
"$scratch/check" "$scratch"
