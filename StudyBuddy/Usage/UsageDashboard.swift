import Combine
import Foundation

typealias UsageWindow = CompanionUsage.Window

enum UsageProvider: CaseIterable, Hashable {
  case chatGPT, claude

  var title: String {
    switch self {
    case .chatGPT: "ChatGPT · Work / Codex"
    case .claude: "Claude"
    }
  }

  var officialURL: URL {
    switch self {
    case .chatGPT: URL(string: "https://chatgpt.com/codex/settings/usage")!
    case .claude: URL(string: "https://claude.ai/settings/usage")!
    }
  }

  func read() async throws -> [UsageWindow] {
    switch self {
    case .chatGPT: try await OpenAIQuota.read()
    case .claude: try await ClaudeQuota.read()
    }
  }
}

enum QuotaReading {
  case loading
  case available([UsageWindow], Date)
  case unavailable(String)
}

@MainActor
final class UsageDashboard: ObservableObject {
  typealias Reader = (UsageProvider) async throws -> [UsageWindow]
  @Published private(set) var readings: [UsageProvider: QuotaReading] = [:]
  @Published private(set) var isRefreshing = false
  @Published private(set) var companionUsage = CompanionUsage(chatGPT: [], claude: [], chatGPTCheckedAt: nil, claudeCheckedAt: nil)
  var onUsageChange: ((CompanionUsage) -> Void)?
  private let reader: Reader
  private var refreshTask: Task<Void, Never>?
  private var lastAttempt: Date?
  private var suspended = false

  init(reader: @escaping Reader = { try await $0.read() }) { self.reader = reader }

  func refreshIfDue(at now: Date = Date(), interval: TimeInterval) {
    if let lastAttempt, now >= lastAttempt, now.timeIntervalSince(lastAttempt) < interval { return }
    start(at: now)
  }

  func refresh() {
    start(at: Date())
  }

  private func start(at now: Date) {
    guard !suspended, refreshTask == nil else { return }
    lastAttempt = now
    isRefreshing = true
    refreshTask = Task {
      async let chat: Void = update(.chatGPT)
      async let claude: Void = update(.claude)
      _ = await (chat, claude)
      guard !Task.isCancelled else { return }
      isRefreshing = false
      refreshTask = nil
    }
  }

  func setSuspended(_ value: Bool) {
    suspended = value
    if value, refreshTask != nil {
      cancelRefresh()
      // Retry an interrupted read on wake. A completed read keeps its normal interval.
      lastAttempt = nil
    }
  }

  func stop() {
    cancelRefresh()
    lastAttempt = nil
    companionUsage = CompanionUsage(chatGPT: [], claude: [], chatGPTCheckedAt: nil, claudeCheckedAt: nil)
    readings = [:]
  }

  private func cancelRefresh() {
    refreshTask?.cancel()
    refreshTask = nil
    isRefreshing = false
  }

  private func update(_ provider: UsageProvider) async {
    let result: QuotaReading
    do {
      let windows = try await reader(provider).filter { (0...100).contains($0.usedPercent) }
      result = windows.isEmpty
        ? .unavailable("這個帳號目前沒有可顯示的額度資料。")
        : .available(windows, Date())
    } catch {
      result = .unavailable(error.localizedDescription)
    }
    guard !Task.isCancelled else { return }
    let now = Date()
    readings[provider] = result
    var summary = companionUsage
    let windows: [CompanionUsage.Window]
    if case .available(let observed, _) = result {
      windows = observed.filter { window in
        window.isCurrent(at: now) && (provider == .chatGPT || ["5 小時", "每週"].contains(window.title))
      }
    } else {
      windows = []
    }
    switch provider {
    case .chatGPT:
      summary.chatGPT = windows
      summary.chatGPTCheckedAt = now
    case .claude:
      summary.claude = windows
      summary.claudeCheckedAt = now
    }
    companionUsage = summary
    onUsageChange?(summary)
  }
}
