# 教室人數的遠端更新驗收

## 在開發機上重跑

在專案根目錄執行 `./Verification/ClassroomWidgetPush/run.zsh`。測試會啟動真正的 Swift 教室主機、兩名臨時成員，以及只在本機接受連線的 HTTP/2 測試端點。教室入口使用獨立的記憶體資料庫。測試端點透過 TLS 驗證請求，檢查 APNs 標頭、ES256 簽章和內容，並在結束後清除測試金鑰。

| 操作 | 可觀測的結果 |
| --- | --- |
| 已入座的手機停在主畫面，WidgetKit 輪替權杖 | 教室入口接受該座位專用的訂閱憑證，下一次推播改送新的權杖 |
| 同學入座 | 產生一次更新請求，重新讀取名單時有 1 位同學 |
| 同學暫離 | 再產生一次更新請求，重新讀取的人數為 0，課桌仍在 |
| 移除小工具 | 教室入口停止向該訂閱派送 |
| 本人永久離開後收到舊回呼 | 入口拒絕用舊憑證恢復訂閱 |

執行 `npm --prefix ClassroomDirectory test` 可重跑服務端測試。手機端執行 `./Verification/ClassroomPhone/run.zsh` 與 `./Verification/ClassroomWidgetState/run.zsh`。上述測試各自核對登記、推播請求和名單，不會量到 iOS 繪製畫面的時間。

在 Mac 執行 `./Verification/ClassroomWidgetPush/wake.zsh --background` 可用系統的背景傳輸服務驗證小工具權杖輪替時的恢復流程。測試使用本機 HTTP 伺服器，涵蓋同程序兩次接手，以及第一個程序退出後由第二個程序接手下載。正式入口的 `/widget-wake.txt` 應直接以 HTTP 200 回傳 `1`。

2026 年 12 月 11 日也在隔離的 Netlify 測試部署驗證同一套教室入口。測試將本機 Swift 主機產生的名單交給雲端，使用真正的 HTTPS 請求與 Netlify Blobs 儲存訂閱，並用測試收件端記下派送。加入和暫離後讀到的人數依序是 1 和 0。手機不重開 App 時的權杖更新請求、取消訂閱及拒絕退房後的舊請求均通過。這次雲端測試沒有呼叫 Apple 或存取使用者的座位。

## 在行動網路上量主畫面延遲

使用已設定 APNs 的教室入口，以及具備推播權限、安裝在 iOS 26 以上真機的版本。將 iPhone 切到行動網路，用 App 入座後回到有小工具的主畫面。保留手機和 Mac 的畫面時間基準，用另一個座位執行測試。

- [ ] 等畫面顯示 0 位同學。測試同學入座，分別記下 Mac 首次出現同學、手機主畫面首次顯示 1 位的時間。
- [ ] 等兩端都顯示同學後再讓同學暫離，記下 Mac 顯示空桌及手機首次顯示 0 位的時間。
- [ ] 測量期間保持主畫面可見，不點重新整理或開啟 StudyBuddy。若螢幕鎖定，僅記錄鎖定前最後觀察到的狀態。

推播服務受理、iPhone 執行小工具更新、使用者看到新的數字，是三個不同的時點。免費簽署版的既有實測記載於[教室實機紀錄摘要](../ClaudeCode-2026-12-11.md)。[Apple 的小工具推播說明](https://developer.apple.com/documentation/widgetkit/updating-widgets-with-widgetkit-push-notifications)
