#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
device=${1:?Pass a booted test simulator identifier}
scratch=$(mktemp -d)
trap 'rm -r "$scratch"' EXIT
bundle="$scratch/TransportProof.app"
mkdir "$bundle"
python3 - "$bundle" <<'PY'
import json,pathlib,plistlib,sys,uuid
p=pathlib.Path(sys.argv[1])
settings=json.loads(pathlib.Path('Mobile/Shared/config.json').read_text())
settings['group']='local.studybuddy.transport-proof.'+uuid.uuid4().hex
(p/'config.json').write_text(json.dumps(settings))
(p/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='Proof',CFBundleIdentifier='local.studybuddy.transport-proof',CFBundlePackageType='APPL',CFBundleVersion='1')))
PY
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
  StudyBuddy/Engine/{CompanionSnapshot,PhoneReaction}.swift Mobile/Shared/PhoneStore.swift \
  Verification/PocketTransport/Checks.swift -o "$bundle/Proof"
shift
xcrun simctl spawn "$device" "$bundle/Proof" "$@"
