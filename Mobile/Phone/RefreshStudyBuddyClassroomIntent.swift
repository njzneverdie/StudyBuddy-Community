import AppIntents
import Foundation

struct RefreshStudyBuddyClassroomIntent: AppIntent {
  static let title: LocalizedStringResource = "更新自習教室人數"
  static let description = IntentDescription("向目前的教室取得最新座位名單，更新主畫面上的 StudyBuddy 小工具。")
  static let openAppWhenRun = false

  func perform() async throws -> some IntentResult {
    if await ClassroomWidgetStore.refresh(fromShortcut: true) == .offline {
      throw ClassroomUnavailable()
    }
    return .result()
  }

  private struct ClassroomUnavailable: LocalizedError {
    var errorDescription: String? { "暫時無法更新教室人數，已保留上次的名單。" }
  }
}
