#!/bin/zsh
set -eu
cd "${0:A:h:h}"
device=${1:?Pass the UUID of a dedicated booted iPhone simulator}
derived=${2:-$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyPocket.XXXXXX")}
build=(-scheme StudyBuddyPocket -destination "id=$device" -configuration Debug -derivedDataPath "$derived" -parallel-testing-enabled NO)
xcodebuild "${build[@]}" build-for-testing
xcrun simctl install "$device" "$derived/Build/Products/Debug-iphonesimulator/StudyBuddyPocket.app"
storage=$(xcrun simctl get_app_container "$device" com.apple.DocumentsApp groups | awk -F '\t' '$1 == "group.com.apple.FileProvider.LocalStorage" {print $2}')
[[ -n "$storage" && -d "$storage" ]] || { print -u2 "Simulator local Files storage unavailable"; exit 1; }
# A newly created simulator has the Files app group before its first local document.
mkdir -p "$storage/File Provider Storage"
name="StudyBuddy-Verification-$(uuidgen)"
fixture="$storage/File Provider Storage/$name.json"
[[ ! -e "$fixture" ]] || exit 1
trap 'rm -f "$fixture" "$fixture.tmp"' EXIT
cat > "$fixture" <<'JSON'
{"format":"StudyBuddy.snapshot.v1","updatedAt":800000000,"values":{"stage":3,"sets":7,"harvest":2,"food":86,"mood":92,"week":{"startsOn":"2026-12-07","minutes":23,"tasks":4,"sets":2,"harvests":1}}}
JSON
export TEST_RUNNER_STUDYBUDDY_FILE_TEST=1
export TEST_RUNNER_STUDYBUDDY_STAGED_TEST=1
export TEST_RUNNER_STUDYBUDDY_FIXTURE_NAME="$name"
suite=PocketUITests/PocketTests
xcodebuild "${build[@]}" -only-testing:"$suite/testPocketHome" -only-testing:"$suite/testReadPreparedSnapshot" test-without-building
print -r -- '{"format":' > "$fixture.tmp"
mv "$fixture.tmp" "$fixture"
(
  for attempt in {1..100}; do
    # XCTest can reinstall its runner in a new data container between invocations.
    runner=$(xcrun simctl get_app_container "$device" org.studybuddycommunity.StudyBuddy.pocket.uitests.xctrunner data 2>/dev/null) || runner=""
    if [[ -n "$runner" && -e "$runner/Documents/$name.ready" ]]; then
      cat > "$fixture.tmp" <<'JSON'
{"format":"StudyBuddy.snapshot.v1","updatedAt":800000060,"values":{"stage":4,"sets":8,"harvest":1,"food":89,"mood":90,"thinness":0.36,"sick":true}}
JSON
      mv "$fixture.tmp" "$fixture"
      print "Replaced the selected fixture while its foreground view was open."
      exit 0
    fi
    sleep 1
  done
  exit 1
) &
update_pid=$!
trap 'kill "$update_pid" 2>/dev/null || true; rm -f "$fixture" "$fixture.tmp"' EXIT
xcodebuild "${build[@]}" -only-testing:"$suite/testDamagedLinkedFileKeepsLastGoodSnapshot" test-without-building
wait "$update_pid"
trap 'rm -f "$fixture" "$fixture.tmp"' EXIT
xcodebuild "${build[@]}" -only-testing:"$suite/testUpdatedLinkedFileReflectsWeekOptOut" test-without-building
