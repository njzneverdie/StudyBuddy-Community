import Foundation

enum ClaudeQuota {
  enum Failure: LocalizedError {
    case missingCLI, needsSubscription, unsupported, unavailable

    var errorDescription: String? {
      switch self {
      case .missingCLI: return "找不到 Claude Code。請安裝 Claude Code 並登入 Claude 訂閱帳號。"
      case .needsSubscription: return "Claude Code 沒有提供訂閱額度，請確認已登入 Claude 訂閱帳號。"
      case .unsupported: return "無法辨識 Claude Code 的用量回覆，請確認 CLI 已更新。"
      case .unavailable: return "Claude 暫時無法提供用量，請稍後再試。"
      }
    }
  }

  static func read() async throws -> [UsageWindow] {
    let task = Task.detached(priority: .utility) {
      var environment = ProcessInfo.processInfo.environment
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
      let directories = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        + paths.filter { $0.hasPrefix("/") }
      guard let executable = directories.map({ $0 + "/claude" })
        .first(where: FileManager.default.isExecutableFile(atPath:)) else { throw Failure.missingCLI }

      environment["PATH"] = directories.joined(separator: ":")
      environment["DISABLE_AUTOUPDATER"] = "1"
      let arguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
        "--tools", "", "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#
      ]
      return try QuotaCommand.run(executable: URL(fileURLWithPath: executable),
                                  arguments: arguments, environment: environment,
                                  directory: URL(fileURLWithPath: "/"), timeout: 15) { command in
        // SDK get_usage is the structured counterpart to /usage. No model turn is submitted.
        try command.send(#"{"type":"control_request","request_id":"studybuddy-quota","request":{"subtype":"get_usage","skip_behaviors":true}}"#)
        while true {
          if let windows = try parse(line: command.nextLine()) { return windows }
        }
      }
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private struct Envelope: Decodable {
    let type: String
    let response: ControlReply?
    struct ControlReply: Decodable {
      let request_id: String?
      let subtype: String?
      let response: Usage?
      let error: String?
    }
  }

  private struct Usage: Decodable {
    let subscription_type: String?
    let rate_limits_available: Bool?
    let rate_limits: Limits?
  }

  private struct Limits: Decodable {
    let five_hour, seven_day, seven_day_opus, seven_day_sonnet: Window?
    let seven_day_cowork, seven_day_oauth_apps: Window?
    let model_scoped: [Window]?
  }

  private struct Window: Decodable {
    let utilization, utilization_precise: Double?
    let resets_at, display_name: String?

    func titled(_ title: String) -> UsageWindow? {
      // The CLI reports a blocked bucket as 100, even when precise rounding is just under 100.
      guard let nominal = utilization, (0...100).contains(nominal) else { return nil }
      let precise = utilization_precise.flatMap { (0...100).contains($0) ? $0 : nil }
      let reset = resets_at.flatMap { text in
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: text) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: text)
      }
      return UsageWindow(title: title, usedPercent: nominal == 100 ? nominal : precise ?? nominal, resetsAt: reset)
    }
  }

  static func parse(line: Data) throws -> [UsageWindow]? {
    // The CLI may interleave lifecycle notifications with the control response.
    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
          object["type"] as? String == "control_response",
          let header = object["response"] as? [String: Any],
          header["request_id"] as? String == "studybuddy-quota" else { return nil }
    guard let reply = try? JSONDecoder().decode(Envelope.self, from: line).response else {
      throw Failure.unsupported
    }
    guard reply.subtype == "success", let usage = reply.response else {
      let detail = (reply.error ?? "").lowercased()
      if detail.contains("unknown") || detail.contains("unsupported") { throw Failure.unsupported }
      throw Failure.unavailable
    }
    guard usage.subscription_type != nil, usage.rate_limits_available == true else {
      throw Failure.needsSubscription
    }
    guard let limits = usage.rate_limits else { throw Failure.unavailable }
    var windows = [
      limits.five_hour?.titled("5 小時"), limits.seven_day?.titled("每週"),
      limits.seven_day_opus?.titled("Opus 每週"), limits.seven_day_sonnet?.titled("Sonnet 每週"),
      limits.seven_day_cowork?.titled("Cowork 每週"), limits.seven_day_oauth_apps?.titled("OAuth 應用程式每週")
    ].compactMap { $0 }
    for window in limits.model_scoped ?? [] {
      guard let name = window.display_name, !name.isEmpty,
            let extra = window.titled("\(name) 每週"),
            !windows.contains(where: { $0.title == extra.title }) else { continue }
      windows.append(extra)
    }
    guard !windows.isEmpty else { throw Failure.unavailable }
    return windows
  }
}
