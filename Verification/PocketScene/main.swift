import Foundation
import CoreBluetooth
import SwiftUI
import UIKit

@MainActor func checkScenes() throws {
  typealias Scene = CompanionSnapshot.Scene
  let output = URL(fileURLWithPath: CommandLine.arguments[1])
  let scriptDate = Date(timeIntervalSinceReferenceDate: 818_400_000)
  func frame(_ action: Scene.Action, at date: Date, duration: Double = 60, sprite: String = "idle") -> Scene.Frame {
    Scene.Frame(startsAt: date, endsAt: date.addingTimeInterval(duration), action: action, sprite: sprite)
  }
  func snapshot(_ frames: [Scene.Frame]) -> CompanionSnapshot {
    CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: frames[0].startsAt,
                      values: .init(stage: 3, sets: 8, harvest: 2, food: 89, mood: 90, thinness: 0.36,
                                    sick: false, scene: .init(frames: frames)))
  }
  func entry(_ s: CompanionSnapshot, _ date: Date, _ face: FocusFace = .calm) -> PocketEntry {
    PocketEntry(date: date, pet: s, threshold: nil, watching: false, face: face)
  }
  @MainActor func save<V: View>(_ view: V, _ name: String) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 3
    guard let data = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: output.appendingPathComponent(name + ".png"))
  }
  @MainActor func card(_ value: PocketEntry, wide: Bool) -> some View {
    PocketWidgetContent(entry: value, wide: wide).padding(12)
      .frame(width: wide ? 340 : 160, height: 160)
      .background(Color(red: 0.90, green: 0.94, blue: 0.86), in: RoundedRectangle(cornerRadius: 22))
  }
  let first = frame(.shower, at: scriptDate)
  let second = frame(.brush, at: first.endsAt)
  let s = try snapshot([first,second]).checked()
  let reaction = PhoneReaction(at: scriptDate, angrySeconds: 180, tiredSeconds: 60)
  try PhoneStore.put(JSONEncoder().encode(reaction), for: "exitReaction")
  defer { try? PhoneStore.put(nil, for: "exitReaction") }
  let timeline = PocketProvider().entries(at: scriptDate, snapshot: s)
  precondition(timeline.map(\.date) == [scriptDate, first.endsAt, second.endsAt, reaction.softens, reaction.ends])
  precondition(timeline.map { $0.scene.action } == [.shower,.brush,.angry,.frown,nil])
  precondition(PocketProvider().nextRefresh(after: scriptDate,snapshot:s) == first.endsAt)
  precondition(PocketProvider().nextRefresh(after: second.endsAt,snapshot:s) > second.endsAt)
  precondition(timeline[0].scene.face == .angry && timeline[0].scene.sprite == "idle")
  precondition(timeline.last?.scene.label == "等候 Mac 更新")
  precondition(CompanionScene(snapshot: nil, date: scriptDate, face: .calm).label == "尚未連結桌寵")
  let raw = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
  let actual = raw.isEmpty ? s : try JSONDecoder().decode(CompanionSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath: raw))).checked()
  guard let bath = actual.values.scene?.frames.first(where: { $0.action == .shower }) else { fatalError("Mac snapshot lacks a shower") }
  let sample = entry(actual, bath.startsAt.addingTimeInterval(min(0.5, bath.endsAt.timeIntervalSince(bath.startsAt)/2)), .angry)
  precondition(sample.scene.action == .shower && entry(actual,bath.endsAt).scene.action != .shower)
  if !raw.isEmpty {
    let after = entry(actual,bath.endsAt.addingTimeInterval(0.1)).scene
    precondition(after.action == .washFace)
    print("Production Mac shower bytes render as a bath, then transition to the Mac's washFace frame.")
  }
  try save(HStack(spacing: 12) { card(sample,wide: false); card(sample,wide: true) }.padding(12), "Widget-洗澡")
  var quotaPet = actual
  let sampled = sample.date
  let firstReset = sampled.addingTimeInterval(3600), secondReset = sampled.addingTimeInterval(86400)
  quotaPet.values.usage = .init(chatGPT: [.init(title: "5 小時", usedPercent: 88.2, resetsAt: firstReset),
                                         .init(title: "每週", usedPercent: 37, resetsAt: secondReset)],
                                claude: [.init(title: "5 小時", usedPercent: 94, resetsAt: firstReset),
                                         .init(title: "每週", usedPercent: 100, resetsAt: secondReset)],
                                chatGPTCheckedAt: sampled, claudeCheckedAt: sampled)
  let quotaDates = PocketProvider().entries(at: sampled, snapshot: quotaPet).map(\.date)
  let staleAt = sampled.addingTimeInterval(PocketUsageTimeline.freshness)
  precondition([staleAt, firstReset, secondReset].allSatisfy(quotaDates.contains))
  let current = entry(quotaPet, sampled), stale = entry(quotaPet, staleAt), expired = entry(quotaPet, firstReset)
  var partial = quotaPet
  partial.values.usage?.claude = []
  partial.values.usage?.claudeCheckedAt = nil
  precondition(expired.pet?.usage?.window(for: .chatGPT, at: firstReset)?.title == "每週")
  precondition(expired.pet?.usage?.window(for: .claudeFiveHour, at: firstReset)?.isCurrent(at: firstReset) == false)
  try save(VStack(spacing: 6) {
    ForEach(Array([current, stale, expired, entry(partial, sampled)].enumerated()), id: \.offset) { _, value in
      HStack { card(value, wide: false); card(value, wide: true) }
    }
  }.padding(8), "用量-測試樣本")
  var bake = frame(.hobby, at: sampled.addingTimeInterval(-120), duration: 60)
  bake.hobby = .baking; bake.hobbyStartedAt = bake.startsAt; bake.hobbyDuration = 60; bake.hobbyItem = "🥐"
  quotaPet.values.lastBake = .completed(title: "測試烤可頌", observed: bake, at: bake.endsAt, stage: 2, thinness: 0.2, sick: false)
  precondition(quotaPet.values.lastBake != nil)
  let liveBake = entry(quotaPet, sampled)
  var replayBake = liveBake
  replayBake.replayDate = bake.startsAt.addingTimeInterval(12)
  @MainActor func smallest(_ value: PocketEntry) -> some View {
    PocketWidgetContent(entry: value, wide: false).padding(16).frame(width: 138, height: 138)
      .background(Color(red: 0.90, green: 0.94, blue: 0.86), in: RoundedRectangle(cornerRadius: 20))
  }
  try save(VStack(spacing: 6) {
    HStack { smallest(liveBake); card(liveBake, wide: true) }
    HStack { smallest(replayBake); card(replayBake, wide: true) }
  }.padding(8), "用量與烘焙-測試樣本")
  print("PASS widget quota reset and freshness timelines, narrow and medium cards, offline values and missing provider")
  var exercises = Set<Data>()
  for move in ["fly","bench","curl","press","lateral","row","squat","triceps"] {
    var workout = frame(.workout, at: scriptDate, duration: 20, sprite: "workout")
    workout.exercise = move
    workout.setStartedAt = scriptDate; workout.repSeconds = 2; workout.totalReps = 10
    let data = snapshot([workout])
    let t = scriptDate.addingTimeInterval(4.5)
    let view = entry(data, t).scene
    precondition(view.action == .workout && view.exercisePhase == 2.25 && workout.repetition(at: t) == 3)
    let changes = CompanionScene.transitions(after: scriptDate,snapshot: data,reaction: nil)
    precondition(changes.count == 11 && changes[1] == scriptDate.addingTimeInterval(2))
    let art = ImageRenderer(content: CompanionSceneView(scene:view).frame(width:154,height:112))
    exercises.insert(art.uiImage!.pngData()!)
  }
  precondition(exercises.count == 8)
  let actions: [Scene.Action] = [.shower,.brush,.washFace,.workout,.eat,.watering,.study,.lounge,.sleep,.sick,.levelup,.walk]
  let rows = actions.map { action -> PocketEntry in
    let sprite = ["eat","sleep","sick","levelup","walk","workout"].contains(action.rawValue) ? action.rawValue : "idle"
    var f = frame(action, at: scriptDate, sprite: sprite)
    if action == .workout { f.exercise = "bench"; f.outfit = "jersey"; f.fabric = "627AC5"; f.trim = "E4F3FA" }
    if action == .eat { f.meal = "晚餐"; f.dishes = ["🍲","🍗","🥦","🍚"] }
    if action == .study || action == .walk {
      f.outfit = "duffle"; f.fabric = "C2865E"; f.trim = "513628"; f.pin = "heart.fill"; f.pinColor = "D84162"
    }
    if action == .walk { f.holiday = "🎄"; f.snow = true }
    if action == .watering { f.plant = "🌱"; f.visitorStudying = true }
    if action == .lounge { f.juice = "🍊"; f.juiceColor = "FFAA43" }
    return entry(snapshot([f]),scriptDate.addingTimeInterval(2.125))
  }
  try save(VStack(spacing: 8) {
    ForEach(0..<3) { r in HStack(spacing:8) { ForEach(0..<4) { c in card(rows[r*4+c],wide:false) } } }
  }.padding(12), "Widget-生活場景")
  if CommandLine.arguments.count > 3, !CommandLine.arguments[3].isEmpty {
    let mac = try JSONDecoder().decode(CompanionSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath:CommandLine.arguments[3]))).checked()
    guard let frame = mac.values.scene?.frames.first(where: { $0.action == .hobby && $0.hobby == .pottery }) else { fatalError("Missing Mac pottery scene") }
    let time = frame.startsAt.addingTimeInterval(min(0.5,frame.endsAt.timeIntervalSince(frame.startsAt)/2))
    let current = entry(mac,time,.angry)
    precondition(current.scene.label == "拉陶胚" && entry(mac,frame.endsAt).scene.action != .hobby)
    try save(HStack(spacing:12) { card(current,wide:false); card(current,wide:true) }.padding(12), "Widget-Mac陶藝")
    print("Real Mac pottery snapshot displayed the pottery wheel with the original outfit and expired.")
  }
  let items = ["🍳","🧁","🌷","🌿","🍎","🖼️","🏺","🎶","🕊️"]
  var hobbyEntries: [PocketEntry] = []
  for (index, hobby) in HobbyAction.allCases.enumerated() {
    var f = frame(.hobby, at: scriptDate)
    f.hobby = hobby; f.hobbyStartedAt = scriptDate; f.hobbyDuration = 60; f.hobbyItem = items[index]
    f.outfit = "apron"; f.fabric = "CC9166"; f.trim = "624036"; f.pin = "heart.fill"; f.pinColor = "EF6C74"
    let sample = try snapshot([f]).checked()
    let first = entry(sample,scriptDate.addingTimeInterval(22.5),.angry)
    let second = entry(sample,scriptDate.addingTimeInterval(27),.angry)
    precondition(first.scene.action == .hobby && first.scene.frame?.hobby == hobby)
    precondition(entry(sample,f.endsAt).scene.label == "等候 Mac 更新")
    let render1 = ImageRenderer(content: CompanionSceneView(scene:first.scene).frame(width:160,height:108))
    let render2 = ImageRenderer(content: CompanionSceneView(scene:second.scene).frame(width:160,height:108))
    precondition(render1.uiImage!.pngData() != render2.uiImage!.pngData(), hobby.rawValue)
    hobbyEntries.append(first)
  }
  try save(VStack(spacing:8) {
    ForEach(0..<3) { r in HStack(spacing:8) { ForEach(0..<3) { c in card(hobbyEntries[r*3+c],wide:false) } } }
  }.padding(12), "Widget-九種興趣")
  if ProcessInfo.processInfo.environment["STUDYBUDDY_HOBBY_FRAMES"] == "1" {
    for n in 0..<12 {
      let at = scriptDate.addingTimeInterval(20 + Double(n) * 0.75)
      let entries = [0, 3, 5, 7].map { entry(hobbyEntries[$0].pet!, at) }
      try save(HStack(spacing:6) { ForEach(entries.indices, id: \.self) { i in card(entries[i],wide:false) } }
        .padding(5), String(format:"hobby-frame-%02d",n))
    }
  }
  print("Nine hobby scenes show distinct work poses across time, preserve the foreground task, and expire.")
  print("Widget small and medium, shower expiry, competing reactions, eight exercise drawings and rep timelines passed.")
}


