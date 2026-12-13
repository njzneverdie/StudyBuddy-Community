import AppKit
import EventKit
import UniformTypeIdentifiers

final class RemindersService: NSObject, ObservableObject {
  let store = EKEventStore()
  let b: Buddy
  @Published var rows: [EKReminder] = []
  @Published var openTasks: [EKReminder] = []
  @Published var completedTasks: [EKReminder] = []
  @Published var museExportDate: Date?
  @Published var calendars: [EKCalendar] = []
  @Published var message = ""
  enum DreamSurface { case popover, list }
  private struct MorningDream {
    let text: String
    let surface: DreamSurface
  }
  @Published private var morningDream: MorningDream?

  func presentMorningDream(_ text: String?, on surface: DreamSurface, alreadyOpen: Bool) {
    if let text {
      morningDream = MorningDream(text: text, surface: surface)
    } else if !alreadyOpen || morningDream?.surface != surface {
      morningDream = nil
    }
  }

  func morningDream(on surface: DreamSurface) -> String? {
    morningDream?.surface == surface ? morningDream?.text : nil
  }

  func finishMorningDream(on surface: DreamSurface) {
    if morningDream?.surface == surface { morningDream = nil }
  }
  @Published var ready = false
  var selected: EKCalendar?
  @Published var importingPlan = false
  @Published var museStatus = ""
  @Published var museFile: [String:String]? = UserDefaults.standard.dictionary(forKey:"StudyBuddy.musePlan") as? [String:String]
  @Published var museReceipt = MuseReceipt.load()
  var museTimer: Timer?
  var lastMuseData: Data?
  var lastMirrorData: Data?
  @Published var museItems: [MusePlan.Item] = []
  private var lastStartCheck: DateInterval?
  private var lastCheckedSession: String?
  private var lastCheckIncludedReminderOnly = false
  var generation = 0
  var daily: [Date: DayCount] = [:]
  init(_ buddy: Buddy) {
    b = buddy
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(refresh), name: .EKEventStoreChanged, object: store)
  }
  func connect() {
    if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined { b.finishSync() }
    Task { @MainActor in
      do {
        guard try await store.requestFullAccessToReminders() else {
          unavailable()
          return
        }
        refresh()
      } catch {
        b.finishSync()
        ready = false
        message = error.localizedDescription
      }
    }
  }
  func unavailable() {
    b.finishSync()
    ready = false
    rows = []
    openTasks = []
    completedTasks = []
    message = "若要寫入 Apple 提醒事項，請在「系統設定 → 隱私權與安全性 → 提醒事項」允許 StudyBuddy。"
  }
  @objc func refresh() {
    if !Thread.isMainThread {
      DispatchQueue.main.async { self.refresh() }
      return
    }
    generation += 1
    let serial = generation
    guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
      unavailable()
      return
    }
    do {
      calendars = store.calendars(for: .reminder).filter(\.allowsContentModifications)
      let target: EKCalendar
      if let match = calendars.first(where: { $0.calendarIdentifier == b.c.listID })
        ?? calendars.first(where: { $0.title == b.c.listName })
      {
        target = match
      } else {
        guard
          let source = store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first(where: { $0.sourceType == .local })
        else {
          throw NSError(
            domain: "StudyBuddy", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "請先在提醒事項 App 建立可寫入的清單。"])
        }
        target = EKCalendar(for: .reminder, eventStore: store)
        target.source = source
        target.title = b.c.listName
        try store.saveCalendar(target, commit: true)
        calendars.append(target)
      }
      if b.c.listID != target.calendarIdentifier {
        b.c.listID = target.calendarIdentifier
        try Disk.save(b.c, to: Disk.configURL)
      }
      if selected?.calendarIdentifier != target.calendarIdentifier {
        ready = false
        rows = []
        openTasks = []
        completedTasks = []
      }
      selected = target
      store.fetchReminders(matching: store.predicateForReminders(in: [target])) { result in
        DispatchQueue.main.async {
          guard serial == self.generation else { return }
          guard let result else {
            self.b.finishSync()
            self.ready = false
            self.message = "無法讀取清單，請重新整理。"
            return
          }
          self.apply(result, target)
        }
      }
    } catch {
      b.finishSync()
      ready = false
      message = error.localizedDescription
    }
  }
  func companionID(_ reminder: EKReminder) -> String {
    if let identity = MusePlan.identity(reminder.url) { return MusePlan.rewardKey(identity.id) }
    return "reminder:" + reminder.calendarItemIdentifier
  }

  func apply(_ all: [EKReminder], _ target: EKCalendar) {
    let cal = Calendar.current
    let now = Date()
    let baseline = !b.state.knownLists.contains(target.calendarIdentifier)
    let scheduleChanged = reconcileNativeStarts(all)
    daily.removeAll()
    for r in all {
      if b.taskCompanion.session != nil { b.taskCompanion.reconcile(id: companionID(r), title: r.title ?? "", completed: r.isCompleted, now: b.uptime) }
      DayCount.record(due: dueDate(r), completed: r.isCompleted ? r.completionDate : nil, config: b.c, in: &daily)
    }
    let lastDay = cal.startOfDay(for: b.state.day)
    let fresh = daily.filter { $0.key >= lastDay }
    let changedCounts = fresh != b.state.counts || b.state.museCountSource != nil
    b.state.museCountSource = nil
    b.state.counts = fresh
    let floor = now.addingTimeInterval(-b.c.offlineHours * 3600)
    if !b.offline
      && all.contains(where: { $0.isCompleted && !b.state.fed.contains($0.calendarItemIdentifier) })
    {
      b.settle(b.activity)
    }
    let previousFedCount = b.state.fed.count
    var dirty = b.state.knownLists.insert(target.calendarIdentifier).inserted
    let completions = all.filter(\.isCompleted).sorted {
      ($0.completionDate ?? now, $0.calendarItemIdentifier) < ($1.completionDate ?? now, $1.calendarItemIdentifier)
    }
    completedTasks = Array(completions.reversed())
    for r in completions {
      if recordCompletion(r) {
        dirty = true
        if !baseline {
          if b.offline {
            StatEngine.advance(
              &b.state, until: min(now, r.completionDate ?? now), activity: nil, config: b.c,
              offlineFloor: floor)
          }
          b.feed(PlanImporter.size(r.title ?? "", b.c), completedAt: min(now, r.completionDate ?? now))
        }
      }
    }
    b.finishSync()
    if dirty || scheduleChanged || changedCounts || b.state.fed.count != previousFedCount { b.persist() }
    updateRows(all, now: now)
    ready = true
    message = ""
  }
  private func updateRows(_ all: [EKReminder], now: Date) {
    let cal = Calendar.current
    let today = cal.startOfDay(for: now)
    openTasks = all.filter { !$0.isCompleted }.sorted {
      (startDate($0) ?? dueDate($0) ?? .distantFuture, $0.title ?? "") < (startDate($1) ?? dueDate($1) ?? .distantFuture, $1.title ?? "")
    }
    rows = all.filter {
      if $0.isCompleted {
        return $0.completionDate.map { cal.isDate($0, inSameDayAs: today) } ?? false
      }
      return (startDate($0) ?? dueDate($0)).map { cal.startOfDay(for: $0) <= today } ?? false
    }.sorted {
      if $0.isCompleted != $1.isCompleted { return !$0.isCompleted }
      return (startDate($0) ?? dueDate($0) ?? now, $0.title ?? "") < (startDate($1) ?? dueDate($1) ?? now, $1.title ?? "")
    }
  }

  func startDate(_ reminder: EKReminder) -> Date? {
    if let saved = b.state.taskStarts?[companionID(reminder)] { return saved.date }
    // EventKit can synthesize midnight start components for a date-only reminder.
    // A midnight explicitly chosen in StudyBuddy is already in taskStarts above.
    guard let parts = reminder.startDateComponents, let hour = parts.hour,
          hour != 0 || (parts.minute ?? 0) != 0 || reminder.dueDateComponents?.hour != nil else { return nil }
    return (parts.calendar ?? Calendar(identifier: .gregorian)).date(from: parts)
  }

  @discardableResult
  func reconcileNativeStarts(_ reminders: [EKReminder]) -> Bool {
    var changed = false
    for reminder in reminders {
      let id = companionID(reminder)
      guard var schedule = b.state.taskStarts?[id] else { continue }
      let parts = reminder.startDateComponents
      let candidate = parts.flatMap { ($0.calendar ?? Calendar(identifier: .gregorian)).date(from: $0) }
      if reminder.isCompleted {
        guard !schedule.announced else { continue }
        schedule.announced = true
        schedule.queued = nil
      } else if candidate == schedule.date {
        guard schedule.nativeStartConfirmed != true else { continue }
        schedule.nativeStartConfirmed = true
      } else if schedule.nativeStartConfirmed == true {
        guard let candidate, parts?.hour != nil,
              (parts?.hour != 0 || parts?.minute != 0 || reminder.dueDateComponents?.hour != nil) else {
          b.state.taskStarts?.removeValue(forKey: id)
          changed = true
          continue
        }
        schedule = TaskStart(date: candidate, focusMinutes: schedule.focusMinutes, nativeStartConfirmed: true)
      } else { continue }
      b.state.taskStarts?[id] = schedule
      changed = true
    }
    if changed { lastStartCheck = nil }
    return changed
  }

  private func rememberStart(_ date: Date?, id: String, minutes: Int?) {
    let normalized = date.flatMap { Calendar.current.dateInterval(of: .minute, for: $0)?.start }
    lastStartCheck = nil
    if b.state.taskStarts?[id]?.date != normalized || b.state.taskStarts?[id]?.focusMinutes != minutes {
      if b.state.taskStarts == nil { b.state.taskStarts = [:] }
      let old = b.state.taskStarts?[id]
      let consumed = old?.date == normalized && old?.announced == true && old?.focusMinutes != nil
      b.state.taskStarts?[id] = normalized.map { TaskStart(date: $0, announced: consumed, focusMinutes: minutes) }
      b.persist()
    }
    objectWillChange.send()
  }

  @discardableResult
  func schedule(_ reminder: EKReminder, for date: Date?, minutes: Int? = nil) -> Bool {
    guard ready, let selected, reminder.calendar?.calendarIdentifier == selected.calendarIdentifier,
          !reminder.isCompleted else { return false }
    let previous = reminder.startDateComponents
    do {
      reminder.startDateComponents = date.map(TaskStart.components)
      try store.save(reminder, commit: true)
      rememberStart(date, id: companionID(reminder), minutes: minutes)
      updateRows(openTasks + completedTasks, now: Date())
      refresh()
      return true
    } catch {
      reminder.startDateComponents = previous
      message = "無法儲存開始時間：" + error.localizedDescription
      return false
    }
  }

  func scheduleMirror(_ item: MusePlan.Item, for date: Date?, minutes: Int? = nil) -> Bool {
    guard !ready, museItems.contains(where: { $0.id == item.id && !$0.completed }) else { return false }
    rememberStart(date, id: MusePlan.rewardKey(item.id), minutes: minutes)
    return true
  }

  func announceTaskStarts(at now: Date, includeReminderOnly: Bool = true) {
    guard let starts = b.state.taskStarts, !starts.isEmpty else { return }
    let minute = Calendar.current.dateInterval(of: .minute, for: now)
    let currentSession = b.taskCompanion.session?.taskID
    guard minute != lastStartCheck || currentSession != lastCheckedSession
            || includeReminderOnly != lastCheckIncludedReminderOnly else { return }
    lastCheckedSession = currentSession
    lastCheckIncludedReminderOnly = includeReminderOnly
    lastStartCheck = minute
    let due = starts.filter { _, start in
      guard !start.announced, start.date <= now else { return false }
      return start.focusMinutes != nil || (includeReminderOnly && start.isDue(at: now))
    }
    guard !due.isEmpty else { return }
    let tasks = ready ? openTasks.map { (companionID($0), $0.title ?? "") }
                      : museItems.filter { !$0.completed }.map { (MusePlan.rewardKey($0.id), $0.title) }
    let local = (b.state.localTodos ?? []).filter { $0.completedAt == nil }.map { ($0.key, $0.title) }
    let matches = (tasks + local).compactMap { id, title -> (id: String, title: String, start: TaskStart)? in
      guard let start = due[id] else { return nil }
      return (id, title, start)
    }.sorted { ($0.start.date, $0.id) < ($1.start.date, $1.id) }
    var notices: [String] = []
    var expired = false
    for match in matches {
      if let minutes = match.start.focusMinutes {
        if !match.start.isDue(at: now) {
          b.state.taskStarts?[match.id]?.announced = true
          b.state.taskStarts?[match.id]?.skipped = true
          b.state.taskStarts?[match.id]?.queued = nil
          expired = true
          if match.start.queued == true { notices.append("排程時段已過：" + match.title) }
          continue
        }
        if let active = b.taskCompanion.session {
          if active.taskID != match.id {
            if match.start.queued != true {
              b.state.taskStarts?[match.id]?.queued = true
              notices.append("目前正在陪讀，下一筆等待中：" + match.title)
            }
            continue
          }
          b.state.taskStarts?[match.id]?.announced = true
          b.state.taskStarts?[match.id]?.queued = nil
          notices.append("已在陪讀：" + match.title)
          continue
        }
        b.state.taskStarts?[match.id]?.queued = nil
        // Persist the schedule as consumed together with the new session checkpoint.
        b.state.taskStarts?[match.id]?.announced = true
        b.taskCompanion.begin(id: match.id, title: match.title, minutes: minutes, now: b.uptime, activity: b.activity)
        notices.append("開始陪讀 " + String(minutes) + " 分鐘：" + match.title)
      } else {
        b.state.taskStarts?[match.id]?.announced = true
        notices.append("該開始了：" + match.title)
      }
    }
    if !notices.isEmpty {
      b.bubble = notices.joined(separator: " · ")
      b.bubbleEnd = now.addingTimeInterval(b.c.bubbleDuration)
    }
    if expired || !notices.isEmpty { b.persist() }
  }

  func addLocal(_ title: String, start: Date?, minutes: Int? = nil, now: Date = Date()) {
    let item = LocalTodo(id: UUID(), title: title, created: now)
    if b.state.localTodos == nil { b.state.localTodos = [] }
    b.state.localTodos?.append(item)
    rememberStart(start, id: item.key, minutes: minutes)
    b.persist()
  }

  func localItems(in scope: TaskScope, now: Date = Date()) -> [LocalTodo] {
    let cal = Calendar.current
    func planned(_ item: LocalTodo) -> Date { b.state.taskStarts?[item.key]?.date ?? item.created }
    return (b.state.localTodos ?? []).filter {
      switch scope {
      case .today:
        if let done = $0.completedAt { return cal.isDate(done, inSameDayAs: now) }
        return cal.startOfDay(for: planned($0)) <= cal.startOfDay(for: now)
      case .completed: return $0.completedAt != nil
      case .open: return $0.completedAt == nil
      }
    }.sorted {
      if let first = $0.completedAt, let second = $1.completedAt { return first > second }
      if ($0.completedAt == nil) != ($1.completedAt == nil) { return $0.completedAt == nil }
      return (planned($0), $0.title) < (planned($1), $1.title)
    }
  }

  func scheduleLocal(_ item: LocalTodo, for date: Date?, minutes: Int? = nil) -> Bool {
    guard b.state.localTodos?.contains(where: { $0.id == item.id && $0.completedAt == nil }) == true else { return false }
    rememberStart(date, id: item.key, minutes: minutes)
    return true
  }

  func toggleLocal(_ item: LocalTodo, now: Date = Date()) {
    guard let index = b.state.localTodos?.firstIndex(where: { $0.id == item.id }) else { return }
    let completing = b.state.localTodos?[index].completedAt == nil
    b.settle(b.activity)
    b.state.localTodos?[index].completedAt = completing ? now : nil
    if completing {
      b.taskCompanion.reconcile(id: item.key, title: item.title, completed: true, now: b.uptime)
      if b.state.fed.insert(item.key).inserted { b.feed(PlanImporter.size(item.title, b.c), completedAt: now) }
    }
    b.persist()
    objectWillChange.send()
  }

  func deleteLocal(_ item: LocalTodo) {
    b.state.localTodos?.removeAll { $0.id == item.id }
    b.state.taskStarts?.removeValue(forKey: item.key)
    b.taskCompanion.discard(id: item.key)
    b.persist()
    objectWillChange.send()
  }

  func recordCompletion(_ reminder: EKReminder) -> Bool {
    let localID = reminder.calendarItemIdentifier
    if let identity = MusePlan.identity(reminder.url) {
      let first = b.state.fed.insert(MusePlan.rewardKey(identity.id)).inserted
      let newLocal = b.state.fed.insert(localID).inserted
      return first && newLocal
    }
    return b.state.fed.insert(localID).inserted
  }
  func dueDate(_ r: EKReminder) -> Date? {
    guard let parts = r.dueDateComponents else { return nil }
    var cal = Calendar.current
    if let zone = parts.timeZone { cal.timeZone = zone }
    return cal.date(from: parts)
  }
  func insert(_ titles: [String], start: Date? = nil, minutes: Int? = nil) -> Bool {
    guard ready, let selected, !titles.isEmpty else { return false }
    do {
      var scheduled: [EKReminder] = []
      for title in titles {
        let r = EKReminder(eventStore: store)
        r.calendar = selected
        r.title = title
        if let start {
          r.startDateComponents = TaskStart.components(start)
          scheduled.append(r)
        } else {
          r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        }
        try store.save(r, commit: false)
      }
      try store.commit()
      for reminder in scheduled { rememberStart(start, id: companionID(reminder), minutes: minutes) }
      refresh()
      return true
    } catch {
      store.reset()
      refresh()
      message = error.localizedDescription
      return false
    }
  }
  func delete(_ reminder: EKReminder) {
    if delete(reminder, committing: { try store.remove($0, commit: true) }) { refresh() }
  }

  @discardableResult
  func delete(_ reminder: EKReminder, committing remove: (EKReminder) throws -> Void) -> Bool {
    guard ready, let list = selected?.calendarIdentifier,
          reminder.calendar?.calendarIdentifier == list else {
      message = "清單已切換，請重新選取要刪除的待辦。"
      return false
    }
    let localID = reminder.calendarItemIdentifier
    let taskID = companionID(reminder)
    let museID = MusePlan.identity(reminder.url)?.id
    do {
      try remove(reminder)
      generation += 1
      if let museID {
        if b.state.museRemovedByList == nil { b.state.museRemovedByList = [:] }
        b.state.museRemovedByList?[list, default: []].insert(museID)
      }
      b.state.taskStarts?.removeValue(forKey: taskID)
      b.taskCompanion.discard(id: taskID)
      rows.removeAll { $0 === reminder || $0.calendarItemIdentifier == localID }
      openTasks.removeAll { $0 === reminder || $0.calendarItemIdentifier == localID }
      completedTasks.removeAll { $0 === reminder || $0.calendarItemIdentifier == localID }
      b.persist()
      return true
    } catch {
      message = "刪除失敗：" + error.localizedDescription
      return false
    }
  }

  func toggle(_ r: EKReminder) {
    guard ready, r.calendar.calendarIdentifier == selected?.calendarIdentifier else { return }
    let previous = r.isCompleted
    do {
      r.isCompleted.toggle()
      try store.save(r, commit: true)
      if r.isCompleted && recordCompletion(r) {
        b.settle(b.activity)
        b.feed(PlanImporter.size(r.title ?? "", b.c))
        b.persist()
      }
      refresh()
    } catch {
      r.isCompleted = previous
      message = error.localizedDescription
    }
  }
}
