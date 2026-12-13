#!/bin/bash
# Build only committed Mac inputs. Pass the output directory and optionally a Git tag or commit.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 OUTPUT_DIRECTORY [GIT_REF]" >&2
  exit 2
fi
mkdir -p "$1"
output=$(cd "$1" && pwd -P)
cd "$(dirname "$0")/.."
revision=$(git rev-parse --verify --end-of-options "${2:-HEAD}^{commit}")
work=$(mktemp -d /private/tmp/StudyBuddyRelease.XXXXXXXX)
trap '/usr/bin/python3 -c "import shutil, sys; shutil.rmtree(sys.argv[1])" "$work"' EXIT
mkdir "$work/source"
git archive "$revision" LICENSE StudyBuddy StudyBuddy.xcodeproj Mobile/Shared Mobile/USB project.yml |
  tar -x -C "$work/source"

echo "Building Mac release from $revision"
cd "$work/source"
xcodebuild -quiet -project StudyBuddy.xcodeproj -scheme StudyBuddy -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/Derived" \
  'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  CODE_SIGN_STYLE=Manual GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
  SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO ENABLE_DEBUG_DYLIB=NO build
app="$work/Derived/Build/Products/Release/StudyBuddy.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
archive="StudyBuddy-$version-macOS-universal.zip"
cd "$work"
mkdir distribution
ditto --norsrc --noextattr --noacl "$app" distribution/StudyBuddy.app
cp source/LICENSE distribution/LICENSE
ditto -c -k --norsrc --noextattr --noacl distribution "$archive"
ditto -x -k "$archive" "$work/check"
cmp source/LICENSE check/LICENSE
app="$work/check/StudyBuddy.app"
codesign --verify --deep --strict --all-architectures "$app"
for executable in "$app/Contents/MacOS/StudyBuddy" "$app/Contents/Helpers/StudyBuddyUSBReceiver"; do
  architectures=" $(lipo -archs "$executable") "
  [[ "$architectures" == *" arm64 "* && "$architectures" == *" x86_64 "* ]] || {
    echo "Incomplete architecture set for $executable" >&2
    exit 1
  }
  codesign --verify --strict --all-architectures "$executable"
  codesign -dv "$executable" 2>&1 | grep '^Signature=adhoc$' >/dev/null
done

# The helper installer validates this digest again when a user opts in.
/usr/bin/python3 - "$app" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

contents = Path(sys.argv[1]) / "Contents"
manifest = json.loads((contents / "Resources/USBRelay/relay-manifest.json").read_bytes())
helper = contents / "Helpers/StudyBuddyUSBReceiver"
if hashlib.sha256(helper.read_bytes()).hexdigest() != manifest["binarySHA256"]:
    raise SystemExit("Bundled USB receiver diverges from its manifest")
for path in contents.rglob("*"):
    if path.is_symlink() or path.name in {".DS_Store", ".env", "embedded.provisionprofile"}:
        raise SystemExit(f"Unexpected bundle item: {path.name}")
    if path.is_file():
        data = path.read_bytes()
        if any(prefix in data for prefix in (b"/Users/", b"/var/folders/", b"/StudyBuddyRelease.")):
            raise SystemExit(f"Local build path found in {path.name}")
PY

shasum -a 256 "$archive" > "$archive.sha256"
cp "$archive" "$archive.sha256" "$output/"
cd "$output"
shasum -a 256 -c "$archive.sha256"
echo "Verified ad-hoc signed release: $output/$archive"
