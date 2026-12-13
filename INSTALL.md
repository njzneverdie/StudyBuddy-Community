# 安裝 StudyBuddy

## Mac · macOS 14 以上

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
