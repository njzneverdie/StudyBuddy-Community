import Foundation

@main enum QuotaChecks {
  struct CheckFailed: Error { let reason: String }

  @MainActor static func main() async throws {
    try OpenAIQuotaChecks.run()
    try ClaudeChecks.run()

    let now = Date()
    let window = UsageWindow(title: "每週", usedPercent: 33.5, resetsAt: now)
    guard window.remainingPercent == 66.5, !window.isCurrent(at: now),
          window.isCurrent(at: now.addingTimeInterval(-1)) else {
      throw CheckFailed(reason: "remaining percentage or reset boundary")
    }
    let fixture = UsageDashboard { provider in
      if provider == .claude { throw ClaudeQuota.Failure.needsSubscription }
      return [window]
    }
    fixture.refresh()
    try await waitForRefresh(fixture)
    guard case .available(let windows, _) = fixture.readings[.chatGPT], windows == [window],
          case .unavailable = fixture.readings[.claude] else {
      throw CheckFailed(reason: "a provider failure must not hide the other provider")
    }

    // An old request can return even after the user closed and reopened the window.
    let gate = Gate()
    let reopening = UsageDashboard { _ in try await gate.next() }
    reopening.refresh()
    reopening.refresh()
    try await gate.waitForCalls(2)
    reopening.stop()
    reopening.refresh()
    try await gate.waitForCalls(4)
    await gate.finish(from: 2, through: 3, with: [window])
    try await waitForRefresh(reopening)
    await gate.finish(from: 0, through: 1, with: [])
    try await Task.sleep(for: .milliseconds(30))
    for provider in UsageProvider.allCases {
      guard case .available(let windows, _) = reopening.readings[provider], windows == [window] else {
        throw CheckFailed(reason: "closed window left a stale result after reopening")
      }
    }
    reopening.stop()
    guard reopening.readings.isEmpty else { throw CheckFailed(reason: "closed window retained account data") }
    try await checkSharedDashboard()
    print("PASS provider protocols, failures, reset boundary, independent providers, close/reopen and duplicate refresh")
    if CommandLine.arguments.contains("--live") {
      for provider in UsageProvider.allCases {
        let result = try await provider.read()
        for limit in result {
          let reset = limit.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? "無"
          print("\(provider.title)・\(limit.title) 剩餘 \(limit.remainingPercent.formatted())%　重設 \(reset)")
        }
      }
    }
  }

  @MainActor private static func checkSharedDashboard() async throws {
    let chat = Gate(), claude = Gate()
    let dashboard = UsageDashboard { provider in
      try await (provider == .chatGPT ? chat : claude).next()
    }
    var sent: [CompanionUsage] = []
    dashboard.onUsageChange = { sent.append($0) }
    let start = Date()
    let weekly = UsageWindow(title: "每週", usedPercent: 0, resetsAt: start.addingTimeInterval(86_400))
    let expired = UsageWindow(title: "5 小時", usedPercent: 100, resetsAt: start)
    let scoped = UsageWindow(title: "自訂模型 每週", usedPercent: 90, resetsAt: nil)

    dashboard.refreshIfDue(at: start, interval: 300)
    try await chat.waitForCalls(1)
    try await claude.waitForCalls(1)
    await chat.finish(from: 0, through: 0, with: [expired, weekly])
    for _ in 0..<200 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    guard let first = sent.first, first.chatGPT.map(\.title) == ["每週"],
          first.chatGPT[0].usedPercent == 0, first.chatGPTCheckedAt != nil,
          first.claudeCheckedAt == nil else { throw CheckFailed(reason: "independent first provider result") }
    await claude.finish(from: 0, through: 0, with: [weekly, scoped])
    try await waitForRefresh(dashboard)
    guard sent.count == 2, sent.last?.claude.map(\.title) == ["每週"],
          sent.last?.chatGPTCheckedAt == first.chatGPTCheckedAt, sent.last?.claudeCheckedAt != nil else {
      throw CheckFailed(reason: "export only general quotas with each provider's check time")
    }

    dashboard.refreshIfDue(at: start.addingTimeInterval(299), interval: 300)
    guard !dashboard.isRefreshing else { throw CheckFailed(reason: "reopening a view queried too early") }
    dashboard.setSuspended(true)
    dashboard.refreshIfDue(at: start.addingTimeInterval(301), interval: 300)
    dashboard.refresh()
    guard !dashboard.isRefreshing else { throw CheckFailed(reason: "suspended dashboard started a read") }
    dashboard.setSuspended(false)
    dashboard.refreshIfDue(at: start.addingTimeInterval(302), interval: 300)
    try await chat.waitForCalls(2)
    try await claude.waitForCalls(2)
    await chat.finish(from: 1, through: 1, with: [])
    await claude.finish(from: 1, through: 1, with: [weekly])
    try await waitForRefresh(dashboard)
    guard dashboard.companionUsage.chatGPT.isEmpty, dashboard.companionUsage.claude.count == 1,
          dashboard.companionUsage.chatGPTCheckedAt != nil else { throw CheckFailed(reason: "failed read left stale quota") }
    dashboard.refreshIfDue(at: start.addingTimeInterval(304), interval: 300)
    guard !dashboard.isRefreshing else { throw CheckFailed(reason: "failed read caused a retry storm") }
    print("PASS shared background collection, provider isolation, privacy, failure backoff and suspension")
  }

  @MainActor private static func waitForRefresh(_ dashboard: UsageDashboard) async throws {
    for _ in 0..<200 where dashboard.isRefreshing { try await Task.sleep(for: .milliseconds(10)) }
    guard !dashboard.isRefreshing else { throw CheckFailed(reason: "refresh did not finish") }
  }

  private actor Gate {
    private var calls: [CheckedContinuation<[UsageWindow], Never>] = []

    func next() async throws -> [UsageWindow] {
      await withCheckedContinuation { calls.append($0) }
    }
    func waitForCalls(_ count: Int) async throws {
      for _ in 0..<200 where calls.count < count { try await Task.sleep(for: .milliseconds(10)) }
      guard calls.count == count else { throw CheckFailed(reason: "unexpected provider call count") }
    }
    func finish(from lower: Int, through upper: Int, with result: [UsageWindow]) {
      for index in lower...upper { calls[index].resume(returning: result) }
    }
  }
}
