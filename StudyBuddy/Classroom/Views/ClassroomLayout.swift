import SwiftUI

struct ClassroomMetrics: Decodable {
  let seatWidth, seatHeight, seatGap, rowGap: CGFloat
  let goalTextSize, goalMaxWidth, goalInset, goalGap: CGFloat
  let sideInset, baseInset, screenMargin: CGFloat
  let bubbleTextSize, bubbleMaxWidth, bubbleInsetX, bubbleInsetY, bubbleTail: CGFloat

  static func read(from url: URL) throws -> Self {
    let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard [value.seatWidth, value.seatHeight, value.bubbleTextSize, value.bubbleMaxWidth, value.bubbleInsetX, value.bubbleInsetY, value.bubbleTail].allSatisfy({ $0.isFinite && $0 > 0 }),
          [value.seatGap, value.rowGap, value.sideInset, value.baseInset, value.screenMargin].allSatisfy({ $0.isFinite && $0 >= 0 }),
          value.bubbleMaxWidth > 2 * value.bubbleInsetX
    else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }

  static let bundled: Self? = Bundle.main.url(forResource: "classroom_appearance", withExtension: "json")
    .flatMap { try? read(from: $0) }
}

enum ClassroomLayout {
  // Keep join order within the rows. A partial final row should not strand a single desk.
  static func rows(for count: Int) -> [Range<Int>] {
    guard count > 0 else { return [] }
    let rowCount = count <= 3 ? 1 : Int(ceil(Double(count) / ceil(sqrt(Double(count)))))
    let base = count / rowCount
    let remainder = count % rowCount
    var next = 0
    return (0..<rowCount).map { index in
      let first = next
      next += base + (index < remainder ? 1 : 0)
      return first..<next
    }
  }

  static func size(count: Int, metrics m: ClassroomMetrics) -> CGSize {
    let rows = rows(for: count)
    guard let columns = rows.first?.count else { return .zero }
    let width = CGFloat(columns) * m.seatWidth + CGFloat(columns - 1) * m.seatGap + 2 * m.sideInset
    let height = CGFloat(rows.count) * m.seatHeight
      + CGFloat(rows.count - 1) * m.rowGap + 2 * m.baseInset
    return CGSize(width: width, height: height)
  }

  static func frame(size: CGSize, visible: CGRect, avoiding pet: CGRect?, margin: CGFloat) -> CGRect {
    guard visible.width > 0, visible.height > 0, size.width > 0, size.height > 0 else { return .zero }
    let safe = visible.insetBy(dx: min(margin, visible.width / 4), dy: min(margin, visible.height / 4))
    let scale = min(1, safe.width / size.width, safe.height / size.height)
    let width = floor(size.width * scale), height = floor(size.height * scale)
    let right = safe.maxX - width
    let corner = CGRect(x: right, y: safe.minY, width: width, height: height)
    guard let pet, !pet.isEmpty, pet.intersects(corner.insetBy(dx: -margin, dy: -margin)) else { return corner }
    let above = CGRect(x: right, y: pet.maxY + margin, width: width, height: height)
    if safe.contains(above) { return above }
    let beside = CGRect(x: pet.minX - margin - width, y: safe.minY, width: width, height: height)
    return safe.contains(beside) ? beside : corner
  }
}

struct ClassroomSeatPlacement: Identifiable {
  let member: ClassroomSeat
  let desk: CGRect
  let head: CGRect?
  let bubble: ClassroomBubble?
  let bubbleFrame: CGRect?
  let goal: ClassroomStudyGoal?
  let goalFrame: CGRect?
  var id: UUID { member.id }
}

@MainActor
struct ClassroomSceneLayout {
  let offlineLastSeen: Date?
  let placements: [ClassroomSeatPlacement]
  let size: CGSize
  let nextExpiry: Date?

  static func text(_ message: String, metrics: ClassroomMetrics) -> some View {
    Text(verbatim: message).font(.system(size: metrics.bubbleTextSize, weight: .medium))
      .multilineTextAlignment(.leading)
  }

