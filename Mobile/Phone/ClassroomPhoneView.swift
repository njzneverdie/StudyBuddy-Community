import SwiftUI

struct ClassroomPhoneLink: View {
  @ObservedObject var client: ClassroomPhoneClient

  var body: some View {
    Section {
      NavigationLink(value: PhoneDestination.classroom) {
        Label {
          VStack(alignment: .leading) {
            Text("多人教室")
            if let code = client.currentCode {
              Text(code + " · " + (client.joining ? "正在連線" : client.isAway ? "暫離" : "在座"))
                .font(.caption).foregroundStyle(.secondary)
            }
          }
        } icon: { Image(systemName: "person.3.fill") }
      }.accessibilityIdentifier("classroom.open")
    }
  }
}

struct ClassroomPhoneView: View {
  @ObservedObject var client: ClassroomPhoneClient
  @State private var confirmingLeave = false
  @State private var pairing = false
  @State private var editingProfile = false
  @Environment(\.scenePhase) private var phase
  private enum Field { case nickname, code }
  @FocusState private var editing: Field?

  var body: some View {
    ScrollViewReader { proxy in
      roomForm.onChange(of: visibleInvitation, initial: true) { _, invitation in
        if let invitation { proxy.scrollTo(invitation, anchor: .top) }
      }
    }
  }

  private var visibleInvitation: ClassroomPhoneClient.SwitchInvitation? {
    guard !editingProfile, !pairing, !confirmingLeave else { return nil }
    return client.switchInvitation
  }

