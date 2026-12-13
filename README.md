# StudyBuddy

A little Chihuahua that studies beside you on macOS. Turn a plan into timed tasks, keep an eye on focus, and collect a painting when you finish. The interface is primarily in Traditional Chinese.

**[Download for Mac · 2.24.0](https://github.com/njzneverdie/StudyBuddy-Community/releases/latest/download/StudyBuddy-2.24.0-macOS-universal.zip)** · [SHA-256](https://github.com/njzneverdie/StudyBuddy-Community/releases/latest/download/StudyBuddy-2.24.0-macOS-universal.zip.sha256) · [Installation / 安裝](INSTALL.md) · [操作指南](使用指南.md) · [Privacy / 資料安全](SECURITY.md)

macOS 14 or later · Apple Silicon and Intel · Ad hoc signed, not notarized. Verify the download before opening. The iPhone companion requires Xcode. Hosting a classroom requires your own directory service.

## Install with Homebrew / 從原始碼安裝

Requires full Xcode and current Command Line Tools. Review the [formula](Formula/studybuddy.rb) before trusting it. Quit any existing copy of StudyBuddy first.

```sh
brew tap njzneverdie/studybuddy https://github.com/njzneverdie/StudyBuddy-Community.git
brew trust --formula njzneverdie/studybuddy/studybuddy
brew install njzneverdie/studybuddy/studybuddy
studybuddy
```

Run `studybuddy` to reopen the app. [安裝、更新與移除 / Setup and troubleshooting](INSTALL.md)

![The desktop Chihuahua cooking, gardening and painting](吉娃娃的桌邊興趣.gif)

## Start a session / 第一次陪讀

1. If you chose the ZIP, unzip and drag StudyBuddy into Applications. Open it and look for the paw in the menu bar.
2. Click the dog, add a task and choose a start time and duration. Try a 20-minute session. The app estimates focus from computer activity. It cannot measure attention directly.
3. End the session to see your painting. Mark the task done when you finish it.

## 你可以怎麼用

| 情境 | 操作與限制 |
| --- | --- |
| 把大計畫拆成小任務 | 在 Muse 拆分後匯出 [JSON](Muse/StudyBuddy.tasks.example.json)，到「生活待辦與 Muse」選取檔案。StudyBuddy 讀取檔案的更新，Muse 需要能寫入同一位置。 |
| 安排陪讀 | 點吉娃娃設定起始日期、時間和時長。可自訂時數。打錯的任務可以直接刪除，不會當成完成。 |
| 看 AI 剩餘額度 | 點吉娃娃的頭或開啟「AI 用量」。資料來自本機已登入的 Codex 和 Claude Code，ChatGPT 顯示可取得的 Codex 額度，無法代表所有聊天模型。 |
| 和朋友念書 | [設定教室服務](INSTALL.md#classroom)後分享房間碼，一起設定目標、留言。暫離保留座位，離開移除座位。 |
| 放在手機主畫面 | [自行安裝 iPhone 伴侶](INSTALL.md#iphone)，選擇要分享的近況、教室或用量。iOS 決定 Widget 刷新時間，畫面可能延遲。 |
| 休息一下 | 摸摸頭、看牠健身、烘焙或種花。長時間沒陪讀或完成任務，牠的體力會慢慢下降。 |

![A painting from a study session](陪讀油畫範例.png)

## Build and verify

Open `StudyBuddy.xcodeproj`, choose **StudyBuddy → My Mac**, and run with ⌘R. Quit any other copy first. Both builds may use the same local data.

```sh
./Verification/run.zsh
./Verification/Usage/run.zsh
./Verification/USBRelay/run.zsh
./scripts/package-mac.sh ../release
```

Packaging uses the committed Git revision. Read [SECURITY.md](SECURITY.md) before enabling sharing or submitting diagnostics.

## License / 授權

StudyBuddy is released under the [MIT License](LICENSE). Keep the copyright and permission notice with copies and substantial portions of the software. Third-party dependencies retain their own licenses.

StudyBuddy 採用 MIT 授權，允許修改與再散布。請保留著作權和授權聲明。第三方相依套件適用各自的授權條款。
