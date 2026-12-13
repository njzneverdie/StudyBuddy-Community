#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mode=()
if [[ "${1:-}" == --quota-freshness ]]; then
  mode=(--quota-freshness)
  shift
fi
device=${1:?Pass the UUID of a dedicated booted iPhone simulator}
output=${2:?Pass an output directory for the previews}
snapshot=${3:-}
hobby_snapshot=${4:-}
post_bake_snapshot=${5:-}
mkdir -p "$output"
output=${output:A}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyScene.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/SceneProof.app"
mkdir -p "$bundle"
python3 - "$bundle" <<'PY'
import json, pathlib, plistlib, sys
bundle = pathlib.Path(sys.argv[1])
settings = json.loads(pathlib.Path('Mobile/Shared/config.json').read_text())
settings['group'] = 'local.studybuddy.isolated.sceneproof'
settings['snapshotFilename'] = 'StudyBuddy.sceneproof.nearby.json'
(bundle/'config.json').write_text(json.dumps(settings))
(bundle/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='SceneProof',
    CFBundleIdentifier='local.studybuddy.sceneproof', CFBundlePackageType='APPL',CFBundleVersion='1')))
PY
cp StudyBuddy/Resources/Chihuahua/{dog_*_*.png,exercise_head.png} "$bundle/"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" \
  StudyBuddy/Engine/{CompanionSnapshot,PhoneReaction,NearbySceneWire}.swift Mobile/Phone/NearbySceneCentral.swift \
  StudyBuddy/Pet/{PetPosture,SceneArtTypes,ExerciseView,LoungeView,WashProps,BuffetView,WeekdayClothes,HobbyProps}.swift \
  Mobile/Shared/{CompanionPortrait,CompanionSceneView,PhoneStore,PocketKeychain}.swift Mobile/Widget/{PocketWidgetContent,PocketProvider}.swift \
  Verification/PocketScene/*.swift -o "$bundle/SceneProof"
xcrun simctl spawn "$device" "$bundle/SceneProof" "$output" "${mode[@]}" "$snapshot" "$hobby_snapshot" "$post_bake_snapshot" "${6:-}" "${7:-}" "${8:-}"