  private var roomForm: some View {
    Form {
      if let invitation = client.switchInvitation {
        Section {
          Text("目前的教室是 " + invitation.current + "。要前往 " + invitation.invited + " 嗎？")
            .id(invitation)
          Button("留在目前教室") { client.keepCurrentRoom(invitation) }
            .accessibilityIdentifier("classroom.invitation.stay")
          Button("離開並前往新教室", role: .destructive) { client.openInvitedRoom(invitation) }
            .accessibilityIdentifier("classroom.invitation.switch")
        } header: { Text("收到另一間教室的邀請") } footer: {
          Text("離開會移除原桌。接著可確認暱稱、穿搭及讀書目標，再加入新教室。")
        }
      }
      if let code = client.currentCode {
        Section("房間 " + code) {
          if !client.joining {
            Label(client.isAway ? "暫時離開，桌子已保留" : "你在教室裡",
                  systemImage: client.isAway ? "chair" : "book.fill")
            if client.pendingChange {
              ProgressView("正在更新座位…")
            } else {
              Button { pairing = true } label: { Label("配對 Mac 留言", systemImage: "macbook") }
                .accessibilityIdentifier("classroom.pair")
              Button(client.actionTitle) { client.changePresence() }
                .accessibilityIdentifier(client.isAway ? "classroom.back" : "classroom.away")
            }
          } else if client.working {
            ProgressView("正在找教室…")
          }
          Button(client.joining ? "取消加入" : "永久離開教室", role: .destructive) {
            if client.joining { client.leave() } else { confirmingLeave = true }
          }.accessibilityIdentifier("classroom.leave")
        }
        personalSection
        if !client.seats.isEmpty {
          Section("教室座位 · " + String(client.seats.count)) {
            ForEach(client.seats) { seat in
              HStack {
                Image(systemName: seat.isAway ? "chair" : "book.fill")
                  .foregroundStyle(seat.isAway ? Color.secondary : Color.accentColor)
                VStack(alignment: .leading) {
                  Text(seat.name)
                  if seat.id == client.memberID { Text("你").font(.caption).foregroundStyle(.secondary) }
                  if let goal = seat.profile?.visible(at: Date()).goal {
                    Label(goal.text, systemImage: goal.done ? "checkmark.circle.fill" : "circle")
                      .font(.caption).foregroundStyle(goal.done ? Color.green : .secondary)
                      .accessibilityLabel((goal.done ? "已完成目標：" : "今日目標：") + goal.text)
                  }
                }
                Spacer()
                Text(seat.isAway ? "暫離" : "在座").font(.subheadline).foregroundStyle(.secondary)
              }
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("classroom.seat." + seat.id.uuidString)
            }
          }
        }
      } else if client.isAvailable {
        Section {
          TextField("座位上顯示的暱稱", text: $client.nickname)
            .focused($editing, equals: .nickname).accessibilityIdentifier("classroom.name")
          TextField(ClassroomRules.shared.hasDirectory ? "房間碼或邀請連結" : "臨時直連邀請網址", text: $client.entry)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable).focused($editing, equals: .code)
            .accessibilityIdentifier("classroom.code")
          Button("加入教室") { editing = nil; client.join() }
            .disabled(!client.canJoin).accessibilityIdentifier("classroom.join")
        } header: {
          Text("加入朋友的教室")
        } footer: {
          Text(ClassroomRules.shared.hasDirectory
               ? "請主持人在 Mac 開教室。即使在不同地點，大家也能用同一個房間碼加入。"
               : "這個版本未設定教室服務。請房主在 Mac 按「複製臨時直連邀請」，再把完整網址貼到上方。只接受你信任的朋友提供的網址。")
        }
      }
      if client.currentCode == nil && client.isAvailable { personalSection }
      if client.hasDepartures {
        Section {
          Label("正在等 Mac 收回你離開的座位；連線恢復時會自動重試。", systemImage: "clock.arrow.circlepath")
            .font(.callout)
          Button("重新連線") { client.retry() }
        }
      }
      if !client.message.isEmpty {
        Section {
          Text(client.message).font(.callout).accessibilityIdentifier("classroom.message")
          if client.currentCode != nil || !client.isAvailable {
            Button("重試") { client.retry() }.disabled(client.working)
          }
        }
      }
    }
    .navigationTitle("多人教室")
    .sheet(isPresented: $editingProfile) {
      ClassroomProfileEditor(client: client, initial: client.profile())
    }
    .sheet(isPresented: $pairing) { ClassroomPhonePairingView(client: client) }
    .onChange(of: phase) { _, phase in if phase != .active { pairing = false } }
    .onChange(of: client.currentCode) { _, _ in pairing = false }
    .confirmationDialog("永久離開這間教室？", isPresented: $confirmingLeave, titleVisibility: .visible) {
      Button("移除我的桌子並離開", role: .destructive) { client.leave() }
        .accessibilityIdentifier("classroom.confirmLeave")
      Button("取消", role: .cancel) { }
    } message: {
      Text("Mac 收到後就會移除你的桌子，其他人會依序重新排座。")
    }
  }

  private var personalSection: some View {
    let profile = client.profile()
    return Section {
      Button {
        editing = nil
        editingProfile = true
      } label: {
        HStack {
          ClassroomAvatarView(look: profile.look).frame(width: 54, height: 54)
          VStack(alignment: .leading, spacing: 3) {
            Text("編輯外觀與目標").foregroundStyle(.primary)
            Text(ClassroomProfileEditor.furName(profile.look.fur) + " · " + ClassroomProfileEditor.outfitName(profile.look.outfit))
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
      }
      .disabled(!client.canEditProfile).accessibilityIdentifier("classroom.profile.edit")
      if let goal = profile.goal {
        TimelineView(.explicit([Date(), goal.expiresAt])) { timeline in
          if timeline.date < goal.expiresAt {
            Button { client.toggleGoal() } label: {
              Label {
                VStack(alignment: .leading) {
                  Text(verbatim: goal.text).foregroundStyle(.primary)
                  Text(goal.done ? "已完成 · 點一下取消" : "進行中 · 點一下完成").font(.caption).foregroundStyle(.secondary)
                }
              } icon: { Image(systemName: goal.done ? "checkmark.circle.fill" : "circle") }
            }
            .disabled(!client.canEditProfile).accessibilityIdentifier("classroom.goal.toggle")
          }
        }
      }
    } header: { Text("我的吉娃娃與今日目標") } footer: {
      Text("同一間教室的同學可以看到你的目標和完成狀態。")
    }
  }
}

private struct ClassroomPhonePairingView: View {
  @ObservedObject var client: ClassroomPhoneClient
  @Environment(\.dismiss) private var dismiss
  @State private var code: String?
  @State private var message: String?
  @State private var refresh = UUID()

  var body: some View {
    NavigationStack {
      VStack(spacing: 20) {
        Text("在自己的 Mac 點吉娃娃，輸入這組配對碼，就能從你的座位發留言。")
          .multilineTextAlignment(.center)
        if let code {
          Text(verbatim: code)
            .font(.system(.largeTitle, design: .monospaced).weight(.bold))
            .accessibilityIdentifier("classroom.pairCode")
            .privacySensitive()
        } else if let message {
          Text(message).font(.callout).foregroundStyle(.secondary)
          Button("重新取得配對碼") { refresh = UUID() }
        } else { ProgressView("正在取得配對碼…") }
      }
      .padding()
      .navigationTitle("配對 Mac 留言").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium])
    .task(id: refresh) {
      message = nil
      code = nil
      do {
        let pairing = try await client.requestPairing()
        try Task.checkCancellation()
        code = pairing.code
        try await ContinuousClock().sleep(until: pairing.deadline)
        code = nil
        message = "配對碼已過期。"
      } catch {
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }
}
