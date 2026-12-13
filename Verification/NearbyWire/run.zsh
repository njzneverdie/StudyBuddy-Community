#!/bin/zsh
set -eu
repo=${0:A:h:h:h}
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
xcrun swiftc -D USB_RELAY_TESTING "$repo"/StudyBuddy/Engine/{CompanionSnapshot,NearbySceneWire,PhoneReaction}.swift \
  "$repo"/StudyBuddy/UI/{NearbyScenePeripheral,USBSceneShare}.swift "$repo"/Mobile/USB/USBReceiver.swift \
  "$repo"/Verification/NearbyWire/Checks.swift -o "$work/checks"
"$work/checks"
/usr/bin/python3 -B "$repo/Verification/NearbyWire/check-unpair.py"
