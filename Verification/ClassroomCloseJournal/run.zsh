#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/studybuddy-close-journal.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -parse-as-library -warnings-as-errors StudyBuddy/Classroom/ClassroomCloseJournal.swift Verification/ClassroomCloseJournal/Checks.swift -o "$scratch/check"
"$scratch/check" "$scratch/state"
swiftc -swift-version 5 -parse-as-library -warnings-as-errors StudyBuddy/Classroom/ClassroomCloseJournal.swift Verification/ClassroomCloseJournal/Termination.swift -o "$scratch/terminate"
python3 - "$scratch" <<'PY'
import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
for mode in ("online", "offline"):
    result = subprocess.run([root / "terminate", root / mode, mode], text=True,
                            stdout=subprocess.PIPE, check=True, timeout=5)
    if "PASS real AppKit quit" not in result.stdout:
        raise SystemExit(f"AppKit did not complete {mode} termination")
    print(result.stdout.strip())
PY
