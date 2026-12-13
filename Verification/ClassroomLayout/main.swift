import AppKit
import SwiftUI

@MainActor func verify(root: URL, output: URL?) throws {
  let metrics = try ClassroomMetrics.read(from: root.appendingPathComponent("StudyBuddy/Classroom/Views/classroom_appearance.json"))
  let spriteURL = root.appendingPathComponent("StudyBuddy/Resources/Chihuahua/dog_1_idle.png")
  guard let sprite = NSImage(contentsOf: spriteURL) else { throw CocoaError(.fileNoSuchFile) }
  let expected = [[1], [2], [3], [2,2], [3,2], [3,3], [3,2,2], [3,3,2], [3,3,3], [4,3,3], [4,4,3], [4,4,4]]
  precondition(ClassroomLayout.rows(for: 0).isEmpty)
  for (index, sizes) in expected.enumerated() {
    let count = index + 1
    let rows = ClassroomLayout.rows(for: count)
    precondition(rows.map(\.count) == sizes)
    precondition(rows.flatMap(Array.init) == Array(0..<count))
    let size = ClassroomLayout.size(count: count, metrics: metrics)
    let screens = [CGRect(x: -1120,y: 80,width: 1120,height: 690),
                   CGRect(x: 0,y: 74,width: 1730,height: 900),
                   CGRect(x: 1900,y: 31,width: 240,height: 170)]
    for screen in screens {
      let rect = ClassroomLayout.frame(size: size, visible: screen, avoiding: nil, margin: metrics.screenMargin)
      precondition(screen.contains(rect))
      let pet = CGRect(x: screen.maxX-120, y: screen.minY, width: 118, height: 95)
      let placed = ClassroomLayout.frame(size: size, visible: screen, avoiding: pet, margin: metrics.screenMargin)
      precondition(screen.contains(placed))
      if screen.height > 300 { precondition(!placed.intersects(pet)) }
    }
  }

  let names = ["奶茶", "Mina", "阿福", "Pip"]
  let seats = names.enumerated().map { index, name in
    ClassroomSeat(id: UUID(uuidString: String(format: "%02x000000-0000-4000-8000-000000000000", index))!, name: name, isAway: false)
  }

  func pixels(_ seats: [ClassroomSeat], name: String, image: NSImage?) throws -> Data {
    let layout = ClassroomSceneLayout(seats: seats, metrics: metrics)
    let renderer = ImageRenderer(content: ClassroomScene(layout: layout, metrics: metrics, sprite: image))
    renderer.scale = 3
    guard let cg = renderer.cgImage else { throw CocoaError(.coderInvalidValue) }
    let size = layout.size
    precondition(cg.width == Int(size.width*3) && cg.height == Int(size.height*3))
    let bitmap = NSBitmapImageRep(cgImage: cg)
    // A room must not paint a wall, header or floor over other apps.
    for (x, y) in [(0, 0), (0, cg.height-1), (cg.width-1, 0), (cg.width-1, cg.height-1)] {
      precondition(bitmap.colorAt(x: x, y: y)?.alphaComponent == 0)
    }
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      throw CocoaError(.coderInvalidValue)
    }
    if let output { try data.write(to: output.appendingPathComponent(name + ".png")) }
    return data
  }
  if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
  _ = try pixels(Array(seats.prefix(2)), name: "two-seats", image: sprite)
  _ = try pixels(Array(seats.prefix(3)), name: "three-seats", image: sprite)
  let full = try pixels(seats, name: "four-seats", image: sprite)
  var away = seats
  away[1].isAway = true
  precondition(away.map(\.id) == seats.map(\.id))
  let emptyChair = try pixels(away, name: "four-seats-away", image: sprite)
  let fallback = try pixels(seats, name: "placeholder", image: nil)
  precondition(emptyChair != full && fallback != full)
  let now = Date()
  let long = String(repeating: "馬可夫鏈一起加油📖", count: 7) + "🐕‍🦺"
  let expiry = now.addingTimeInterval(60)
  var styled = seats
  let styles = [("cream", "natural"), ("honey", "scarf"), ("cocoa", "hoodie"), ("cream", "jersey")]
  for index in styled.indices {
    styled[index].profile = ClassroomProfile(look: ClassroomLook(fur: styles[index].0, outfit: styles[index].1),
      goal: ClassroomStudyGoal(text: ["複習第三章", "完成閱讀筆記", "一起算兩題📖", "讀完半導體製程的講義，整理兩種蝕刻方式的差異，並把課後習題寫進今天的筆記"][index],
                               done: index == 1, expiresAt: expiry))
  }
  let visibleGoals = ClassroomSceneLayout(seats: styled, metrics: metrics, now: now)
  precondition(visibleGoals.placements.map { $0.goal?.done } == [false, true, false, false])
  precondition(visibleGoals.nextExpiry == expiry)
  for placement in visibleGoals.placements {
    guard let card = placement.goalFrame else { preconditionFailure("Missing desk goal") }
    precondition(card.minY >= placement.desk.maxY)
    precondition(!visibleGoals.placements.contains { $0.desk.intersects(card) })
  }
  let afterMidnight = ClassroomSceneLayout(seats: styled, metrics: metrics, now: expiry)
  precondition(afterMidnight.placements.allSatisfy { $0.goal == nil } && afterMidnight.nextExpiry == nil)
  _ = try pixels(styled, name: "four-personal-desks", image: sprite)
  var example = styled
  example[3].profile?.goal?.text = "整理兩題錯題"
  _ = try pixels(example, name: "classroom-goals", image: sprite)
  var colorTests = Set<Data>()
  for look in styles {
    var seat = seats[0]
    seat.profile = ClassroomProfile(look: .init(fur: look.0, outfit: look.1))
    colorTests.insert(try pixels([seat], name: "look-" + look.0 + "-" + look.1, image: sprite))
  }
  precondition(colorTests.count == styles.count)
  var speakers = seats
  speakers[0].bubble = ClassroomBubble(id: UUID(), text: "下一題一起算嗎？📖", expiresAt: expiry)
  speakers[1].bubble = ClassroomBubble(id: UUID(), text: "好！", expiresAt: expiry.addingTimeInterval(5))
  speakers[2].bubble = ClassroomBubble(id: UUID(), text: long, expiresAt: expiry)
  speakers[3].isAway = true
  speakers[3].bubble = speakers[1].bubble
  let conversation = ClassroomSceneLayout(seats: speakers, metrics: metrics, now: now)
  precondition(conversation.nextExpiry == expiry)
  let bounds = CGRect(origin: .zero, size: conversation.size)
  let targets = conversation.placements.compactMap(\.head)
  let labels = conversation.placements.compactMap(\.bubbleFrame)
  precondition(targets.count == 3 && labels.count == 3)
  for (idx, placement) in conversation.placements.enumerated() {
    precondition(bounds.contains(placement.desk))
    if let head = placement.head {
      precondition(placement.desk.contains(head) && head.maxY < placement.desk.midY)
      let screen = CGRect(x: -620,y: 400,width: conversation.size.width,height: conversation.size.height)
      let actual = conversation.screenRect(for: head, panel: screen)
      precondition(actual.minX == screen.minX + head.minX)
      precondition(abs(actual.maxY - (screen.maxY - head.minY)) < 0.0001)
      let pointerAtDesk = CGPoint(x: placement.desk.midX, y: placement.desk.maxY - 5)
      precondition(!targets.contains(where: { $0.contains(pointerAtDesk) }))
    }
    guard let box = placement.bubbleFrame else { precondition(idx == 3); continue }
    precondition(bounds.contains(box) && box.maxY <= placement.desk.minY)
    precondition(!conversation.placements.contains { $0.desk.intersects(box) })
    precondition(!labels.contains(where: { $0 != box && $0.intersects(box) }))
  }
  let expired = ClassroomSceneLayout(seats: speakers, metrics: metrics, now: expiry.addingTimeInterval(6))
  precondition(expired.nextExpiry == nil && expired.placements.allSatisfy { $0.bubble == nil })
  precondition(expired.size == ClassroomLayout.size(count: speakers.count, metrics: metrics))
  var remoteClicks = 0
  let button = ClassroomHeadButton(frame: CGRect(x: 0, y: 0, width: 32, height: 24))
  button.onClick = { remoteClicks += 1 }
  precondition(button.acceptsFirstMouse(for: nil) && !button.acceptsFirstResponder)
  button.performClick(nil)
  precondition(remoteClicks == 1)
  _ = try pixels(Array(speakers.prefix(2)), name: "two-speakers", image: sprite)
  _ = try pixels(speakers, name: "four-seats-with-messages", image: sprite)
  print("PASS click-through outside present heads, button action, multiple CJK and emoji bubbles, correct placement, expiration, and away state")
  print("PASS seat order and geometry for 1–12, screen bounds and pet avoidance, native and asset-free artwork, four seats with a retained empty desk")
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let output = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) }
try MainActor.assumeIsolated { try verify(root: root, output: output) }
