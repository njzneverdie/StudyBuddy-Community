#!/bin/zsh
set -eu
cd "${0:A:h:h:h}"
simulator=${1:?Pass the identifier of a booted verification simulator}
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
python3 - "$work" <<'PY'
import json, pathlib, plistlib, sys, uuid
work = pathlib.Path(sys.argv[1])
group = "local.studybuddy.nearbytest." + uuid.uuid4().hex
rules = json.loads(pathlib.Path("Mobile/Shared/config.json").read_text())
rules["group"] = group
for role in ["phone", "widget"]:
    bundle = work / (role + ".app")
    bundle.mkdir()
    info = dict(CFBundleExecutable="Event", CFBundleIdentifier=group + "." + role,
                CFBundlePackageType="APPL", CFBundleVersion="1")
    if role == "widget":
        info["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}
    (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
    (bundle / "config.json").write_text(json.dumps(rules))
PY
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
  StudyBuddy/Engine/{CompanionSnapshot,PhoneReaction,NearbySceneWire}.swift \
  StudyBuddy/Pet/{PetPosture,SceneArtTypes,ExerciseView,LoungeView,WashProps,BuffetView,WeekdayClothes,HobbyProps}.swift \
  Mobile/Shared/{CompanionPortrait,CompanionSceneView,PhoneStore,PocketKeychain}.swift Mobile/Widget/PocketProvider.swift Verification/NearbyRelease/Event.swift \
  -o "$work/phone.app/Event"
cp "$work/phone.app/Event" "$work/widget.app/Event"
for role in phone widget; do
  xcrun simctl spawn "$simulator" "$work/$role.app/Event" "$role"
done
