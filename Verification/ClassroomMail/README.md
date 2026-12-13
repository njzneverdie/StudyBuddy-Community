# 免費版教室郵件觸發器實測

在房主 Mac 執行，使用執行中教室的本機連接埠和房間碼。程式只從 127.0.0.1 讀取座位，觀察到兩次在座名單變動或等待時間到就會結束。第一筆讀取建立基準，心跳、留言、改名與座位排序都不會觸發郵件。兩次讀取之間的連續變動可能合併。可隨時按 Control-C 結束。

```sh
python3 Verification/ClassroomMail/watch.py --port PORT --code ROOM_CODE
```

預設僅在終端機顯示事件和房主 Mac 的時間。待本人同意寄送後，在同一條指令加上 `--send-to-self`，依提示輸入自己在 iPhone 收信的地址。程式使用 Mac 上 Mail 的預設寄件帳號，最多交付兩封主旨為「StudyBuddy 教室更新」的信件。Apple 可能第一次詢問控制 Mail 的許可。郵件本文只有「StudyBuddy」。若 Mail 回報失敗或逾時，程式會結束。可到 Mail 的寄件備份查看該次狀態。寄件帳號和收件地址會依正常郵件規則顯示。可用 `--timeout 秒數` 設定觀察時長。

`mail-accepted` 表示 Mac Mail 已接受寄送。實測 iPhone 延遲時，需另外記錄手機主畫面數字變化。新捷徑動作名稱是「更新自習教室人數」。

執行 `./Verification/ClassroomMail/test.zsh` 可用臨時 Swift 教室驗證入座、暫離與清理。這項測試全程不開啟 Mail。
