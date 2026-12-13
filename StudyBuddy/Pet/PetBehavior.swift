import SwiftUI

final class Buddy: ObservableObject {
  @Published var x: CGFloat
  @Published var direction: CGFloat = 1
  var cursorPlay = CursorPlay()
  let sprites: SpriteLoader
  @Published var c: Config
  @Published var state: PetState
  @Published var activity: Activity = .neutral
  @Published var trusted = true
  @Published var displayPaused = false
  @Published var hobby: HobbySession?
  @Published var tasteInvitation: TasteInvitation?
  @Published var queuedHobby: HobbyAction?
  var nextHobbyAt: Date?
  var lastHobbyTick: TimeInterval?
  var hobbyStartTick: TimeInterval = 0
  var tomorrowNoteWasFocusing = false
  let stateURL: URL
  func settle(_ activity: Activity?) {
    guard !offline else { return }
    let stage = state.stage(c)
    let sick = state.sick
    StatEngine.advance(&state, until: Date(), activity: activity, config: c)
    celebrate(from: stage)
    if state.sick && !sick { say("生病") }
    persist()
  }
  let taskCompanion: TaskCompanion
  var onSaved: (() -> Void)?
  func persist() {
    do { try writeCheckpoint() } catch { NSAlert(error: error).runModal() }
  }
  func writeCheckpoint() throws {
    let checkpoint = taskCompanion.snapshot(at: uptime)
    if state.plannedSession != checkpoint { state.plannedSession = checkpoint }
    try Disk.save(state, to: stateURL)
    onSaved?()
  }
  init(_ config: Config, directory: URL = Disk.dir) throws {
    stateURL = directory.appendingPathComponent("state.json")
    let loaded: PetState
    if FileManager.default.fileExists(atPath: stateURL.path) {
      loaded = try JSONDecoder().decode(PetState.self, from: Data(contentsOf: stateURL))
    } else {
      loaded = PetState(config, now: Date())
    }
    state = loaded
    taskCompanion = TaskCompanion(saved: loaded.plannedSession)
    sprites = try SpriteLoader(config, directory: directory)
    c = config
    x = config.petSize / 2
    tasteInvitation = loaded.pendingTaste.flatMap { $0.expiresAt > Date() ? $0 : nil }
    state.pendingTaste = tasteInvitation
    state.beginBodyTracking(at: Date())
    nextVisit = Date().addingTimeInterval(config.companion.firstVisitSeconds)
    taskCompanion.makePainting = { [weak self] in
      guard let self else { return nil }
      return self.newPainting()
    }
    taskCompanion.onChange = { [weak self] in self?.persist() }
    taskCompanion.onFinish = { [weak self] session, finish in
      guard let self, session.earned > 0 else { return }
      self.deliverPainting(for: session)
      let duration = session.earned < 60 ? "不到 1 分鐘" : String(Int(session.earned / 60)) + " 分鐘"
      let text = finish == .target ? "完成陪伴目標" : "結束陪伴"
      self.record("⏱️", text + "「" + session.title + "」，共 " + duration + "。")
    }
  }
  var offline = true
  var requestSync: (() -> Void)?
  func finishSync() {
    if offline {
      StatEngine.advance(&state, until: Date(), activity: nil, config: c)
      if state.sick { say("生病") }
      offline = false
      persist()
    }
  }
  @Published var foodSize: String?
  var ateAt = Date.distantPast
  func feed(_ size: String, completedAt: Date = Date()) {
    let before = state.stage(c)
    guard let reward = c.rewards[size], reward.count == 3 else { return }
    state.food += reward[0]
    state.xp += reward[1] * (state.sick ? c.sickMultiplier : 1)
    state.mood += reward[2]
    StatEngine.clamp(&state, c)
    state.creditBodyTask(on: completedAt, config: c)
    state.tally(.task, on: completedAt, config: c)
    record("🍽️", "完成一項待辦，吃了一份 " + size + " 點心。", at: completedAt)
    mealDish = nil
    foodSize = size
    ateAt = Date()
    say("eat")
    celebrate(from: before, delayed: true)
  }
  var levelAt = Date.distantPast
  @Published var bubble = ""
  var bubbleEnd = Date.distantPast
  var nextBubble = Date.distantPast
  var angryAnnounced = false
  func say(_ key: String) {
    guard let text = c.speech[key]?.randomElement() else { return }
    bubble = text
    bubbleEnd = Date().addingTimeInterval(c.bubbleDuration)
    nextBubble = Date().addingTimeInterval(Double.random(in: c.bubbleMin...c.bubbleMax))
  }
  func notices() {
    let now = Date()
    if previewIndex != nil
      && (activeSet
        || uptime - previewStart >= Double(c.dailyLife.previewReps) * c.companion.repSeconds)
    {
      previewIndex = nil
    }
    if action == "levelup" && bubble != c.speech["levelup"]?.first && ateAt > .distantPast {
      say("levelup")
      ateAt = .distantPast
    }
    if now >= bubbleEnd && !bubble.isEmpty { bubble = "" }
    if bedtimeScene(at: now).isSleeping { return }
    if activity == .distraction && now.timeIntervalSince(changed) > c.angrySeconds
      && !angryAnnounced
    {
      angryAnnounced = true
      say("angry")
    }
    if now >= nextBubble {
      if nextBubble != .distantPast {
        say(state.label(c))
      } else {
        nextBubble = now.addingTimeInterval(Double.random(in: c.bubbleMin...c.bubbleMax))
      }
    }
  }
  func celebrate(from stage: Int, delayed: Bool = false) {
    if state.stage(c) > stage {
      levelAt = Date().addingTimeInterval(delayed ? c.eventDuration : 0)
      if !delayed { say("levelup") }
    }
  }
  @Published var focus = FocusSet()
  @Published var focusSecond = 0
  var uptime: Double { ProcessInfo.processInfo.systemUptime }
  @Published var visitorStudying: Bool?
  var visitorRect: CGRect? {
    guard visitorStudying != nil else { return nil }
    let size = c.petSize
    let center = x > c.width / 2 ? max(size / 2, x - size) : min(c.width - size / 2, x + size)
    let width = size * 0.9
    return CGRect(x: center - width / 2, y: 0, width: width, height: width)
  }
  var heartUntil = Date.distantPast
  var nextVisit = Date.distantFuture
  var wateringSince: Date?
  var gardenTarget: Double {
    max(c.petSize / 2, min(c.width - c.petSize / 2, c.width * c.companion.gardenX + c.petSize / 2))
  }
  func patHead() {
    heartUntil = Date().addingTimeInterval(c.companion.heartSeconds)
    objectWillChange.send()
  }
  // Platform sources classify locally. This boundary receives no app identifiers or window titles.
  func receiveActivity(_ next: Activity) {
    taskCompanion.update(now: uptime, activity: next)
    guard next != activity else { return }
    if let hobby {
      let manual = hobby.isPreview && (next == .idle || next == .study)
      let quiet = next == .study && c.hobbies.studyActions.contains(hobby.action)
      if next != .neutral && !manual && !quiet { cancelHobby() }
    }
    settle(activity)
    if activity == .distraction && next == .study { say("resume") }
    angryAnnounced = false
    changed = Date()
    activity = next
    wateringSince = nil
    updateFocus(studying: next == .study)
  }
  func updateFocus(studying: Bool) {
    let now = uptime
    var updated = focus
    let completed = updated.update(studying: studying, now: now, settings: c.companion)
    if updated.start != focus.start { focus = updated }
    let seconds = Int(updated.elapsed(now))
    if focusSecond != seconds { focusSecond = seconds }
    if completed {
      let exercise = c.dailyLife.exercises[(state.completedSets ?? 0) % c.dailyLife.exercises.count]
      state.tally(.workout(exercise.name), on: Date(), config: c)
      record("🏋️", "陪你專注後，完成了" + exercise.name + " " + String(c.companion.reps) + " 下。")
      state.showerDueSince = Date()
      state.completedSets = (state.completedSets ?? 0) + 1
      persist()
    }
  }
  func garden(now: Date) {
    guard taskCompanion.start == nil, hobby == nil, loungeUntil == nil, wash == nil, activity == .neutral, !state.sick, !approachingMeal,
          !bedtimeScene(at: now).isSleeping else {
      wateringSince = nil
      return
    }
    guard now >= nextVisit, abs(x - gardenTarget) <= c.arrivalDistance else { return }
    if wateringSince == nil { wateringSince = now }
    if let since = wateringSince, now.timeIntervalSince(since) >= c.companion.wateringSeconds {
      finishWatering(at: now)
      wateringSince = nil
      nextVisit = now.addingTimeInterval(c.companion.visitInterval)
      persist()
    }
  }
  @Published var tryOn: (outfit: WeekdayOutfit, until: Date)?
  @Published var loungeUntil: Date?
  var loungeJuice: Juice?
  var loungeIsPreview = false
  var nextLounge: (weekend: Date, start: Date)?
  @Published var wash: WashSession?
  var lastWashTick: Double?
  @Published var previewIndex: Int?
  var previewStart: Double = 0
  var mealDish: Int?
  var servedSymbol: String?
  var servedFromX: Double?
  var tableRect: CGRect { c.dailyLife.table(in: c.width, margin: c.margin) }
  func visibleMeal(_ date: Date) -> DailyLife.Meal? {
    guard exerciseIndex == nil, wash == nil, loungeUntil == nil, var meal = c.dailyLife.meal(at: date) else { return nil }
    if (state.basket ?? 0) > 0 { meal.dishes.append(c.journal.crop) }
    return meal
  }
  var approachingMeal = false
  private var nextBite = Date.distantPast
  private var currentMealID: String?
  private var biteNumber = 0
  var seatX: Double { max(c.petSize / 2, tableRect.minX - c.petSize * 0.35) }
  func updateMeal(now: Date) {
    guard let meal = visibleMeal(now) else {
      approachingMeal = false
      if c.dailyLife.meal(at: now) == nil { currentMealID = nil }
      return
    }
    if currentMealID != meal.id {
      currentMealID = meal.id
      nextBite = .distantPast
      biteNumber = 0
    }
    guard now >= nextBite, now.timeIntervalSince(ateAt) >= c.eventDuration,
      now.timeIntervalSince(levelAt) >= c.eventDuration
    else { return }
    approachingMeal = abs(x - seatX) > c.arrivalDistance && c.speed > 0
    if !approachingMeal {
      let pick = biteNumber == 0 && (state.basket ?? 0) > 0 ? meal.dishes.count - 1 : biteNumber % meal.dishes.count
      serve(pick, now: now)
    }
  }
  var activeSet: Bool { activity == .study && focus.rep(uptime, c.companion) != nil }
  var exerciseIndex: Int? {
    if activeSet { return (state.completedSets ?? 0) % c.dailyLife.exercises.count }
    guard let previewIndex,
      uptime - previewStart < Double(c.dailyLife.previewReps) * c.companion.repSeconds
    else { return nil }
    return previewIndex
  }
  var exerciseElapsed: Double {
    activeSet
      ? max(0, focus.elapsed(uptime) - c.companion.focusSeconds) : max(0, uptime - previewStart)
  }
  func preview(_ index: Int) {
    guard c.dailyLife.exercises.indices.contains(index), !activeSet else { return }
    previewStart = uptime
    previewIndex = index
    wateringSince = nil
  }
  func serve(_ index: Int, now: Date = Date()) {
    guard let meal = visibleMeal(now), meal.dishes.indices.contains(index),
      let day = meal.occurrence(at: now)
    else { return }
    let dish = meal.dishes[index]
    let prior =
      state.lastMeals?[meal.id]
      ?? (meal.id == "dinner" ? state.lastDinner.flatMap { meal.occurrence(at: $0) } : nil)
    let homegrown = (state.basket ?? 0) > 0 && index == meal.dishes.count - 1
    if homegrown {
      state.basket = max(0, (state.basket ?? 0) - 1)
      record(dish.symbol, meal.name + "吃了自己種的" + dish.name + "。", at: now)
    } else if prior != day { record(dish.symbol, meal.name + "選了" + dish.name + "。", at: now) }
    if homegrown || prior != day { state.tally(.dish(dish.name), on: now, config: c) }
    servedSymbol = dish.symbol
    servedFromX = tableRect.minX + (Double(index) + 0.5) * tableRect.width / Double(meal.dishes.count)
    if prior != day {
      state.food = min(c.maximum, state.food + c.dailyLife.mealSatiety)
      var meals = state.lastMeals ?? [:]
      meals[meal.id] = day
      state.lastMeals = meals
    }
    if homegrown || prior != day { persist() }
    approachingMeal = false
    currentMealID = meal.id
    nextBite = now.addingTimeInterval(c.dailyLife.biteInterval)
    biteNumber = index + 1
    mealDish = index
    foodSize = nil
    direction = tableRect.midX >= x ? 1 : -1
    ateAt = now
    bubble = dish.reaction
    bubbleEnd = now.addingTimeInterval(c.bubbleDuration)
    nextBubble = now.addingTimeInterval(c.bubbleMin)
  }
  var walkingLimit: Double {
    visibleMeal(Date()) != nil
      ? max(c.petSize / 2, tableRect.minX - c.petSize * 0.35) : c.width - c.petSize / 2
  }
  var studyTarget: Double { min(walkingLimit, c.width * c.benchX) }
  var changed = Date()
  var animationFPS: Double {
    guard activity == .idle, action == "sleep", Date() >= heartUntil else { return c.fps }
    return min(c.fps, c.idleFPS)
  }