@MainActor func checkLastBake() async throws {
  let config = PhoneRules.shared
  precondition(config.group == "local.studybuddy.isolated.sceneproof")
  let output = URL(fileURLWithPath: CommandLine.arguments[1])
  let previousDay = Date().addingTimeInterval(-86400)
  let fixtureDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
  let file = fixtureDirectory.appendingPathComponent("last-bake.json")
  let old = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: previousDay,
                              values: .init(stage: 1,sets: 0,harvest: 0,food: 65,mood: 66))
  try JSONEncoder().encode(old).write(to: file, options: .atomic)
  try await PhoneStore.selectFile(file)
  defer {
    try? PhoneStore.selectUSB(false)
    try? PhoneStore.endBakeReplay(wide:false)
    try? PhoneStore.endBakeReplay(wide:true)
    try? PhoneStore.put(nil, for:"sceneLink")
  }
  let now = Date()
  let bakedAt = now.addingTimeInterval(-300)
  var baking = CompanionSnapshot.Scene.Frame(startsAt: bakedAt, endsAt: bakedAt.addingTimeInterval(34),
                                            action:.hobby, sprite:"idle")
  baking.hobby = .baking; baking.hobbyStartedAt = bakedAt; baking.hobbyDuration = 34
  baking.hobbyItem = "🥐"; baking.outfit = "apron"; baking.fabric = "B45D5D"; baking.trim = "61452C"
  var bath = CompanionSnapshot.Scene.Frame(startsAt: now, endsAt: now.addingTimeInterval(240), action:.shower, sprite:"idle")
  bath.plant = "🌱"
  var later = CompanionSnapshot(format: CompanionSnapshot.identifier,updatedAt:now,
                                values:.init(stage:4,sets:8,harvest:2,food:70,mood:80,thinness:0.35,
                                             sick:false,scene:.init(frames:[bath])))
  // No during-bake snapshot ever reaches PhoneStore.
  later.values.lastBake = .completed(title:"測試可頌", observed:baking, at:baking.endsAt,
                                     stage:2,thinness:0.10,sick:false)
  precondition(later.values.lastBake != nil)
  let realPath = CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : ""
  let delivered = realPath.isEmpty ? try JSONEncoder().encode(later.checked()) : try Data(contentsOf:URL(fileURLWithPath:realPath))
  var previousVersion = try JSONDecoder().decode(CompanionSnapshot.self, from: delivered).checked()
  previousVersion.values.lastBake = nil
  try JSONEncoder().encode(previousVersion).write(to:file, options:.atomic)
  let downlevel = await PhoneStore.latestSnapshot()
  precondition(downlevel == previousVersion)
  try delivered.write(to:file,options:.atomic)
  guard let received = await PhoneStore.latestSnapshot(), let memory = received.values.lastBake else {
    fatalError("Post-bake snapshot did not provide a memory")
  }
  precondition(received.values.scene?.frame(at: now)?.hobby != .baking)
  precondition(PocketProvider().entries(at:now,snapshot:received)[0].replayDate == nil)
  let intent = ShowPocketBakeIntent(bakeID:memory.widgetID,wide:false)
  _ = try await intent.perform()
  guard let state = PhoneStore.bakeReplay(wide:false) else { fatalError("Replay intent did not store a selection") }
  let provider = PocketProvider()
  let entries = provider.entries(at:state.startedAt,snapshot:received)
  let first = entries[0]
  precondition(provider.entries(at:Date(),snapshot:received,wide:true)[0].replayDate == nil)
  _ = try await ShowPocketBakeIntent(bakeID:memory.widgetID,wide:true).perform()
  let mediumReplay = provider.entries(at:Date(),snapshot:received,wide:true)[0]
  precondition(mediumReplay.replayScene?.frame?.hobby == .baking)
  precondition(state.bakeID == memory.widgetID && first.replayScene?.action == .hobby &&
               first.replayScene?.frame?.hobby == .baking && first.replayScene?.frame?.hobbyItem == memory.frame.hobbyItem)
  precondition(first.replayScene?.snapshot?.values.stage == (memory.stage ?? received.values.stage))
  precondition(first.replayScene?.snapshot?.values.thinness == (memory.thinness ?? received.values.thinness))
  precondition(first.replayScene?.frame?.tasteTitle == nil && first.replayScene?.frame?.tasteUntil == nil)
  precondition(first.scene.frame == received.values.scene?.frame(at:state.startedAt))
  precondition(entries.contains { $0.date == state.endsAt && $0.replayDate == nil })
  precondition(provider.entries(at:state.endsAt,snapshot:received)[0].replayDate == nil)
  precondition(PhoneStore.snapshot == received)
  if realPath.isEmpty { precondition(first.scene.action == .shower) }

  let live = PocketEntry(date:first.date,pet:received,threshold:nil,watching:false)
  @MainActor func card(_ entry: PocketEntry,_ wide: Bool) -> some View {
    PocketWidgetContent(entry:entry,wide:wide).padding(12)
      .frame(width:wide ? 340 : 160,height:160)
      .background(Color(red:0.90,green:0.94,blue:0.86),in:RoundedRectangle(cornerRadius:22))
  }
  let sample = VStack(alignment:.leading,spacing:8) {
    HStack(spacing:8) { card(live,false); card(live,true) }
    HStack(spacing:8) { card(first,false); card(mediumReplay,true) }
  }.padding(10)
  let renderer = ImageRenderer(content:sample); renderer.scale = 3
  guard let png = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
  let name = realPath.isEmpty ? "回看操作-測試樣本.png" : "上次烘焙-實際快照操作.png"
  try png.write(to:output.appendingPathComponent(name),options:.atomic)

  let automatic = entries.first { $0.date == state.endsAt }!
  @MainActor func compact(_ e: PocketEntry) -> some View {
    PocketWidgetContent(entry:e,wide:false).padding(16).frame(width:138,height:138)
      .background(Color(red:0.90,green:0.94,blue:0.86),in:RoundedRectangle(cornerRadius:20))
  }
  let smallest = HStack(spacing: 6) {
    VStack { Text("近況"); compact(live) }
    VStack { Text("按下回看"); compact(first) }
    VStack { Text("自動返回"); compact(automatic) }
  }.font(.caption).padding(10).foregroundStyle(.black).background(Color(white:0.98))
  let compactRenderer = ImageRenderer(content: smallest); compactRenderer.scale = 3
  let compactName = realPath.isEmpty ? "最小小工具-測試樣本.png" : "最小小工具-可頌三個狀態.png"
  try compactRenderer.uiImage!.pngData()!.write(to:output.appendingPathComponent(compactName))

  _ = try await ReturnPocketToLiveIntent(wide:false).perform()
  precondition(PhoneStore.bakeReplay(wide:false) == nil && provider.entries(at:Date(),snapshot:received)[0].replayDate == nil)
  precondition(provider.entries(at:Date(),snapshot:received,wide:true)[0].replayDate != nil)
  _ = try await ReturnPocketToLiveIntent(wide:true).perform()
  precondition(provider.entries(at:Date(),snapshot:received,wide:true)[0].replayDate == nil)
  _ = try await ShowPocketBakeIntent(bakeID:"expired-button",wide:false).perform()
  precondition(PhoneStore.bakeReplay(wide:false) == nil)
  _ = try await intent.perform()
  try JSONEncoder().encode(previousVersion).write(to:file, options:.atomic)
  let retained = await PhoneStore.latestSnapshot()
  precondition(retained == received)
  try JSONEncoder().encode(old).write(to:file, options:.atomic)
  let afterLateWrite = await PhoneStore.latestSnapshot()
  precondition(afterLateWrite == received)
  let tombstone = try JSONSerialization.data(withJSONObject:[
    "format": "StudyBuddy.snapshot.unlinked.v1", "updatedAt":received.updatedAt.timeIntervalSinceReferenceDate
  ])
  try tombstone.write(to:file, options:.atomic)
  let unlinked = await PhoneStore.latestSnapshot()
  precondition(unlinked == nil)
  try delivered.write(to:file, options:.atomic)
  let resurrected = await PhoneStore.latestSnapshot()
  precondition(resurrected == nil)
  try PhoneStore.selectUSB(false)
  precondition(PhoneStore.bakeReplay(wide:false) == nil && PhoneStore.snapshot == nil)
  print("Last-bake intent, automatic return, manual return, unlink, stale buttons, same-time upgrade, tombstone precedence and missed-bake delivery passed.")
}

