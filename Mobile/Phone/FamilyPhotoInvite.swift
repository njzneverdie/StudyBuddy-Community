import Foundation
import SwiftUI

struct FamilyPhotoInviteSection: View {
  var body: some View {
    Section("家人照片邀請") {
      NavigationLink {
        FamilyPhotoInviteView()
      } label: {
        Label("用邀請連結傳照片", systemImage: "photo.on.rectangle.angled")
      }
    }
  }
}

enum FamilyPhotoInvite {
  static func url(_ input: String) -> URL? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.unicodeScalars.contains(where: { $0.value < 33 || $0.value > 126 }),
          !text.contains("\\"), !text.contains("%"),
          let parts = URLComponents(string: text),
          parts.scheme?.lowercased() == "https",
          parts.user == nil, parts.password == nil,
          parts.query == nil, parts.path.isEmpty || parts.path == "/",
          let host = parts.host?.lowercased(), host.utf8.count <= 253,
          let token = parts.fragment, token.range(of: #"^[a-zA-Z0-9_-]{32,128}$"#,
                                                  options: .regularExpression) != nil else { return nil }
    let authority = text.dropFirst("https://".count).prefix { !"/?#".contains($0) }.lowercased()
    if authority != host {
      guard let port = parts.port, (1...65535).contains(port),
            authority == "\(host):\(port)" else { return nil }
    }
    let labels = host.components(separatedBy: ".")
    guard labels.count > 1, let suffix = labels.last, suffix != "local", suffix != "localhost",
          suffix.contains(where: { $0.isLetter }),
          labels.allSatisfy({ $0.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
                                       options: .regularExpression) != nil }) else { return nil }
    return parts.url
  }
}

private struct FamilyPhotoInviteView: View {
  @Environment(\.openURL) private var openURL
  @State private var input = ""
  @State private var openFailed = false

  var body: some View {
    Form {
      Section {
        SecureField("貼上家人給你的完整邀請連結", text: $input)
          .textContentType(nil)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .onChange(of: input) { _, _ in openFailed = false }
      } footer: {
        Text("在瀏覽器核對收件人、選好照片，再按傳送。家人也可以直接在訊息中點開邀請。")
      }
      Section {
        if let url = FamilyPhotoInvite.url(input), let host = url.host {
          LabeledContent("收件網站", value: host)
          Button("開啟邀請並選擇照片") {
            openURL(url) { accepted in
              if accepted { input = "" } else { openFailed = true }
            }
          }
        } else if !input.isEmpty {
          Text("請貼上完整的 HTTPS 邀請，包含 # 後面的邀請碼。")
            .foregroundStyle(.secondary)
        }
        if openFailed { Text("無法開啟邀請，請再試一次。") }
      }
    }
    .navigationTitle("家人照片邀請")
    .navigationBarTitleDisplayMode(.inline)
  }
}