  @Published var phoneReaction: PhoneReaction?
  var companionUsage: CompanionUsage?

  func displayedAction(at now: Date) -> String {
    let base = action
    if base == "sleep", bedtimeScene(at: now).isSleeping { return base }
    guard let face = phoneReaction?.face(at: now), face != .calm else { return base }
    switch base {
    case "idle", "walk", "sleep", "frown", "angry", "oilPainting": return face.sprite
    default: return base
    }
  }

  var action: String {
    if exerciseIndex != nil { return "workout" }
    if wash != nil { return "idle" }
    if Date().timeIntervalSince(ateAt)
      < (mealDish == nil ? c.eventDuration : c.dailyLife.eatingSeconds)
    {
      return "eat"
    }
    if loungeUntil != nil { return "lounge" }
    if approachingMeal { return "walk" }
    let age = Date().timeIntervalSince(levelAt)
    if age >= 0 && age < c.eventDuration { return "levelup" }
    if state.sick { return "sick" }
    if taskCompanion.start != nil, taskCompanion.session?.painting != nil { return "oilPainting" }
    if let hobby, activity == .neutral || activity == .study || (hobby.isPreview && activity == .idle) { return "hobby" }
    if bedtimeScene(at: Date()).isSleeping { return "sleep" }
    switch activity {
    case .idle: return "sleep"
    case .distraction: return Date().timeIntervalSince(changed) > c.angrySeconds ? "angry" : "frown"
    case .study: return abs(x - studyTarget) > c.arrivalDistance ? "walk" : "idle"
    case .neutral:
      if Date() >= nextVisit { return abs(x - gardenTarget) > c.arrivalDistance ? "walk" : "idle" }
      return Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: c.neutralCycle)
        < c.neutralWalk ? "walk" : "idle"
    }
  }
  func advance(_ dt: Double) {
    guard action == "walk" else { return }
    if approachingMeal || activity == .study || (activity == .neutral && Date() >= nextVisit) {
      let target = approachingMeal ? seatX : (activity == .study ? studyTarget : gardenTarget)
      direction = x < target ? 1 : -1
      x += direction * min(abs(target - x), c.speed * dt)
      return
    }
    let edge = c.petSize / 2
    x += direction * c.speed * dt
    if x >= walkingLimit {
      x = walkingLimit
      direction = -1
    }
    if x <= edge {
      x = edge
      direction = 1
    }
  }
}
