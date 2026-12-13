#!/bin/zsh
# Run on a disposable test simulator with no StudyBuddy data.
set -eu
cd "${0:A:h:h}"
simulator=${1:?Supply the UUID of a booted disposable simulator}
result=${2:?Supply an empty temporary directory for the synthetic mood file}
[[ -d "$result" && -z "$(ls -A "$result")" ]]
result=${result:A}
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
bundle="$build/ReactionChecks.app"
mkdir "$bundle"
cp Mobile/Shared/config.json "$bundle"
plutil -replace usbExportDirectory -string "StudyBuddy-Verification-$(uuidgen)" "$bundle/config.json"
plutil -convert json "$bundle/config.json"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.test.StudyBuddy.ExitChecks</string>
<key>CFBundleName</key><string>ReactionChecks</string>
<key>CFBundleExecutable</key><string>ReactionChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target "$(uname -m)-apple-ios17.0-simulator" \
  StudyBuddy/Engine/{CompanionSnapshot,PhoneReaction}.swift Mobile/Shared/PhoneStore.swift \
  Mobile/Widget/PocketProvider.swift Mobile/Phone/ExitReaction.swift Verification/PhoneExit/main.swift \
  -o "$bundle/ReactionChecks"
codesign -s - --entitlements Mobile/Widget/Widget.entitlements "$bundle"
xcrun simctl spawn "$simulator" "$bundle/ReactionChecks" "$result"
