import Foundation

enum ClaudeChecks {
  static func run() throws {
    func parse(_ limits: String, subscription: String = #""pro""#, available: Bool = true) throws -> [UsageWindow]? {
      let body = """
        {"type":"control_response","response":{"request_id":"studybuddy-quota","subtype":"success","response":{
        "subscription_type":\(subscription),"rate_limits_available":\(available),"rate_limits":\(limits)}}}
        """
      return try ClaudeQuota.parse(line: Data(body.utf8))
    }
    let limits = """
      {"five_hour":{"utilization":22,"utilization_precise":21.7,"resets_at":"2026-12-13T03:40:00.198565+00:00"},
      "seven_day":{"utilization":100,"utilization_precise":99.96,"resets_at":"2026-12-19T16:00:00Z"},
      "seven_day_sonnet":{"utilization":null},"seven_day_opus":{"utilization":0},
      "model_scoped":[{"display_name":"Opus","utilization":0},{"display_name":"Fable","utilization":25}],
      "extra_usage":{"is_enabled":true,"utilization":88}}
      """
    let windows = try parse(limits) ?? []
    precondition(windows.map(\.usedPercent) == [21.7, 100, 0, 25])
    precondition(windows.map(\.title) == ["5 小時", "每週", "Opus 每週", "Fable 每週"])
    precondition(windows[0].resetsAt != nil && windows[1].resetsAt != nil && windows[2].resetsAt == nil)
    let notification = try ClaudeQuota.parse(line: Data(#"{"type":"system"}"#.utf8))
    let unrelated = try ClaudeQuota.parse(line: Data(#"{"type":"control_response","response":{"request_id":"elsewhere"}}"#.utf8))
    precondition(notification == nil && unrelated == nil)
    do {
      _ = try parse("null", subscription: "null", available: false)
      preconditionFailure("Expected a subscription error")
    } catch ClaudeQuota.Failure.needsSubscription {}
    do {
      _ = try parse(#"{"five_hour":{"utilization":120},"seven_day":{"utilization":null}}"#)
      preconditionFailure("Missing or invalid percentages must not be displayed")
    } catch ClaudeQuota.Failure.unavailable {}
  }
}
