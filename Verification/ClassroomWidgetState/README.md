# Classroom widget state regression checks

Run from the repository with `Verification/ClassroomWidgetState/run.zsh`.
Requires macOS and Xcode's Swift compiler; no simulator is needed.

Compiles the current ClassroomWire, ClassroomWidgetStore and ClassroomWidgetProvider.
A random UserDefaults suite replaces PhoneStore, a continuation-controlled fake replaces
ClassroomTransport, and WidgetCenter reload calls are suppressed in a temporary store
copy. A same-file extension in a temporary provider copy exposes its private refresh.
All temporary files and the defaults suite are removed after execution.
No keychain, app group, live network, installation, deployment or device operations.

Checks self/away exclusion, stale boundary/future timestamps, offline retention,
late success after leaving, late invalidRoom after switching address, late success
after leaving/rejoining the same room, generation isolation, offline latest zero-count
observation, older observation rejection, and legacy seat/desk optional fields.

These are state/provider checks, not visual, real-network, timeout-cancellation,
cross-process storage, or personal-keychain integration tests. The real transport's
watch behavior and the widget's rendered labels remain separate integration checks.
