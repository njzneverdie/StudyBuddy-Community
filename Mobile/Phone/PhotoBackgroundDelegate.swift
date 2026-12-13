import BackgroundTasks
import UIKit

@MainActor
final class PhotoBackgroundDelegate: NSObject, UIApplicationDelegate {
  private static var identifier: String? {
    (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first
  }

  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    NearbySceneCentral.shared.resume()
    if let identifier = Self.identifier {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
        MainActor.assumeIsolated { self.preparePhotos(task) }
      }
    }
    return true
  }

  static func schedule() {
    guard let identifier else { return }
    guard PhotoTransferBackground.isEnabled else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
      return
    }
    let request = BGProcessingTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date().addingTimeInterval(TimeInterval(PhoneRules.shared.photoTransfer.backgroundRefreshMinutes) * 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  private func preparePhotos(_ task: BGTask) {
    guard PhotoTransferBackground.isEnabled else {
      task.setTaskCompleted(success: true)
      return
    }
    Self.schedule()
    var finished = false
    func finish(_ success: Bool) {
      guard !finished else { return }
      finished = true
      task.setTaskCompleted(success: success)
    }
    let work = Task {
      await PhotoTransferBackground.refresh()
      finish(!Task.isCancelled)
    }
    task.expirationHandler = {
      work.cancel()
      Task { @MainActor in finish(false) }
    }
  }
}