@MainActor func checkNearby() async throws {
  let config = PhoneRules.shared
  precondition(config.group == "local.studybuddy.isolated.sceneproof" && config.snapshotFilename == "StudyBuddy.sceneproof.nearby.json")
  let usb = URL.libraryDirectory.appendingPathComponent(config.snapshotFilename)
  try FileManager.default.createDirectory(at: usb.deletingLastPathComponent(), withIntermediateDirectories: true)
  precondition(!FileManager.default.fileExists(atPath: usb.path))
  defer {
    UserDefaults.standard.removeObject(forKey: "nearbySceneEnabled")
    try? PhoneStore.selectUSB(false)
    try? PhoneStore.put(nil, for: "sceneLink")
    try? FileManager.default.removeItem(at: usb)
  }
  try PhoneStore.selectUSB(true)
  precondition(PhoneStore.nearbySelection == nil)
  UserDefaults.standard.set(true, forKey: "nearbySceneEnabled")
  let selected = PhoneStore.nearbySelection!
  let now = Date()
  let frame = CompanionSnapshot.Scene.Frame(startsAt: now, endsAt: now.addingTimeInterval(120), action: .idle, sprite: "idle")
  var pet = CompanionSnapshot(format: CompanionSnapshot.identifier, updatedAt: now, values: .init(stage: 2, sets: 3, harvest: 1, food: 80, mood: 75, scene: .init(frames: [frame])))
  let first = try PhoneStore.receiveNearby(pet, selection: selected, at: now)
  precondition(first && PhoneStore.snapshot == pet)
  let duplicate = try PhoneStore.receiveNearby(pet, selection: selected, at: now)
  precondition(!duplicate)
  try JSONEncoder().encode(pet).write(to: usb)
  pet.updatedAt = now.addingTimeInterval(1)
  pet.values.scene!.frames[0].startsAt = pet.updatedAt
  pet.values.scene!.frames[0].endsAt = pet.updatedAt.addingTimeInterval(120)
  let heartbeat = try PhoneStore.receiveNearby(pet, selection: selected, at: pet.updatedAt)
  precondition(!heartbeat && PhoneStore.snapshot == pet)
  let winner = await PhoneStore.latestSnapshot()
  precondition(winner == pet)
  pet.updatedAt = now.addingTimeInterval(2)
  pet.values.scene!.frames[0].action = .hobby
  pet.values.scene!.frames[0].hobby = .baking
  let baking = try PhoneStore.receiveNearby(pet, selection: selected, at: pet.updatedAt)
  precondition(baking && PhoneStore.snapshot == pet)
  let change: (TimeInterval, Bool) throws -> Void = { time, shouldReload in
    pet.updatedAt = now.addingTimeInterval(time)
    let requested = try PhoneStore.receiveNearby(pet, selection: selected, at: pet.updatedAt)
    precondition(requested == shouldReload && PhoneStore.snapshot == pet)
  }
  pet.values.scene!.frames[0].studyMinutes = 231
  pet.values.scene!.frames[0].startsAt = now.addingTimeInterval(3)
  try change(3, false)
  pet.values.scene!.frames[0].endsAt = now.addingTimeInterval(125)
  try change(4, true)
  // Visual posture changes independently of the rounded vitality number.
  pet.values.thinness = 0.101
  try change(5, true)
  pet.values.thinness = 0.103
  try change(6, true)
  var brush = frame, wash = frame
  brush.action = .brush; brush.startsAt = now; brush.endsAt = now.addingTimeInterval(20)
  wash.action = .washFace; wash.startsAt = brush.endsAt; wash.endsAt = now.addingTimeInterval(35)
  pet.values.scene = .init(frames:[brush, wash])
  try change(7, true)
  brush.endsAt = now.addingTimeInterval(25); wash.startsAt = brush.endsAt
  pet.values.scene = .init(frames:[brush, wash])
  try change(8, true)
  // The original timeline already schedules the transition. Resending its current step needs no reload.
  pet.values.scene = .init(frames:[wash])
  try change(27, false)
  var study = frame
  let interval = TimeInterval(config.widgetRefreshMinutes) * 60
  study.action = .study
  study.endsAt = now.addingTimeInterval(120 + interval)
  study.studyMinutes = 231
  pet.values.scene = .init(frames:[study])
  pet.values.week = .init(startsOn:"2026-12-07", minutes:400, tasks:2, sets:3, harvests:1)
  try change(28, true)
  pet.values.scene!.frames[0].studyMinutes = 232
  pet.values.week!.minutes = 401
  try change(88, false)
  pet.values.week!.sets += 1
  try change(89, false)
  try change(28 + interval, true)
  pet.values.scene!.frames[0].action = .workout
  try change(29 + interval, true)
  let tombstone = try JSONSerialization.data(withJSONObject:[
    "format": "StudyBuddy.snapshot.unlinked.v1", "updatedAt": pet.updatedAt.timeIntervalSinceReferenceDate
  ])
  try tombstone.write(to:usb, options:.atomic)
  let afterRevoke = await PhoneStore.latestSnapshot()
  precondition(afterRevoke == nil)
  let replay = try PhoneStore.receiveNearby(pet, selection: selected, at: pet.updatedAt)
  precondition(!replay && PhoneStore.snapshot == nil)
  try JSONEncoder().encode(pet).write(to: usb)
  try await PhoneStore.selectFile(usb)
  let fromWrongSource = try PhoneStore.receiveNearby(pet, selection: selected)
  precondition(PhoneStore.nearbySelection == nil && !fromWrongSource)
  try PhoneStore.selectUSB(false)
  let afterUnlink = try PhoneStore.receiveNearby(pet, selection: selected)
  precondition(!afterUnlink && PhoneStore.snapshot == nil)
  try PhoneStore.selectUSB(true)
  let newSelection = PhoneStore.nearbySelection!
  let trusted = UUID()
  precondition(NearbySceneCentral.reconnectDelay(for: trusted, remembered: trusted, rejectedUntil: nil, at: now) == config.nearbyRetrySeconds)
  precondition(NearbySceneCentral.reconnectDelay(for: UUID(), remembered: trusted, rejectedUntil: nil, at: now) == nil)
  precondition(NearbySceneCentral.reconnectDelay(for: trusted, remembered: trusted, rejectedUntil: now.addingTimeInterval(config.nearbyUnverifiedRetrySeconds), at: now) == config.nearbyUnverifiedRetrySeconds)

  precondition(NearbySceneCentral.canReplaceDisconnected(knownID: trusted, knownState: .disconnected,
                                                               reportedID: trusted, reportedState: .disconnected))
  for state in [CBPeripheralState.connecting, .connected, .disconnecting] {
    precondition(!NearbySceneCentral.canReplaceDisconnected(knownID: trusted, knownState: state,
                                                            reportedID: trusted, reportedState: .disconnected))
    precondition(!NearbySceneCentral.canReplaceDisconnected(knownID: trusted, knownState: .disconnected,
                                                            reportedID: trusted, reportedState: state))
  }
  precondition(!NearbySceneCentral.canReplaceDisconnected(knownID: trusted, knownState: .disconnected,
                                                          reportedID: UUID(), reportedState: .disconnected))
  // Continuous overlapping leases reproduce the original 400-second steady-walk case;
  // the first timeline expires during the run. Model the full configured refresh interval as well.
  var walk = frame
  walk.action = .walk; walk.sprite = "walk"; walk.renewable = true
  var last = pet
  last.values.scene = .init(frames: [walk])
  var requests = 0
  let sample = 60
  for elapsed in stride(from: 0, through: Int(interval) + sample, by: sample) {
    let date = now.addingTimeInterval(TimeInterval(elapsed))
    walk.startsAt = date; walk.endsAt = date.addingTimeInterval(2 * TimeInterval(sample))
    last.updatedAt = date; last.revision = Int64(elapsed + 1)
    last.values.scene = .init(frames: [walk])
    if try PhoneStore.receiveNearby(last, selection: newSelection, at: date) { requests += 1 }
    precondition(requests == (TimeInterval(elapsed) < interval ? 1 : 2))
    precondition(PhoneStore.snapshot == last)
  }
  let disconnectedAt = walk.endsAt
  let offline = PocketProvider().entries(at: walk.startsAt, snapshot: last).first { $0.date == disconnectedAt }
  precondition(offline?.scene.label == "上次看到・散步" && offline?.scene.isLastObservation == true)
  let historicalDeadline = PocketEntry.observationExpires(walk)
  precondition(PocketProvider().entries(at: walk.startsAt, snapshot: last).last?.date == historicalDeadline)
  precondition(PocketProvider().entries(at: historicalDeadline, snapshot: last).first?.scene.label == "等候 Mac 更新")
  // Exercise the originally installed entries with no second timeline from WidgetKit.
  // New cache writes and .after requests cannot mutate these entries.
  let provider = PocketProvider()
  var initialWalk = walk; initialWalk.startsAt = now; initialWalk.endsAt = now.addingTimeInterval(120)
  var initial = last; initial.updatedAt = now; initial.values.scene = .init(frames: [initialWalk])
  for wide in [false, true] {
    let installed = provider.entries(at: now, snapshot: initial, wide: wide)
    func presented(_ offset: TimeInterval) -> CompanionScene {
      installed.last { $0.date <= now.addingTimeInterval(offset) }!.scene
    }
    precondition(presented(0).label == "散步" && presented(119).label == "散步")
    precondition(presented(120).label == "上次看到・散步" && presented(400).isLastObservation)
    precondition(presented(interval).label == "上次看到・散步")
    precondition(presented(120 + interval).label == "等候 Mac 更新" && presented(121 + interval).action == nil)
    precondition(provider.nextRefresh(after: now, snapshot: initial) == now.addingTimeInterval(interval))
    let reread = provider.entries(at: now.addingTimeInterval(400), snapshot: initial, wide: wide)
    precondition(reread.last?.date == installed.last?.date, "rereading offline bytes cannot renew historical status")
    var oil = initial
    oil.values.scene!.frames[0].action = .hobby; oil.values.scene!.frames[0].hobby = .painting
    let historicalOil = provider.entries(at: now, snapshot: oil, wide: wide)
      .last { $0.date <= now.addingTimeInterval(400) }!.scene
    precondition(historicalOil.isLastObservation && historicalOil.label == "上次看到・畫油畫")
  }
  print("Installed small and medium timelines without a second provider call: live to 120s, last observation to 1920s, then waiting; same cap after rereading offline bytes.")
  let oldPacket = last
  walk.startsAt = disconnectedAt.addingTimeInterval(1); walk.endsAt = walk.startsAt.addingTimeInterval(120)
  last.updatedAt = walk.startsAt; last.revision! += 1; last.values.scene = .init(frames: [walk])
  let resumed = try PhoneStore.receiveNearby(last, selection: newSelection, at: walk.startsAt)
  precondition(resumed, "Returning after a real gap repaints even when the posture matches")
  let wallTime = last.updatedAt.addingTimeInterval(-60)
  var bake = walk
  bake.startsAt = wallTime; bake.endsAt = wallTime.addingTimeInterval(90)
  bake.renewable = nil; bake.action = .hobby; bake.sprite = "idle"; bake.hobby = .baking
  last.updatedAt = wallTime; last.revision! += 1; last.values.scene = .init(frames: [bake])
  let changedAfterRollback = try PhoneStore.receiveNearby(last, selection: newSelection, at: wallTime)
  precondition(changedAfterRollback && PhoneStore.snapshot == last)
  let staleNearby = try PhoneStore.receiveNearby(oldPacket, selection: newSelection, at: wallTime)
  try JSONEncoder().encode(oldPacket).write(to: usb)
  let staleUSB = await PhoneStore.latestSnapshot()
  precondition(!staleNearby && staleUSB == last)
  var legacyPacket = oldPacket
  legacyPacket.revision = nil; legacyPacket.updatedAt = last.updatedAt.addingTimeInterval(180)
  let legacyDelivery = try PhoneStore.receiveNearby(legacyPacket, selection: newSelection)
  precondition(!legacyDelivery && PhoneStore.snapshot == last)
  let removal = try JSONSerialization.data(withJSONObject: ["format":"StudyBuddy.snapshot.unlinked.v1",
    "updatedAt":wallTime.timeIntervalSinceReferenceDate, "revision": last.revision! + 1])
  try removal.write(to: usb)
  let revoked = await PhoneStore.latestSnapshot()
  let afterRemoval = try PhoneStore.receiveNearby(last, selection: newSelection)
  precondition(revoked == nil && !afterRemoval && PhoneStore.snapshot == nil)
  print("Stable walking: one request in 400 seconds, periodic renewal, offline expiry, real reconnection, immediate baking, rollback, stale BLE/USB/legacy packets, ordered revocation and remembered-peer retry passed.")
  if CommandLine.arguments.count > 7, !CommandLine.arguments[7].isEmpty {
    try PhoneStore.selectUSB(true)
    let selection = PhoneStore.nearbySelection!
    let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[7]))
    let exports = try JSONDecoder().decode([CompanionSnapshot].self, from: bytes)
    precondition(exports.count > 2)
    for (index, export) in exports.enumerated() {
      let requested = try PhoneStore.receiveNearby(export, selection: selection, at: export.updatedAt)
      let preview = PocketProvider().entries(at: export.updatedAt, snapshot: PhoneStore.snapshot).first!
      let painting = index == exports.count - 1
      precondition(requested == (index == 0 || painting))
      precondition(preview.scene.label == (painting ? "畫油畫" : "散步"))
    }
    print("Real Mac walking bytes for 400 seconds needed one reload; the first oil-painting packet immediately changed the widget.")
  }
  if CommandLine.arguments.count > 6, !CommandLine.arguments[5].isEmpty, !CommandLine.arguments[6].isEmpty {
    try PhoneStore.selectUSB(true)
    guard let fresh = PhoneStore.nearbySelection else { fatalError("Missing test enrollment") }
    for (index, path) in CommandLine.arguments[5...6].enumerated() {
      let bytes = try Data(contentsOf: URL(fileURLWithPath:path))
      let actual = try JSONDecoder().decode(CompanionSnapshot.self, from: bytes).checked()
      precondition(actual.values.scene?.frame(at:actual.updatedAt)?.hobby == .baking)
      let requested = try PhoneStore.receiveNearby(actual, selection:fresh, at:actual.updatedAt)
      precondition(requested == (index == 0) && PhoneStore.snapshot == actual)
    }
    print("Two real snapshots of the same bake produced exactly one reload.")
  }
  print("Nearby scene reload, heartbeat deduplication, stale USB, equal-time tombstone, explicit file and unlink passed.")
}
if CommandLine.arguments.dropFirst(2).first == "--quota-freshness" {
  try checkQuotaFreshness()
} else {
  try checkScenes()
  try await checkLastBake()
  try await checkNearby()
  try checkQuotaFreshness()
}
