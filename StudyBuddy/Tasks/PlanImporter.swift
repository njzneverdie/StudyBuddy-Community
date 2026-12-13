import Foundation

enum PlanImporter {
  static func lines(_ text: String, config: Config) -> [String] {
    text.components(separatedBy: .newlines).compactMap {
      let clean = $0.replacingOccurrences(
        of: config.importPrefixPattern, with: "", options: .regularExpression
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      return clean.isEmpty ? nil : clean
    }
  }
  static func size(_ title: String, _ c: Config) -> String {
    c.rewards.keys.first { title.hasPrefix("[\($0)]") } ?? c.defaultSize
  }
}
