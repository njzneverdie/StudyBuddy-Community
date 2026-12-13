import Foundation
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

@MainActor func check() throws {
  let out = URL(fileURLWithPath: CommandLine.arguments[1])
  let mine = UUID(), room = ClassroomAddress(input: ClassroomCode.make())!, now = Date()
  var selfSeat = ClassroomSeat(id: mine, name: "你", isAway: false)
  selfSeat.profile = .init(look: .init(fur: "honey", outfit: "jersey"))
  let buddy = ClassroomSeat(id: UUID(), name: "栗子", isAway: false, profile: .init(look: .init(fur: "cocoa", outfit: "hoodie")))
  let away = ClassroomSeat(id: UUID(), name: "小米", isAway: true)
  let another = ClassroomSeat(id: UUID(), name: "阿豆", isAway: false, profile: .init(look: .init(fur: "cream", outfit: "scarf")))
  ClassroomWidgetStore.update(address: room, memberID: mine, seats: [selfSeat,buddy,away,another], at: now)
  let record = ClassroomWidgetStore.room!
  precondition(record.roster.studyingPeers(excluding: mine) == 2)
  let sample = ClassroomWidgetEntry.local(at: now)
  precondition(sample.status == .recent && sample.roster?.desks.map(\.isAway) == [false,false,true,false])
  let stale = ClassroomWidgetEntry.local(at: now.addingTimeInterval(Double(ClassroomRules.shared.awayAfterSeconds) + 1))
  precondition(stale.status == .stale)
  let offline = ClassroomWidgetEntry.local(at: now, offline: true)
  precondition(offline.status == .offline)
  func draw(_ entry: ClassroomWidgetEntry, _ small: Bool, _ name: String) throws {
    let view = ClassroomWidgetContent(entry: entry, small: small)
      .padding(14).frame(width: small ? 164 : 350,height: 164)
      .background(ClassroomWidgetInk.paper, in: RoundedRectangle(cornerRadius: 23))
    let renderer = ImageRenderer(content: view)
    let scale = 3
    let width = small ? 164 : 350
    guard let ctx = CGContext(data: nil, width: width * scale, height: 164 * scale, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
    ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    renderer.render(rasterizationScale: CGFloat(scale)) { _, draw in draw(ctx) }
    let url = out.appendingPathComponent(name + ".png")
    guard let image = ctx.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
  }
  try draw(sample, true, "small"); try draw(sample, false, "medium"); try draw(offline, true, "offline")
  let later = now.addingTimeInterval(2)
  let empty = ClassroomWidgetRoster(generation: record.roster.generation, desks: [], updatedAt: later)
  ClassroomWidgetStore.saveObservation(empty)
  precondition(ClassroomWidgetEntry.local(at: later).roster?.desks.isEmpty == true)
  try draw(.local(at: later), false, "empty")
  let closed = ClassroomWidgetRoster(generation: empty.generation, desks: [],
                                     updatedAt: later.addingTimeInterval(1), closed: true)
  ClassroomWidgetStore.saveObservation(closed)
  precondition(ClassroomWidgetEntry.local().status == .closed)
  ClassroomWidgetStore.clear()
  precondition(ClassroomWidgetEntry.local().status == .idle)
  ClassroomWidgetStore.update(address: room, memberID: mine, seats: [selfSeat], at: now)
  ClassroomWidgetStore.saveObservation(closed)
  precondition(ClassroomWidgetStore.room!.roster.generation != record.roster.generation &&
               ClassroomWidgetEntry.local(at: now).roster!.desks.count == 1)
  let home = ClassroomWidgetRoute(ClassroomWidgetStore.deepLink)
  precondition(home != nil && home?.code == nil)
  precondition(ClassroomWidgetRoute(URL(string: "studybuddy-pocket://classroom?code=" + room.code)!)?.code == room.code)
  precondition(ClassroomWidgetRoute(URL(string: "studybuddy-pocket://example?code=" + room.code)!) == nil)
  precondition(ClassroomWidgetRoute(URL(string: "studybuddy-pocket://classroom?code=bad")!) == nil)
  ClassroomWidgetStore.clear()
  print("PASS two reading peers excluding self and away, looks, stored observation, freshness, offline, empty classroom, room closed, leave/rejoin generation, valid and invalid deep links, small and medium previews")
}
Task { @MainActor in
  do { try check(); exit(0) } catch { print(error); exit(1) }
}
RunLoop.main.run()
