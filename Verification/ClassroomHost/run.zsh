#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-classroom-host.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp StudyBuddy/Classroom/classroom.json "$scratch/"
if [[ -f StudyBuddy/Classroom/classroom-phone.html ]]; then
  cp StudyBuddy/Classroom/classroom-phone.html "$scratch/"
fi
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomHost,ClassroomTransport,ClassroomPresenceReporter}.swift StudyBuddy/Classroom/Host/*.swift \
  Verification/ClassroomHost/{Checks,Messages,Profiles,PresenceReporter,Recovery}.swift -o "$scratch/check"
if [[ " $* " == *" --timer "* ]]; then
  # Exercise real run-loop deadlines in seconds while keeping shipping defaults intact.
  python3 - "$scratch/classroom.json" <<'PYCONFIG'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
rules = json.loads(path.read_text())
rules.update(heartbeatSeconds=1, awayAfterSeconds=4, bubbleSeconds=2)
path.write_text(json.dumps(rules))
PYCONFIG
fi
"$scratch/check" "$@"
