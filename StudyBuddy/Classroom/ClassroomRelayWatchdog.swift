import Foundation

/// Couples a relay's lifetime to the app even when macOS kills the app without notifying it.
final class ClassroomRelayWatchdog {
  let process = Process()
  private let owner = Pipe()

  init(executable: String, arguments: [String], output: Pipe, graceSeconds: Int) {
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    // Only positional arguments carry the executable and arguments; the script is constant.
    process.arguments = ["-c", Self.script, "StudyBuddyRelay", String(graceSeconds), executable] + arguments
    process.standardInput = owner
    process.standardOutput = output
    process.standardError = output
  }

  func stop() {
    // Releasing this descriptor is also what happens if the app itself is killed.
    try? owner.fileHandleForWriting.close()
  }

  private static let script = #"""
    grace=$1
    shift
    "$@" </dev/null &
    relay=$!
    exec 3<&0
    (
      timer=
      trap 'if [ -n "$timer" ]; then kill "$timer" 2>/dev/null; wait "$timer" 2>/dev/null; fi; exit 0' TERM
      # Nothing writes payloads to this pipe. EOF means the owner has gone away.
      IFS= read -r ignored || :
      kill -TERM "$relay" 2>/dev/null || exit 0
      /bin/sleep "$grace" &
      timer=$!
      wait "$timer"
      kill -KILL "$relay" 2>/dev/null || :
    ) <&3 3<&- >/dev/null 2>&1 &
    monitor=$!
    exec 3<&-
    wait "$relay"
    status=$?
    kill "$monitor" 2>/dev/null || :
    wait "$monitor" 2>/dev/null || :
    exit "$status"
    """#
}
