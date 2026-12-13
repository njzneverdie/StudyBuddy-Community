import Foundation

struct Config: Codable {
  struct BodyCondition: Codable {
    var lossPerInactiveDay, recoveryPerStudyMinute, recoveryPerTask: Double
    var moderateThreshold, severeThreshold: Double
    var maxTorsoNarrowing, maxSlouch, maxEarDrop: Double
    var healthyLabel, mildLabel, moderateLabel, severeLabel: String

    var valid: Bool {
      [lossPerInactiveDay, recoveryPerStudyMinute, recoveryPerTask].allSatisfy { $0 > 0 && $0 <= 1 }
        && 0 < moderateThreshold && moderateThreshold < severeThreshold && severeThreshold <= 1
        && [maxTorsoNarrowing, maxSlouch, maxEarDrop].allSatisfy { (0..<1).contains($0) }
        && [healthyLabel, mildLabel, moderateLabel, severeLabel].allSatisfy { !$0.isEmpty }
    }
  }
  var tomorrowNote: TomorrowNoteSettings
  var hobbies: HobbySettings
  var bodyCondition: BodyCondition
  var cursorPlay: CursorPlaySettings
  var atelier: AtelierSettings
  var initialSatiety, initialMood, maximum, foodDecay, moodDecay, studyMood, studyXP,
    trainingMinimum, distractionLoss, offlineHours, goal, taskRatio, sickLoss, sickMultiplier, weak,
    low, bored, vigorous, idleSeconds, angrySeconds, pollSeconds, bubbleMin, bubbleMax,
    bubbleDuration, eventDuration, frameSeconds, neutralCycle, neutralWalk, debugStep: Double
  var sleepStart, sleepEnd, sickDays, recoveryDays: Int
  struct Appearance: Codable {
    var benchTopHeight, benchLegWidth, benchLegHeight, benchYOffset, foodWidth, bubbleGap,
      footSpacing, footHeight, stepHeight, footOffset, torsoRadius, torsoHeight, torsoOffset,
      headOffset, skinGreen, skinBlue, faceSize, armSpacing, armWidth, armHeight, armOffset, bounce,
      breath, bandHeight, bandOffset: Double
    var cardSpacing, barLabelWidth, taskSpacing, rowSpacing, sizePickerWidth, keywordEditorHeight,
      editorBorderOpacity, bubbleInsetX, bubbleInsetY, bubbleRadius, bubbleShadowOpacity,
      bubbleShadowRadius, bubbleShadowY: Double
    var cardWidth, taskWidth, taskListHeight, settingsWidth, settingsHeight, headWidth, torsoWidth,
      growth, feetWidth, liftHeight, sickTilt, sleepTilt, stretchTilt, benchWidth: Double
  }
  var usageRefreshSeconds, musePollSeconds: Double
  var museAppBundleID: String
  var journal: JournalSettings
  var bedtime: BedtimeSettings
  var recap: RecapSettings
  var taskFocusMinutes: [Int]
  var focusPresetVersion: Int?
  var weeklyLife: WeeklyLife
  var dailyLife: DailyLife
  var snow: SnowSettings
  var companion: CompanionSettings
  var appearance: Appearance
  var foodSymbols, neutralPoses, faces: [String: String]
  var importPrefixPattern: String
  var settlementSeconds, arrivalDistance: Double
  var stages: [Double]
  var restDays: [Int]
  var study, distraction: [String]
  var listID: String?
  var listName, defaultSize: String
  var rewards: [String: [Double]]
  var frames: [String: Int]
  var speech: [String: [String]]
  var width, height, petSize, margin, speed, fps, idleFPS, benchX, dragThreshold: Double
}

