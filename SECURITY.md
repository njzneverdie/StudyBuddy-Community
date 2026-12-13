# Privacy & security / 資料安全

Start with local tasks. Enable sharing only for people, devices and services you trust. Never post a room code, invitation URL, quota screenshot, personal task file, pairing secret or raw diagnostic log in an issue.

## 哪些資料會離開 Mac 或 iPhone

| 功能 | 可接觸的內容與注意事項 |
| --- | --- |
| 陪讀 | Mac 版在 App Sandbox 外執行。活動分類可使用前景 App 與閒置資訊。授予輔助使用後，視窗標題可能包含私人文件或網頁名稱。若不需要，請在系統設定撤銷。 |
| 待辦 | Muse 匯出檔可能有完整任務及日期。請使用私人路徑。Apple 提醒事項要求完整存取，修改或刪除可能同步到同帳號的其他裝置。建議選專用清單。 |
| AI 額度 | 查詢使用本機登入的 Codex 和 Claude Code，會涉及對應服務商。不要將 CLI 登入檔放入專案。啟用分享後，用量與重設時間可能出現在手機或狀態檔。 |
| Widget | 檔案同步的讀者可讀取其中內容，另有 USB 和附近藍牙選項。只配對自己的裝置。停用同步後，先前的檔案、快取及截圖可能仍在。 |
| 多人教室 | 房主及同學能看見暱稱、在座狀態、目標與留言。知道邀請的人可能加入。房間碼不能確認身分。自架目錄會處理房間碼、房主憑證與通道位址。請信任目錄及通道營運者後再使用。不要把敏感資料寫進目標。 |
| 照片 | 照片功能需要另行設定。授權後，USB 接收器可能自動複製新照片至配對 Mac。家人分享由傳送者選圖，經 HTTPS 通道交給邀請者的 Mac。使用者須知道收件人並同意，請勿把邀請預填進發行版。原圖可能帶有位置、時間等資訊。撤銷邀請不會刪除對方已收到的檔案。 |

## 發現問題

請先透過 GitHub 專案 Security 分頁的私人通報功能聯絡維護者（若已啟用）。若無私人通道，僅公開請求聯絡方式。請勿附真實資料。若金鑰已曝光，先向服務商撤銷並換發，再清理歷史與發行檔。

## 發行前檢查

- 只使用測試帳號、合成待辦及示意圖。逐一檢查 Git 歷史、檔名、作者信箱、圖片中可見文字與中繼資料。
- 在專案根目錄執行以下檢查。對任何警示逐筆確認。自動掃描無法證明沒有資料外洩或程式漏洞。

```sh
gitleaks git --log-opts=--all --redact=100
gitleaks dir ../release --max-archive-depth=2 --redact=100
(cd ClassroomDirectory && npm audit)
```

- 不得把私鑰、簽署描述檔、伺服器憑證或使用者資料放進 App。保持預設教室目錄未設定。解壓並核對來源、簽章與雜湊後再散布。
