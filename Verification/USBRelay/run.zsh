#!/bin/zsh
set -eu
set -o pipefail
repo=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
xcrun swiftc -D USB_RELAY_TESTING "$repo/StudyBuddy/Engine/PhoneReaction.swift" \
  "$repo/StudyBuddy/Engine/CompanionSnapshot.swift" "$repo/Mobile/USB/USBReceiver.swift" "$repo/Verification/USBRelay/Checks.swift" -o "$work/checks"
"$work/checks"