enum Disk {
  static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[
    0
  ].appendingPathComponent("StudyBuddy")
  static let configURL = dir.appendingPathComponent("config.json")
  static func loadConfig(at configURL: URL = Disk.configURL,
                         defaults defaultURL: URL? = Bundle.main.url(forResource: "default_config", withExtension: "json")) throws -> Config {
    try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: configURL.path) {
      guard let source = defaultURL
      else { throw CocoaError(.fileNoSuchFile) }
      try FileManager.default.copyItem(at: source, to: configURL)
    }
    let original = try Data(contentsOf: configURL)
    var data = original
    var migrated = false
    let priorFocusPresets = [[10, 20, 40], [20, 30, 40, 50, 60]]
    func hasPriorPresets(_ saved: [String: Any]) -> Bool {
      guard let values = saved["taskFocusMinutes"] as? [Int] else { return false }
      return priorFocusPresets.contains(values)
    }
    if var saved = try JSONSerialization.jsonObject(with: original) as? [String: Any],
      saved["tomorrowNote"] == nil || saved["hobbies"] == nil || saved["bodyCondition"] == nil || saved["focusPresetVersion"] == nil || saved["museAppBundleID"] == nil || saved["idleFPS"] == nil || (saved["recap"] as? [String: Any])?["postcardPixels"] == nil || saved["taskFocusMinutes"] == nil || saved["recap"] == nil || saved["musePollSeconds"] == nil || saved["journal"] == nil || (saved["weeklyLife"] as? [String: Any])?["alternates"] == nil
        || (saved["atelier"] as? [String: Any])?["pawStudio"] == nil || saved["cursorPlay"] == nil
        || saved["bedtime"] == nil || saved["usageRefreshSeconds"] == nil
        || (saved["weeklyLife"] as? [String: Any])?["gymKits"] == nil
        || (saved["weeklyLife"] as? [String: Any])?["pins"] == nil
        || (saved["weeklyLife"] as? [String: Any])?["juices"] == nil || saved["companion"] == nil || saved["snow"] == nil
        || (saved["dailyLife"] as? [String: Any])?["meals"] == nil
        || (saved["dailyLife"] as? [String: Any])?["hygiene"] == nil,
      let url = defaultURL,
      let defaults = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    {
      if saved["focusPresetVersion"] == nil {
        if hasPriorPresets(saved) { saved["taskFocusMinutes"] = defaults["taskFocusMinutes"] }
        saved["focusPresetVersion"] = defaults["focusPresetVersion"]
      }
      if saved["dailyLife"] == nil, var companion = saved["companion"] as? [String: Any],
        var holidays = companion["holidays"] as? [[String: Any]],
        let stock = (defaults["companion"] as? [String: Any])?["holidays"] as? [[String: Any]]
      {
        let previous = stock.filter { $0["introducedIn"] == nil }.map {
          $0.filter { $0.key != "effect" }
        }
        let originalSchedule = NSArray(array: holidays).isEqual(to: previous)
        for index in holidays.indices where holidays[index]["effect"] == nil {
          if let rule = stock.first(where: {
            ($0["symbol"] as? String) == (holidays[index]["symbol"] as? String)
          }) {
            holidays[index]["effect"] = rule["effect"]
          }
        }
        companion["holidays"] = originalSchedule ? stock : holidays
        saved["companion"] = companion
      }
      for key in ["tomorrowNote", "hobbies", "bodyCondition", "companion", "snow", "dailyLife", "weeklyLife", "journal", "musePollSeconds", "recap", "taskFocusMinutes", "idleFPS", "museAppBundleID"] where saved[key] == nil {
        saved[key] = defaults[key]
      }
      for key in ["atelier", "cursorPlay"] where saved[key] == nil { saved[key] = defaults[key] }
      if var atelier = saved["atelier"] as? [String: Any], atelier["pawStudio"] == nil {
        atelier["pawStudio"] = (defaults["atelier"] as? [String: Any])?["pawStudio"]
        saved["atelier"] = atelier
      }
      if saved["bedtime"] == nil { saved["bedtime"] = defaults["bedtime"] }
      if saved["usageRefreshSeconds"] == nil { saved["usageRefreshSeconds"] = defaults["usageRefreshSeconds"] }
      if var recap = saved["recap"] as? [String: Any], recap["postcardPixels"] == nil {
        recap["postcardPixels"] = (defaults["recap"] as? [String: Any])?["postcardPixels"]
        saved["recap"] = recap
      }
      if var week = saved["weeklyLife"] as? [String: Any], let stock = defaults["weeklyLife"] as? [String: Any] {
        for key in ["pins", "juices", "alternates", "gymKits"] where week[key] == nil { week[key] = stock[key] }
        saved["weeklyLife"] = week
      }
      if var life = saved["dailyLife"] as? [String: Any], life["meals"] == nil,
        let stock = defaults["dailyLife"] as? [String: Any],
        var meals = stock["meals"] as? [[String: Any]],
        let dinner = meals.firstIndex(where: { $0["id"] as? String == "dinner" })
      {
        for (old, new) in [
          ("dinnerStartMinute", "startMinute"), ("dinnerEndMinute", "endMinute"),
          ("dishes", "dishes"),
        ] {
          if let value = life.removeValue(forKey: old) { meals[dinner][new] = value }
        }
        life["meals"] = meals
        life["mealSatiety"] = life.removeValue(forKey: "dinnerSatiety") ?? stock["mealSatiety"]
        for key in ["biteInterval", "eatingSeconds"] { life[key] = stock[key] }
        saved["dailyLife"] = life
      }
      if var life = saved["dailyLife"] as? [String: Any], life["hygiene"] == nil {
        life["hygiene"] = (defaults["dailyLife"] as? [String: Any])?["hygiene"]
        saved["dailyLife"] = life
      }
      data = try JSONSerialization.data(
        withJSONObject: saved, options: [.prettyPrinted, .sortedKeys])
      migrated = true
    }
    let c = try JSONDecoder().decode(Config.self, from: data)
    guard c.atelier.valid, c.cursorPlay.valid else { throw CocoaError(.coderInvalidValue) }
    guard c.bedtime.valid, c.usageRefreshSeconds >= 60 else { throw CocoaError(.coderInvalidValue) }
    guard c.tomorrowNote.valid, c.hobbies.valid, c.bodyCondition.valid, c.petSize > 0, c.width >= c.petSize, c.height >= c.petSize, c.fps > 0, c.idleFPS > 0, c.speed >= 0 else {
      throw CocoaError(.coderInvalidValue)
    }
    guard (520...4160).contains(c.recap.postcardPixels), !c.taskFocusMinutes.isEmpty, Set(c.taskFocusMinutes).count == c.taskFocusMinutes.count,
      c.taskFocusMinutes.allSatisfy({ (1...1440).contains($0) }), (1...52).contains(c.recap.retainedWeeks), (0...1).contains(c.recap.cropCenterY),
      c.recap.cropWidth > 0, c.recap.cropHeight > 0, c.musePollSeconds >= 1, (1...1000).contains(c.journal.limit), (1...100).contains(c.journal.basketCapacity), !c.journal.crop.name.isEmpty, c.weeklyLife.valid, c.dailyLife.hygiene.valid, !c.dailyLife.exercises.isEmpty, !c.dailyLife.meals.isEmpty,
      Set(c.dailyLife.meals.map(\.id)).count == c.dailyLife.meals.count,
      c.dailyLife.meals.allSatisfy({
        !$0.id.isEmpty && !$0.dishes.isEmpty && (0..<1440).contains($0.startMinute)
          && (0..<1440).contains($0.endMinute) && $0.startMinute != $0.endMinute
      }),
      c.dailyLife.eatingSeconds > 0, c.dailyLife.biteInterval >= c.dailyLife.eatingSeconds,
      c.dailyLife.mealSatiety >= 0,
      c.dailyLife.previewReps > 0, c.dailyLife.tableWidth > 0, c.dailyLife.tableHeight > 0,
      (0...100).contains(c.snow.count), (0...1).contains(c.snow.leftEdge),
      c.snow.fallSeconds >= 0.1,
      c.snow.sway >= 0, (0...1).contains(c.snow.opacity), c.stages.first == 0,
      c.stages == Array(Set(c.stages)).sorted(), c.stages.count == 5,
      (0...23).contains(c.sleepStart), (0...23).contains(c.sleepEnd), c.sleepStart != c.sleepEnd,
      c.bubbleMin > 0, c.bubbleMax >= c.bubbleMin, c.frameSeconds >= 0.001, c.pollSeconds > 0,
      c.eventDuration > 0, c.neutralCycle > 0, c.goal > 0, c.maximum > 0, c.offlineHours >= 0,
      c.frames.values.allSatisfy({ (1...100).contains($0) }),
      c.rewards[c.defaultSize] != nil, c.rewards.values.allSatisfy({ $0.count == 3 }),
      c.settlementSeconds > 0, (0...1).contains(c.benchX), c.arrivalDistance > 0,
      c.companion.focusSeconds > 0, c.companion.repSeconds > 0, c.companion.reps > 0,
      c.companion.clockSeconds > 0, !c.companion.plants.isEmpty, c.sickDays > 0, c.recoveryDays > 0,
      (0...1).contains(c.taskRatio),
      !c.listName.trimmingCharacters(in: .whitespaces).isEmpty
    else {
      throw NSError(
        domain: "StudyBuddy", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey:
            "config.json 的範圍有誤。請對照專案的 Resources/default_config.json 修正設定後再開啟。"
        ])
    }
    _ = try NSRegularExpression(pattern: c.importPrefixPattern)
    if migrated { try data.write(to: configURL, options: .atomic) }
    return c
  }
  static func save<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }
}
