import Foundation

enum ActivityClassifier {
  static func classify(app: String, title: String, idle: Double, config: Config) -> Activity {
    if idle >= config.idleSeconds { return .idle }
    let fields = [app, title]
    func matches(_ terms: [String]) -> Bool {
      terms.contains { term in
        !term.isEmpty && fields.contains { $0.localizedCaseInsensitiveContains(term) }
      }
    }
    if matches(config.distraction) { return .distraction }
    if matches(config.study) { return .study }
    return .neutral
  }
}
