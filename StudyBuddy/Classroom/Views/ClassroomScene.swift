import AppKit
import SwiftUI

private enum ClassroomInk {
  static let wood = Color(red: 0.82, green: 0.61, blue: 0.40)
  static let edge = Color(red: 0.47, green: 0.32, blue: 0.23)
  static let label = Color(red: 0.22, green: 0.20, blue: 0.16)
  static let bookCovers = [Color(red: 0.36, green: 0.54, blue: 0.57), Color(red: 0.75, green: 0.39, blue: 0.32), Color(red: 0.50, green: 0.42, blue: 0.58), Color(red: 0.46, green: 0.55, blue: 0.36)]
}

struct ClassroomScene: View {
  let layout: ClassroomSceneLayout
  let metrics: ClassroomMetrics
  var sprite: NSImage? = ClassroomScene.buddy

  static let buddy = Bundle.main.url(forResource: "dog_1_idle", withExtension: "png").flatMap { NSImage(contentsOf: $0) }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let lastSeen = layout.offlineLastSeen {
        ClassroomSceneLayout.offlineLabel(lastSeen, metrics: metrics)
          .frame(width: layout.size.width)
          .accessibilityIdentifier("classroom.offline")
      }
      ForEach(layout.placements) { placement in
        ClassroomDesk(member: placement.member, sprite: sprite, offline: layout.offlineLastSeen != nil)
          .frame(width: placement.desk.width, height: placement.desk.height)
          .offset(x: placement.desk.minX, y: placement.desk.minY)
        if let goal = placement.goal, let frame = placement.goalFrame {
          ClassroomSceneLayout.goalLabel(goal, metrics: metrics)
            .frame(width: frame.width - 2 * metrics.goalInset, alignment: .leading)
            .frame(width: frame.width, height: frame.height)
            .background(Color(red: 1.0, green: 0.98, blue: 0.92), in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.brown.opacity(0.22), lineWidth: 0.7) }
            .offset(x: frame.minX, y: frame.minY)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: placement.member.name + (goal.done ? " 已完成：" : " 今日目標：") + goal.text))
        }
        if let bubble = placement.bubble, let frame = placement.bubbleFrame, let head = placement.head {
          let tailX = min(frame.width - metrics.bubbleTail, max(metrics.bubbleTail, head.midX - frame.minX))
          ZStack(alignment: .topLeading) {
            Path { path in
              path.move(to: CGPoint(x: tailX - metrics.bubbleTail, y: frame.height - 1))
              path.addLine(to: CGPoint(x: tailX + metrics.bubbleTail, y: frame.height - 1))
              path.addLine(to: CGPoint(x: tailX, y: frame.height + metrics.bubbleTail))
              path.closeSubpath()
            }.fill(.white)
            RoundedRectangle(cornerRadius: 9).fill(.white)
              .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.black.opacity(0.15), lineWidth: 0.7) }
            ClassroomSceneLayout.text(bubble.text, metrics: metrics).foregroundStyle(ClassroomInk.label)
              .frame(width: frame.width - 2 * metrics.bubbleInsetX, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
              .offset(x: metrics.bubbleInsetX, y: metrics.bubbleInsetY)
          }
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text(verbatim: placement.member.name + " 說：" + bubble.text))
        }
      }
    }
    .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("自習教室")
  }
}

private struct ClassroomDesk: View {
  let member: ClassroomSeat
  let sprite: NSImage?
  let offline: Bool

  private var status: String {
    if offline { return member.isAway ? "上次暫離" : "上次在座" }
    return member.isAway ? "暫離" : "在座"
  }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width, height = geometry.size.height
      ZStack(alignment: .top) {
        if !offline && !member.isAway {
          ClassroomAvatarView(look: member.profile?.look ?? ClassroomLook(),
                              sprite: sprite.map { Image(nsImage: $0) })
          .frame(width: width * 0.86, height: height * 0.81)
          .rotationEffect(.degrees(9), anchor: .bottom)
          .offset(x: -width * 0.10, y: -height * 0.19)
        }
        deskArt.frame(width: width, height: height)
        if offline || member.isAway {
          Text(status).font(.system(size: 9, weight: .medium))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .foregroundStyle(ClassroomInk.edge)
            .background(.white, in: RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(ClassroomInk.edge.opacity(0.7), lineWidth: 1) }
            .offset(y: height * 0.29)
        }
        Text(verbatim: member.name).font(.system(size: 9, weight: .semibold))
          .foregroundStyle(ClassroomInk.label).lineLimit(1).truncationMode(.tail)
          .frame(width: width * 0.72, height: height * 0.22, alignment: .center)
          .offset(y: height * 0.63)
      }.frame(width: width, height: height, alignment: .top)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: member.name + "，" + status))
    .accessibilityIdentifier("classroom.seat." + member.id.uuidString)
  }

  private var deskArt: some View {
    Canvas { context, size in
      let w = size.width, h = size.height
      func rect(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ radius: CGFloat, _ fill: Color) {
        let box = CGRect(x: x*w, y: y*h, width: dx*w, height: dy*h)
        context.fill(Path(roundedRect: box, cornerRadius: radius), with: .color(fill))
      }
      rect(0.16, 0.65, 0.047, 0.31, 1, ClassroomInk.edge)
      rect(0.79, 0.65, 0.047, 0.31, 1, ClassroomInk.edge)
      rect(0.11, 0.57, 0.78, 0.27, 2, ClassroomInk.wood)
      rect(0.07, 0.52, 0.86, 0.12, 2, ClassroomInk.edge)
      rect(0.07, 0.505, 0.86, 0.092, 2, Color(red: 0.92, green: 0.74, blue: 0.52))
      guard !offline && !member.isAway else { return }

      // The book sits at the same angle as the dog's lowered gaze.
      let index = Int(member.id.uuid.0) % ClassroomInk.bookCovers.count
      func page(_ corners: [CGPoint], color: Color) {
        var path = Path()
        path.addLines(corners.map { CGPoint(x: $0.x*w, y: $0.y*h) })
        path.closeSubpath()
        context.fill(path, with: .color(color))
      }
      page([CGPoint(x: 0.49,y: 0.47), CGPoint(x: 0.77,y: 0.47), CGPoint(x: 0.84,y: 0.55), CGPoint(x: 0.48,y: 0.55)],
           color: ClassroomInk.bookCovers[index])
      page([CGPoint(x: 0.49,y: 0.43), CGPoint(x: 0.63,y: 0.46), CGPoint(x: 0.65,y: 0.53), CGPoint(x: 0.51,y: 0.51)],
           color: Color(red: 0.92, green: 0.88, blue: 0.76))
      page([CGPoint(x: 0.63,y: 0.46), CGPoint(x: 0.76,y: 0.42), CGPoint(x: 0.81,y: 0.50), CGPoint(x: 0.65,y: 0.53)],
           color: Color(red: 1, green: 0.98, blue: 0.90))
    }.accessibilityHidden(true)
  }
}
