import Foundation

@MainActor
private final class Probe {
  var received: [String] = []
  var release: CheckedContinuation<Void, Never>?
  var completions = 0
  func handle(_ id: String) async {
    received.append(id)
    await withCheckedContinuation { release = $0 }
  }
}

@main private struct WakeChecks {
  @MainActor static func wait(_ description: String, _ ready: () -> Bool) async {
    let limit = ContinuousClock.now.advanced(by: .seconds(15))
    while !ready() && ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(10)) }
    precondition(ready(), description)
  }

  @MainActor static func main() async {
    let resource = URL(string: CommandLine.arguments[1])!
    let issuing = CommandLine.arguments.contains("--issue")
    let restoring = CommandLine.arguments.contains("--reattach")
    let background = issuing || restoring || CommandLine.arguments.contains("--background")
    let identifier = issuing || restoring ? CommandLine.arguments.last! : "StudyBuddy.isolated." + UUID().uuidString
    let config = background ? URLSessionConfiguration.background(withIdentifier: identifier) : .ephemeral
    config.isDiscretionary = false
    config.timeoutIntervalForResource = 8
    let id = String(repeating: "a", count: 64)
    let probe = Probe()
    let wake = ClassroomWidgetWake(resource: resource, configuration: config) { await probe.handle($0) }
    if restoring {
      wake.restore { probe.completions += 1 }
      await wait("daemon did not redeliver the prior process's task") { probe.release != nil }
      precondition(probe.received == [id])
      probe.release?.resume()
      print("PASS background transfer and opaque task binding recovered by a new process")
      return
    }
    let task = wake.enqueue(id)!
    precondition(task.state != .suspended && task.taskDescription == id)
    if issuing { return }
    precondition(wake.enqueue(id) == nil && wake.enqueue("invalid") == nil)
    precondition(task.originalRequest?.url == resource && task.originalRequest?.httpBody == nil)
    precondition(task.originalRequest?.allHTTPHeaderFields?.isEmpty != false)
    await wait("URLSession did not deliver the public wake") { probe.release != nil || task.error != nil }
    if let error = task.error {
      print("Background URLSession daemon returned: " + error.localizedDescription)
      exit(2)
    }
    precondition(probe.received == [id])
    probe.release?.resume()

    // Deliver the restored daemon task to a fresh delegate, the sequence WidgetKit
    // uses after relaunch. The OS completion must wait for the secure second request.
    let restoredProbe = Probe()
    let restored = ClassroomWidgetWake(resource: resource, configuration: .ephemeral) { await restoredProbe.handle($0) }
    restored.restore { restoredProbe.completions += 1 }
    restored.urlSession(.shared, task: task, didCompleteWithError: nil)
    restored.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
    await wait("restored task binding missing") { restoredProbe.release != nil }
    precondition(restoredProbe.received == [id] && restoredProbe.completions == 0)
    restoredProbe.release?.resume()
    await wait("OS completion still pending after subscription reconciliation") { restoredProbe.completions == 1 }

    // Finishing events before WidgetKit supplies the closure is also legal.
    let failure = Probe()
    let rejected = ClassroomWidgetWake(resource: resource, configuration: .ephemeral) { await failure.handle($0) }
    rejected.urlSession(.shared, task: task, didCompleteWithError: URLError(.networkConnectionLost))
    rejected.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
    rejected.restore { failure.completions += 1 }
    await wait("failed wake must release WidgetKit completion") { failure.completions == 1 }
    precondition(failure.received.isEmpty)

    let nextProbe = Probe()
    let rounds = ClassroomWidgetWake(resource: resource, configuration: .ephemeral) { await nextProbe.handle($0) }
    rounds.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
    // The previous in-process batch finished without an OS completion closure.
    // Enqueuing a new batch must wait for its own didFinishEvents.
    _ = rounds.enqueue(String(repeating: "b", count: 64))
    rounds.restore { nextProbe.completions += 1 }
    await wait("second batch transfer missing") { nextProbe.release != nil }
    precondition(nextProbe.completions == 0)
    rounds.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
    nextProbe.release?.resume()
    await wait("new batch used stale completion state") { nextProbe.completions == 1 }
    print("PASS " + (background ? "background daemon" : "loopback URLSession") + " GET, synchronous resume, deduplication, restored binding and bounded completion")
  }
}
