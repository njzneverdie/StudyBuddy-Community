import SwiftUI

struct RoomView: View {
  @ObservedObject var room: StudyRoom
  var body: some View {
    VStack(alignment:.leading,spacing:14) {
      Label("朋友讀書室",systemImage:"person.2.fill").font(.title2.bold())
      Text("兩台 Mac 使用相同 Wi-Fi 和 StudyBuddy。加入後，對方會看到訪客吉娃娃與你的專注狀態，也可以互送愛心。").foregroundStyle(.secondary)
      if room.invite == nil {
        Button("開一間讀書室") { room.host() }
        Divider()
        TextField("貼上朋友的邀請連結",text:$room.entry)
        Button("加入房間") { room.join() }.disabled(room.entry.isEmpty)
      } else {
        if room.hosting, let invite = room.invite {
          Button("複製邀請連結") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(invite.url.absoluteString,forType:.string)
          }
        }
        if room.connected {
          Text(String(format: "一起專注 %d:%02d", room.togetherSeconds / 60, room.togetherSeconds % 60))
            .font(.title3.bold().monospacedDigit())
          Text(room.bothStudying ? "兩人都在專注，正在累計。" : "兩人都在專注時開始累計。")
            .font(.caption).foregroundStyle(.secondary)
          Button { room.sendHeart() } label: { Label("送朋友一顆愛心",systemImage:"heart.fill") }
        }
        Button(room.hosting ? "關閉房間" : "離開房間") { room.leave() }
      }
      if !room.connected, let seconds = room.lastTogether, seconds > 0 {
        Text(String(format: "上次同房一起專注了 %d:%02d", seconds / 60, seconds % 60)).font(.caption)
      }
      if !room.message.isEmpty { Text(room.message).font(.callout) }
    }.padding(20).frame(width:380)
  }
}
