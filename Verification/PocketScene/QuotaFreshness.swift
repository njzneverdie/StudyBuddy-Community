import Foundation

@MainActor func checkQuotaFreshness() throws {
  precondition(PhoneRules.shared.group == "local.studybuddy.isolated.sceneproof")
  try PhoneStore.selectUSB(true)
  UserDefaults.standard.set(true, forKey: "nearbySceneEnabled")
  defer {
    UserDefaults.standard.removeObject(forKey: "nearbySceneEnabled")
    try? PhoneStore.selectUSB(false)
  }
  let selection = PhoneStore.nearbySelection!
  let provider = PocketProvider()
  let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
  func minute(_ offset: Int) -> Date { start.addingTimeInterval(Double(offset) * 60) }
  let renewal = 15
  let historical = 30
  let window = CompanionUsage.Window(title: "每週", usedPercent: 23, resetsAt: minute(55))
  var sample = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: start,
                                 values: .init(stage: 2, sets: 0, harvest: 0, food: 80, mood: 80))
  var usage = CompanionUsage(chatGPT: [window], claude: [window],
                             chatGPTCheckedAt: start, claudeCheckedAt: start)
  var installed = sample
  func deliver(_ date: Date) throws -> Bool {
    sample.updatedAt = date
    sample.values.usage = usage
    let requested = try PhoneStore.receiveNearby(sample, selection: selection, at: date)
    precondition(PhoneStore.snapshot == sample, "Accepted observations should reach the phone cache")
    if requested { installed = sample }
    return requested
  }
  func checkDelivery(at date: Date, reload: Bool, _ reason: String) throws {
    let requested = try deliver(date)
    precondition(requested == reload, reason)
  }
  func dates(_ snapshot: CompanionSnapshot) -> Set<Date> {
    Set(provider.entries(at: snapshot.updatedAt, snapshot: snapshot).map(\.date))
  }

  try checkDelivery(at: start, reload: true, "First quota should reach the widget")
  let initial = installed
  precondition(dates(initial).contains(minute(historical)), "Offline snapshot needs a 30-minute historical entry")
  precondition(provider.nextRefresh(after: start, snapshot: initial) == minute(renewal),
               "Request a fresh read before an unchanged quota would be labeled historical")

  // A separate scene update eight minutes in must not restart either provider's clock.
  sample.values.sets += 1
  try checkDelivery(at: minute(8), reload: true, "A visible pet change should request a reload")
  precondition(provider.nextRefresh(after: minute(8), snapshot: installed) == minute(renewal),
               "A newer scene must preserve the absolute quota refresh deadline")
  usage.chatGPTCheckedAt = minute(14)
  try checkDelivery(at: minute(14), reload: false, "Coalesce early unchanged readings")
  usage.chatGPTCheckedAt = minute(renewal)
  try checkDelivery(at: minute(renewal), reload: true, "A newer ChatGPT reading at the renewal boundary must reach the widget")
  precondition(installed.usage?.claudeCheckedAt == start)
  try checkDelivery(at: minute(16), reload: false, "A scene heartbeat cannot renew either reading")
  usage.claudeCheckedAt = minute(17)
  try checkDelivery(at: minute(17), reload: true, "Claude can renew independently of the recent ChatGPT reload")
  let renewed = installed
  let renewedDates = dates(renewed)
  precondition(!renewedDates.contains(minute(historical)) &&
               renewedDates.contains(minute(renewal + historical)) && renewedDates.contains(minute(17 + historical)),
               "Offline transitions must follow each provider's last delivered check")
  precondition(provider.nextRefresh(after: minute(17), snapshot: renewed) == minute(renewal * 2),
               "ChatGPT's earlier sample sets the next renewal request")

  try checkDelivery(at: minute(48), reload: false, "A long offline interval and unchanged timestamps cannot keep quotas fresh")
  precondition(installed == renewed)
  let reset = minute(55)
  precondition(renewedDates.contains(reset) &&
               renewed.usage?.window(for: .chatGPT, at: reset)?.isCurrent(at: reset) == false &&
               renewed.usage?.window(for: .claudeWeek, at: reset)?.isCurrent(at: reset) == false,
               "A reset offline quota cannot continue to show its old percentage")
  usage.claude = []
  usage.claudeCheckedAt = minute(49)
  try checkDelivery(at: minute(49), reload: true, "An unavailable provider should reach the widget immediately")
  precondition(installed.usage?.window(for: .claudeWeek, at: minute(49)) == nil &&
               installed.usage?.chatGPTCheckedAt == minute(renewal),
               "An unavailable Claude result must preserve the last ChatGPT reading")
  precondition(provider.nextRefresh(after: minute(49), snapshot: installed) == minute(49 + historical),
               "A missing provider and an offline provider should use the normal widget refresh interval")
  usage.chatGPTCheckedAt = minute(50)
  usage.chatGPT[0].resetsAt = minute(120)
  try checkDelivery(at: minute(50), reload: true, "A fresh result must restore the offline provider")
  usage.chatGPTCheckedAt = minute(39)
  try checkDelivery(at: minute(51), reload: true, "A newer snapshot must replace a timestamp corrected backwards")
  precondition(dates(installed).contains(minute(39 + historical)) && !dates(installed).contains(minute(50 + historical)),
               "A backwards clock correction must bring the historical entry forward")
  try checkDelivery(at: minute(52), reload: false, "A repeated corrected timestamp should not request a second reload")
  print("PASS unchanged quota renewal, independent samples, offline freshness, reset, unavailable provider and clock correction")
}
