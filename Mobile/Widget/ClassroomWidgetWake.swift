#if !STUDYBUDDY_PERSONAL
import Foundation
#if os(iOS)
import WidgetKit
#endif

// Background transfers always follow redirects. This session fetches only a fixed
// public byte. The proof, token, room and member ID travel on the separate
// first-party session that refuses redirects.
final class ClassroomWidgetWake: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  typealias Retry = @Sendable (String) async -> Void
  private let resource: URL
  private let configuration: URLSessionConfiguration
  private let retry: Retry
  private let queue = DispatchQueue(label: "StudyBuddy.widget.subscription.wake")
  private var session: URLSession?
  private var queued = Set<String>()
  private var handling = 0
  private var finishedEvents = false
  private var completions: [() -> Void] = []

  #if os(iOS)
  static let identifier = "org.studybuddycommunity.StudyBuddy.pocket.widget.subscription-wake"
  static let shared: ClassroomWidgetWake = {
    let config = URLSessionConfiguration.background(withIdentifier: identifier)
    config.sharedContainerIdentifier = PhoneRules.shared.group
    config.sessionSendsLaunchEvents = true
    config.isDiscretionary = false
    config.timeoutIntervalForResource = 120
    let url = ClassroomRules.shared.directoryURL.appendingPathComponent("widget-wake.txt")
    return .init(resource: url, configuration: config) { id in
      if #available(iOS 26.0, *) {
        await ClassroomWidgetSubscription.shared.retry(wakeID: id, readToken: { await WidgetCenter.shared.currentPushInfo?.token },
                                                       send: ClassroomWidgetSubscription.send)
      }
    }
  }()
  #endif

  init(resource: URL, configuration: URLSessionConfiguration, retry: @escaping Retry) {
    self.resource = resource
    self.configuration = configuration
    self.retry = retry
    super.init()
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
  }

  // Access only on queue. Re-creating this session using the same identifier lets
  // WidgetKit deliver a transfer's events to a replacement extension process.
  private func connection() -> URLSession {
    if let session { return session }
    let result = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    session = result
    return result
  }

  // Called synchronously by WidgetPushHandler, before its execution window ends.
  @discardableResult func enqueue(_ wakeID: String) -> URLSessionDownloadTask? {
    queue.sync {
      guard Self.isWakeID(wakeID), queued.insert(wakeID).inserted else { return nil }
      if completions.isEmpty && handling == 0 { finishedEvents = false }
      var request = URLRequest(url: resource, cachePolicy: .reloadIgnoringLocalCacheData)
      request.httpShouldHandleCookies = false
      let task = connection().downloadTask(with: request)
      // Local daemon metadata. URLSession never puts the opaque binding on the wire.
      task.taskDescription = wakeID
      task.resume()
      return task
    }
  }

  func restore(completion: @escaping () -> Void) {
    queue.sync {
      completions.append(completion)
      _ = connection()
      finishIfReady()
    }
  }

  private static func isWakeID(_ id: String) -> Bool {
    id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    // The contents aren't used. Foundation deletes its temporary file after this callback.
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let id = task.taskDescription, Self.isWakeID(id) else { return }
    let http = task.response as? HTTPURLResponse
    let succeeded = error == nil && http?.url == resource && http?.statusCode == 200
    queue.async {
      self.queued.remove(id)
      guard succeeded else { return }
      self.handling += 1
      Task {
        await self.retry(id)
        self.queue.async {
          self.handling -= 1
          self.finishIfReady()
        }
      }
    }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    queue.async {
      self.finishedEvents = true
      self.finishIfReady()
    }
  }

  private func finishIfReady() {
    guard finishedEvents, handling == 0, !completions.isEmpty else { return }
    let callbacks = completions
    completions.removeAll()
    finishedEvents = false
    DispatchQueue.main.async { callbacks.forEach { $0() } }
  }
}
#endif
