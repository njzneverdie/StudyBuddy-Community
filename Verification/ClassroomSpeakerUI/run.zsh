#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-speaker-ui.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
cp StudyBuddy/Classroom/Views/classroom_appearance.json StudyBuddy/Resources/Chihuahua/dog_1_idle.png "$scratch/"
python3 - "$scratch/classroom.json" <<'PY'
import json, sys
from pathlib import Path
rules = json.loads(Path("StudyBuddy/Classroom/classroom.json").read_text())
rules["bubbleSeconds"] = 6
rules["displayRefreshSeconds"] = 1
Path(sys.argv[1]).write_text(json.dumps(rules))
PY
swiftc Mobile/Shared/ClassroomAvatarView.swift -swift-version 5 -parse-as-library -warnings-as-errors \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomHost,ClassroomTransport,ClassroomDisplay,ClassroomPanel,ClassroomSpeaker}.swift \
  StudyBuddy/Classroom/Host/*.swift StudyBuddy/Classroom/Views/*.swift \
  Verification/ClassroomSpeakerUI/Checks.swift -o "$scratch/check"
"$scratch/check" "$@"
