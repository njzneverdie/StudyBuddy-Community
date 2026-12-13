import AppKit
import SwiftUI

struct ClassroomView: View {
  @ObservedObject var host: ClassroomHost
  @ObservedObject var internet: ClassroomInternet
  @ObservedObject var display: ClassroomDisplay
  @State private var confirmingClose = false
  @State private var copied: String?
  @State private var closeError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let code = host.code {
        Label("我的教室", systemImage: "book.closed.fill").font(.title2.bold())
        if let origin = internet.origin {
          Label("教室已上線", systemImage: "globe").foregroundStyle(.secondary)
          Text("朋友在自己的手機輸入這組房間碼就能入座。在另一台 Mac 輸入相同的碼，就能看到大家的書桌。")
            .font(.callout).foregroundStyle(.secondary)
          Text(verbatim: code).font(.title.monospaced().weight(.semibold))
            .textSelection(.enabled).accessibilityIdentifier("classroom.hostCode")
          HStack {
            copyButton("複製房間碼", value: code)
            copyButton("複製手機邀請連結", value: ClassroomRules.shared.directoryURL.absoluteString + "/#" + code)
          }
          if ClassroomAddress.invitation(code: code, origin: origin) != nil {
            copyButton("複製臨時直連邀請", value: origin.absoluteString + "/#" + code)
            Text("僅分享給認識的朋友。重新連線後，直連網址可能會改變。")
              .font(.caption).foregroundStyle(.secondary)
          }
        } else if host.port == nil, host.errorMessage != nil {
          Button("重試開啟教室") { host.open() }
        } else if internet.isStarting || host.port == nil {
          HStack {
            ProgressView().controlSize(.small)
            Text("正在連接網際網路，準備房間碼…").foregroundStyle(.secondary)
          }
        } else if let port = host.port, let secret = host.directorySecret {
          Button("重試連線") { internet.start(port: port, secret: secret, resumable: true) }
            .disabled(internet.isCoolingDown)
        }
        if let message = internet.message { Text(message).font(.callout).foregroundStyle(.secondary) }
        Divider()
        roster(host.seats)
        Text("退出 StudyBuddy 會保留房間碼和桌位，下次開啟時會恢復。").font(.caption).foregroundStyle(.secondary)
        Button("關閉整間教室", role: .destructive) {
          if host.seats.isEmpty { closeHost() } else { confirmingClose = true }
        }
      } else if display.code != nil {
        Label("朋友的教室", systemImage: "display").font(.title2.bold())
        Text("這台 Mac 顯示教室的座位，成員從手機入座。").foregroundStyle(.secondary)
        if let lastSeen = display.roster.offlineLastSeen {
          Text("最後更新 " + lastSeen.formatted(date: .numeric, time: .standard)).font(.callout)
        }
        roster(display.seats, offline: display.roster.offlineLastSeen != nil)
        if let message = display.message { Text(message).font(.callout).foregroundStyle(.secondary) }
        Button("離開這個顯示畫面") { display.leave() }
      } else {
        Label("多人教室", systemImage: "person.3.fill").font(.title2.bold())
        Text(ClassroomRules.shared.hasDirectory
             ? "各自在家也能一起自習。從 Mac 開教室，把房間碼給朋友，大家用手機入座後，書桌會出現在桌面右下角。"
             : "這個版本未設定教室服務。你可以貼上朋友提供的臨時直連邀請，或依安裝指南設定服務並重新建置，啟用開房和房間碼。")
          .foregroundStyle(.secondary)
        Button {
          copied = nil
          host.open()
        } label: { Label("開一間教室", systemImage: "plus") }
          .disabled(display.connecting || !ClassroomRules.shared.hasDirectory)
          .accessibilityIdentifier("classroom.open")
        Divider().padding(.vertical, 2)
        Text("在這台 Mac 顯示朋友的教室").font(.headline)
        HStack {
          TextField(ClassroomRules.shared.hasDirectory ? "輸入房間碼或貼上邀請連結" : "貼上臨時直連邀請網址", text: $display.entry)
            .textFieldStyle(.roundedBorder).disabled(display.connecting)
            .onSubmit { if canJoin { display.join() } }
          if display.connecting {
            Button("取消") { display.leave() }
          } else {
            Button("加入顯示", action: display.join).disabled(!canJoin)
              .accessibilityIdentifier("classroom.joinDisplay")
          }
        }
        if let message = display.message { Text(message).font(.callout).foregroundStyle(.secondary) }
      }
      if let closeError { Text(closeError).font(.callout) }
      if let message = host.errorMessage { Text(message).font(.callout).foregroundStyle(.secondary) }
    }
    .padding(18)
    .frame(minWidth: 390, idealWidth: 410, maxWidth: .infinity, alignment: .leading)
    .alert("關閉整間教室？", isPresented: $confirmingClose) {
      Button("取消", role: .cancel) {}
      Button("關閉教室", role: .destructive, action: closeHost)
    } message: { Text("所有成員的座位都會移除，原房間碼也會失效。") }
    .onChange(of: host.code) { _, _ in copied = nil }
  }

  private var canJoin: Bool {
    !display.connecting && ClassroomAddress(input: display.entry)?.isReachableByConfiguration == true
  }

  private func closeHost() {
    guard let secret = host.directorySecret else { return }
    do {
      try internet.prepareToClose(secret: secret)
    } catch {
      closeError = "無法儲存關閉教室的要求：" + error.localizedDescription
      return
    }
    closeError = nil
    guard host.close() else { return }
    internet.finishClose(secret: secret)
    copied = nil
  }

  private func copyButton(_ title: String, value: String) -> some View {
    Button {
      NSPasteboard.general.clearContents()
      if NSPasteboard.general.setString(value, forType: .string) { copied = value }
    } label: {
      Label(title, systemImage: copied == value ? "checkmark" : "doc.on.doc")
    }
  }

  @ViewBuilder private func roster(_ members: [ClassroomSeat], offline: Bool = false) -> some View {
    if members.isEmpty {
      Text(offline ? "上次更新時沒有同學入座。" : "等待第一位同學入座…").foregroundStyle(.secondary)
    } else {
      Text("座位（" + String(members.count) + "）").font(.headline)
      if !offline { Text("點桌面上自己的吉娃娃，可以留言給全班。").font(.caption).foregroundStyle(.secondary) }
      ScrollView {
        VStack(alignment: .leading, spacing: 5) {
          ForEach(members) { member in
            HStack {
              if offline || member.isAway {
                Image(systemName: "chair").frame(width: 32, height: 32)
              } else {
                ClassroomAvatarView(look: member.profile?.look ?? .init()).frame(width: 32, height: 32)
              }
              VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: member.name).lineLimit(1)
                if let goal = member.profile?.visible(at: Date()).goal {
                  Label {
                    Text(verbatim: goal.text).fixedSize(horizontal: false, vertical: true)
                  } icon: { Image(systemName: goal.done ? "checkmark.circle.fill" : "circle") }
                  .font(.callout).foregroundStyle(goal.done ? Color.green : .secondary)
                  .accessibilityLabel((goal.done ? "已完成：" : "今日目標：") + goal.text)
                }
              }
              Spacer()
              Text(offline ? (member.isAway ? "上次暫離" : "上次在座") : (member.isAway ? "暫離 · 保留座位" : "在座")).foregroundStyle(.secondary)
            }
          }
        }.frame(maxWidth: .infinity)
      }
      .frame(height: min(CGFloat(members.count) * 56 + 12, 176))
    }
  }
}
