#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
device=${1:?Pass a dedicated booted iPhone simulator UUID}
output=${2:?Pass an output directory for rendered widgets}
mkdir -p "$output"
output=${output:A}
work=$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyWidget.XXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/Test.app"
mkdir "$bundle"
cp StudyBuddy/Classroom/classroom.json "$bundle/"
cp StudyBuddy/Resources/Chihuahua/dog_1_idle.png "$bundle/"
python3 - "$bundle" <<'PY'
import json,pathlib,plistlib,sys,uuid
folder=pathlib.Path(sys.argv[1]); config=json.loads(pathlib.Path('Mobile/Shared/config.json').read_text())
config['group']='local.studybuddy.roomtest.'+uuid.uuid4().hex
(folder/'config.json').write_text(json.dumps(config))
(folder/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='Check',CFBundleIdentifier=config['group']+'.render',CFBundlePackageType='APPL',CFBundleVersion='1')))
PY
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -whole-module-optimization -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
  StudyBuddy/Classroom/{ClassroomWire,ClassroomTransport}.swift StudyBuddy/Engine/{CompanionSnapshot,PhoneReaction}.swift \
  Mobile/Shared/{ClassroomAvatarView,ClassroomWidgetStore,ClassroomWidgetSubscription,PhoneStore}.swift \
  Mobile/Widget/{ClassroomWidget,ClassroomWidgetProvider,ClassroomWidgetWake}.swift \
  Verification/ClassroomWidget/main.swift -o "$bundle/Check"
xcrun simctl spawn "$device" "$bundle/Check" "$output"
