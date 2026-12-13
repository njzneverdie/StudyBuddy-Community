import SwiftUI

struct ClassroomProfileEditor: View {
  @ObservedObject var client: ClassroomPhoneClient
  let initial: ClassroomProfile
  @State private var look: ClassroomLook
  @State private var text: String
  @Environment(\.dismiss) private var dismiss
  @FocusState private var editGoal: Bool

  init(client: ClassroomPhoneClient, initial: ClassroomProfile) {
    self.client = client
    self.initial = initial
    _look = State(initialValue: initial.look)
    _text = State(initialValue: initial.goal?.text ?? "")
  }

  static func furName(_ value: String) -> String {
    switch value {
    case "cream": return "奶油色"
    case "honey": return "蜂蜜色"
    case "cocoa": return "可可色"
    default: return value
    }
  }
  static func outfitName(_ value: String) -> String {
    switch value {
    case "natural": return "自然"
    case "scarf": return "圍巾"
    case "hoodie": return "帽T"
    case "jersey": return "球衣"
    default: return value
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("座位上的模樣") {
          HStack {
            Spacer()
            ClassroomAvatarView(look: look).frame(width: 118, height: 118)
            Spacer()
          }
          Picker("毛色", selection: $look.fur) {
            ForEach(ClassroomRules.shared.furOptions, id: \.self) { Text(Self.furName($0)).tag($0) }
          }.pickerStyle(.segmented).accessibilityLabel("毛色").accessibilityIdentifier("classroom.profile.fur")
          Picker("穿搭", selection: $look.outfit) {
            ForEach(ClassroomRules.shared.outfitOptions, id: \.self) { Text(Self.outfitName($0)).tag($0) }
          }.pickerStyle(.segmented).accessibilityLabel("穿搭").accessibilityIdentifier("classroom.profile.outfit")
        }
        Section {
          TextField("今天想完成什麼？", text: $text, axis: .vertical)
            .lineLimit(1...4).focused($editGoal).accessibilityIdentifier("classroom.goal.text")
          Text(String(text.count) + "／" + String(ClassroomRules.shared.maxGoalLength))
            .font(.caption).foregroundStyle(text.count > ClassroomRules.shared.maxGoalLength ? Color.red : .secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } header: { Text("今日目標") } footer: {
          Text("同學可以看到你的目標和完成狀態。留白即可移除，目標會在你所在地的午夜到期。")
        }
        if !client.message.isEmpty { Text(client.message).font(.caption).foregroundStyle(.secondary) }
      }
      .navigationTitle("我的座位").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("儲存") {
            let now = Date()
            let previous = initial.visible(at: now).goal
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let expired = initial.goal != nil && previous == nil && initial.goal?.text == cleaned
            if client.saveProfile(look: look, text: expired ? "" : cleaned,
                                  done: previous?.text == cleaned && previous?.done == true, at: now) {
              dismiss()
            }
          }
          .disabled(!client.canEditProfile || text.count > ClassroomRules.shared.maxGoalLength)
          .accessibilityIdentifier("classroom.profile.save")
        }
      }
    }
  }
}
