#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyWidgetState.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp StudyBuddy/Classroom/classroom.json "$work/"
# Suppress WidgetCenter IPC while keeping all membership/observation logic intact.
sed 's/WidgetCenter.shared/TestWidgetCenter.shared/g' Mobile/Shared/ClassroomWidgetStore.swift > "$work/Store.swift"
# Same-file extension exposes the private refresh only in this temporary test build.
cp Mobile/Widget/ClassroomWidgetProvider.swift "$work/Provider.swift"
cat >> "$work/Provider.swift" <<'SWIFT'
extension ClassroomWidgetProvider {
  @MainActor static func testedRefresh() async -> ClassroomWidgetEntry { await refresh() }
}
SWIFT
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  StudyBuddy/Classroom/ClassroomWire.swift "$work/Store.swift" \
  "$work/Provider.swift" Verification/ClassroomWidgetState/{Support,Checks}.swift -o "$work/Check"
"$work/Check"
