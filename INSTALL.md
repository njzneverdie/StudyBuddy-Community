# 安裝 StudyBuddy

## Homebrew · 用自己的 Mac 編譯

適合已安裝 [Homebrew](https://brew.sh/) 和完整 Xcode 的使用者。需要 macOS 14 以上，建議安裝與 macOS 相容的最新版 Xcode 和 Command Line Tools。先開啟 Xcode 完成首次設定。只裝 Command Line Tools 不足以建置這個專案。

**實測範圍**　Apple Silicon、macOS 27.2.1、Xcode 與 Command Line Tools 27.2、Homebrew 7.0.19。這台 Mac 在 Gatekeeper 開啟時，首次啟動本機編譯版無須按「強制打開」。Intel 和其他系統版本尚未實測。此結果不適用於預先編譯的 ZIP。首次開啟可能會詢問「提醒事項」完整存取權，不使用此功能可以拒絕。

1. 若另一份 StudyBuddy 正在執行，請從腳印選單結束它。不同版本可能共用資料，建議先備份 `~/Library/Application Support/StudyBuddy`。
2. 先查看 [StudyBuddy 的 Homebrew 配方](Formula/studybuddy.rb)。這是專案自行維護的第三方來源。確認信任後，打開「終端機」依序執行下列指令。第二行只授權這一個配方。舊版 Homebrew 若不認得 `trust`，請先執行 `brew update`。

```sh
brew tap njzneverdie/studybuddy https://github.com/njzneverdie/StudyBuddy-Community.git
brew trust --formula njzneverdie/studybuddy/studybuddy
brew install njzneverdie/studybuddy/studybuddy
studybuddy
```

3. Homebrew 會下載指定版本的原始碼、核對 SHA-256，再由本機 Xcode 編譯及簽署。第一次請等待建置完成。看到選單列腳印和桌面吉娃娃，就代表已開啟。之後只需輸入 `studybuddy`。
4. 偏好雙擊啟動的話，執行下列指令在 Finder 顯示 App，再把它拖入 Dock。App 位於 Homebrew 目錄，不會覆蓋「應用程式」內既有的版本。

```sh
open -R "$(brew --prefix studybuddy)/StudyBuddy.app"
```

### 更新與移除

**更新**　先從腳印選單離開。執行 `brew update`，檢查新版配方後再執行 `brew upgrade njzneverdie/studybuddy/studybuddy`。更新會在本機重新簽署 App。若原先可用的功能失效，請在「系統設定 → 隱私權與安全性」檢查提醒事項、輔助使用或藍牙權限，僅重新授權需要的項目。

**移除 USB 接收器（選用）**　如果另外安裝過 USB 狀態接收器，它會獨立保留在 `~/Library/Application Support/StudyBuddy/USBReceiver`。若不再使用，先在 App 中停用附近藍牙與 USB 分享，結束 StudyBuddy，再於移除 App **之前**執行下列指令。這會撤銷接收器的附近配對並移除其背景服務。若其他版本仍在使用同一接收器，請跳過這一步。獨立的照片收件器請依[使用指南](使用指南.md)另行停用。

```sh
/usr/bin/python3 "$(brew --prefix studybuddy)/StudyBuddy.app/Contents/Resources/USBRelay/install.py" uninstall
```

**移除 Homebrew 版**　結束 StudyBuddy 後依序執行下列指令。這會保留個人資料。

```sh
brew uninstall njzneverdie/studybuddy/studybuddy
brew untap njzneverdie/studybuddy
```

### 遇到問題

- **Command Line Tools are too outdated** — 到「系統設定 → 一般 → 軟體更新」更新 Command Line Tools，之後再執行安裝指令。此項為開發工具更新，與 App 放行無關。
- **找不到 Xcode** — 在 Xcode → Settings → Locations → Command Line Tools 選擇完整 Xcode，確認 `xcodebuild -version` 可顯示版本。
- **出現安全警告** — 請停止並核對開啟路徑，確認沒有開到先前下載的 ZIP 版本。不要關閉 Gatekeeper。輔助使用、提醒事項及藍牙等功能仍可能各自要求授權。

## ZIP · 不需要 Xcode

1. 到 [Releases](https://github.com/njzneverdie/StudyBuddy-Community/releases/latest) 的 **Assets** 下載同版本的 macOS universal ZIP 與同名的 .sha256。Apple Silicon 和 Intel 共用同一包。Source code 是原始碼。
2. 在「終端機」執行下列指令。若 Safari 已自動解壓縮，請先保留原始 ZIP 再驗證。若結果不是 OK，請停止安裝。

```sh
cd ~/Downloads
shasum -a 256 -c StudyBuddy-2.24.0-macOS-universal.zip.sha256
```

3. 若已使用其他版本，請先結束它並備份 `~/Library/Application Support/StudyBuddy`。解開 ZIP，把 StudyBuddy.app 拖進「應用程式」，雙擊開啟。
4. 此版本採本機 ad hoc 簽署，未經 Apple 公證。雜湊能比對檔案，無法證明發行者身分。若 macOS 無法驗證開發者，請先確認來源可信，再到「系統設定 → 隱私權與安全性」查看是否提供「強制打開」。若系統警告含惡意軟體或已損毀，請停止。也可選擇自行建置。
5. 選單列出現腳印後，點右下角的吉娃娃，新增一筆測試任務，選時長並開始陪讀。用垃圾桶刪除測試項目。若不需要外部同步，可先略過相關權限。

**自行建置** — 用 Xcode 開啟 StudyBuddy.xcodeproj，選 StudyBuddy、My Mac，在 Signing & Capabilities 選 Sign to Run Locally，按 ⌘R。若找不到主視窗，請看選單列的腳印。

## iPhone

此版本提供原始碼，沒有可直接安裝的 IPA。需要 iOS 17 以上、支援該手機系統的 Xcode 和 Apple 帳號。只用 Mac 可略過。

1. 以資料線連接自己的 iPhone，解鎖並信任 Mac。依系統提示開啟開發者模式。
2. 在 Xcode 登入 Apple 帳號。開啟專案，選 **StudyBuddyPocketPersonal** scheme 和自己的 iPhone。
3. 在 **StudyBuddyPocketPersonal** 和 **PocketWidgetPersonal** 兩個 target 的 Signing & Capabilities 開啟 Automatically manage signing，選同一個 Personal Team。若識別碼已被使用，改用自己的唯一前綴，Widget ID 保留主程式 ID 加 .widget，兩者的 STUDYBUDDY_SHARED_KEYCHAIN 必須一致。使用 USB 功能時也要同步調整 Mobile/USB/config.json 的兩個 ID 及相關接收器設定，重新建置 Mac 端。
4. 按 ⌘R，先開啟一次手機 App。長按主畫面，加入 StudyBuddy「吉娃娃的近況」。
5. 最簡單的連線方式是從 Mac「腳印 → iPhone 小工具 → 選擇狀態檔位置」存到私人 iCloud Drive，在 iPhone 選取同一份檔案。確認最後同步時間。Widget 可能延遲，請勿用短暫動作判定同步失敗。

免費簽署可能需要定期重新建置。Screen Time 完整版另需相關權限。USB 照片功能需要 iOS 26 以上，請先看[分享風險](SECURITY.md)。

<a id="classroom"></a>
## 跨網路教室

發行包未設定共用目錄。收到可信房主提供的「臨時直連邀請」時，可在支援直連的加入欄貼上完整 HTTPS 邀請。通道重新連線後請向房主索取新連結。

要自行開房並使用八碼加入，請由維護者設定以下項目。

1. 從完整專案進入 ClassroomDirectory，執行 `npm ci`、`npm test`、`npm run build`。在自己的 Netlify 站台以 ClassroomDirectory 為 base，依 netlify.toml 使用 public 及 functions，啟用 Blobs。部署前確認服務的用量限制和費用。
2. 將 StudyBuddy/Classroom/classroom.json 的 directoryURL 改成自己的小寫 HTTPS 網址，例如 `https://rooms.example.org`，不含結尾斜線、連接埠或路徑。所有使用房間碼的裝置須用相同設定重新建置。
3. 房主 Mac 安裝 cloudflared（可用 `brew install cloudflared`），開啟「腳印 → 多人自習教室 → 開一間教室」。讓 Mac 保持清醒並連網，只把代碼交給受邀者。
4. 用另一台裝置加入、暫離、再離開，確認座位保留再消失。測完關閉教室。別在公開 issue 貼邀請或畫面中的房間碼。

## 停用

先關閉教室、撤銷照片邀請、停用同步與已安裝的背景接收器，再從腳印選單結束 App。移除 App 不會自動刪除已匯出的檔案、照片或提醒事項。保留備份，確認不再需要後再自行處理。