  static func goalLabel(_ goal: ClassroomStudyGoal, metrics: ClassroomMetrics) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
      Image(systemName: goal.done ? "checkmark.circle.fill" : "circle")
        .foregroundStyle(goal.done ? Color(red: 0.17, green: 0.46, blue: 0.31) : Color(red: 0.42, green: 0.38, blue: 0.33))
      Text(verbatim: goal.text).lineLimit(2).multilineTextAlignment(.leading)
    }
    .font(.system(size: metrics.goalTextSize, weight: .medium))
    .foregroundStyle(Color(red: 0.20, green: 0.19, blue: 0.16))
  }

  static func offlineLabel(_ lastSeen: Date, metrics: ClassroomMetrics) -> some View {
    Text("連線中斷 · 最後更新 " + lastSeen.formatted(date: .numeric, time: .standard))
      .font(.system(size: metrics.goalTextSize, weight: .medium))
      .padding(.horizontal, metrics.bubbleInsetX).padding(.vertical, metrics.goalInset)
      .foregroundStyle(.primary).background(.regularMaterial, in: Capsule())
      .fixedSize()
  }

  init(seats: [ClassroomSeat], metrics m: ClassroomMetrics, now: Date = Date(), offlineLastSeen: Date? = nil) {
    self.offlineLastSeen = offlineLastSeen
    let rows = ClassroomLayout.rows(for: seats.count)
    guard let columns = rows.first?.count else {
      placements = []; size = .zero; nextExpiry = nil
      return
    }

    var widths = [CGFloat](repeating: m.seatWidth, count: columns)
    var rowGoals = [CGFloat](repeating: 0, count: rows.count)
    var goals: [UUID: (ClassroomStudyGoal, CGSize)] = [:]
    var rowSpeech = [CGFloat](repeating: 0, count: rows.count)
    var labels: [UUID: (ClassroomBubble, CGSize)] = [:]
    for (rowIndex, row) in rows.enumerated() {
      for (column, index) in row.enumerated() {
        let member = seats[index]
        if let goal = member.profile?.visible(at: now).goal {
          let label = Self.goalLabel(goal, metrics: m)
          let natural = NSHostingView(rootView: label.fixedSize()).fittingSize
          let width = min(m.goalMaxWidth, max(m.seatWidth, ceil(natural.width) + 2 * m.goalInset))
          let fitted = label.frame(width: width - 2 * m.goalInset, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
          let height = ceil(NSHostingView(rootView: fitted).fittingSize.height) + 2 * m.goalInset
          goals[member.id] = (goal, CGSize(width: width, height: height))
          rowGoals[rowIndex] = max(rowGoals[rowIndex], height + m.goalGap)
          widths[column] = max(widths[column], width)
        }
        guard offlineLastSeen == nil, !member.isAway, let bubble = member.bubble, bubble.expiresAt > now, !bubble.text.isEmpty else { continue }
        let shape = Self.text(bubble.text, metrics: m)
        let intrinsic = NSHostingView(rootView: shape.fixedSize()).fittingSize.width
        let textWidth = max(1, min(ceil(intrinsic), m.bubbleMaxWidth - 2 * m.bubbleInsetX))
        let constrained = shape.frame(width: textWidth, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        let height = NSHostingView(rootView: constrained).fittingSize.height
        let box = CGSize(width: textWidth + 2 * m.bubbleInsetX, height: ceil(height) + 2 * m.bubbleInsetY)
        labels[member.id] = (bubble, box)
        widths[column] = max(widths[column], box.width)
        rowSpeech[rowIndex] = max(rowSpeech[rowIndex], box.height + m.bubbleTail)
      }
    }
    let bannerSize = offlineLastSeen.map { NSHostingView(rootView: Self.offlineLabel($0, metrics: m)).fittingSize } ?? .zero
    let width = max(ceil(bannerSize.width), widths.reduce(0, +) + CGFloat(columns - 1) * m.seatGap + 2 * m.sideInset)
    var result: [ClassroomSeatPlacement] = []
    var top = m.baseInset + ceil(bannerSize.height)
    for (rowIndex, row) in rows.enumerated() {
      let rowWidth = widths.prefix(row.count).reduce(0, +) + CGFloat(row.count - 1) * m.seatGap
      var x = (width - rowWidth) / 2
      let deskY = top + rowSpeech[rowIndex]
      for (column, index) in row.enumerated() {
        let member = seats[index], slot = widths[column]
        // Desks stay at the trailing end of their column as a long bubble expands to the left.
        let desk = CGRect(x: x + slot - m.seatWidth, y: deskY, width: m.seatWidth, height: m.seatHeight)
        let head = CGRect(x: desk.minX + 0.22 * m.seatWidth, y: desk.minY + 0.07 * m.seatHeight,
                          width: 0.49 * m.seatWidth, height: 0.39 * m.seatHeight)
        let label = labels[member.id]
        let box = label.map { _, sz in
          CGRect(x: max(x, min(head.midX - sz.width / 2, x + slot - sz.width)),
                 y: deskY - m.bubbleTail - sz.height, width: sz.width, height: sz.height)
        }
        let goal = goals[member.id]
        let goalBox = goal.map { _, size in
          CGRect(x: max(x, min(desk.midX - size.width / 2, x + slot - size.width)),
                 y: desk.maxY + m.goalGap, width: size.width, height: size.height)
        }
        result.append(.init(member: member, desk: desk, head: member.isAway || offlineLastSeen != nil ? nil : head, bubble: label?.0,
                            bubbleFrame: box, goal: goal?.0, goalFrame: goalBox))
        x += slot + m.seatGap
      }
      top = deskY + m.seatHeight + rowGoals[rowIndex] + m.rowGap
    }
    placements = result
    size = CGSize(width: width, height: top - m.rowGap + m.baseInset)
    nextExpiry = (labels.values.map { $0.0.expiresAt } + goals.values.map { $0.0.expiresAt }).min()
  }

  // Scene geometry is top-left, while AppKit uses the bottom-left of the screen.
  func screenRect(for rect: CGRect, panel: CGRect) -> CGRect {
    let scale = min(panel.width / size.width, panel.height / size.height)
    let xPadding = (panel.width - size.width * scale) / 2
    let yPadding = (panel.height - size.height * scale) / 2
    return CGRect(x: panel.minX + xPadding + rect.minX * scale,
                  y: panel.maxY - yPadding - rect.maxY * scale,
                  width: rect.width * scale, height: rect.height * scale)
  }
}
