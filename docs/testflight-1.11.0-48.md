# TestFlight 1.11.0 (48)

## 測試內容

1. 換學期自動更新課表：2/1、8/1 換學期後，開啟首頁或課表時在背景抓取一次；課程不同才取代本地快取，斷線、校方不開放、空課表或登入過期都保留原課表，也不跳出登入畫面。
2. 行事曆與選課試排改讀 `https://api.niu-life.app/v1/`，連不上時退回 GitHub 鏡像；校園地圖資料同步更新。
3. 其餘內容同 1.11.0 (47)：信箱載入更多、課表登入過期重新登入、首頁與行事曆改版、作業確認流程等。

## 封存與上傳

- 版本：1.11.0 尚未發布，沿用版本號；建置號 48（前一個已上傳建置為 47）。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`b21c1c5`（main）。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-26/NIU-TestFlight-1.11.0-48.xcarchive`，套件快取 `/tmp/niu-dd-release-48`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.11.0 (48)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項屬既有設定差異；略過該項後其餘檢查通過。
- 驗證範圍：升建置號前的 `3a67e4b` 上，72 項檢查腳本、calendar-data 驗證與單元測試全部通過，模擬器 Debug 編譯成功。換學期以模擬日期與合成課表測試，未經真正換學期驗證；信箱分頁未以自動測試連校方伺服器。
- 已知限制：課表需開啟 App 才會更新，桌面小工具在此之前顯示原課表；校方頁面未標示學期，以課程內容是否改變判斷。
- 台北時間 2026-12-26 19:26:00，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。FirebaseAnalytics 與 GoogleAppMeasurement 缺少 dSYM，符號上傳有警告，不影響建置上傳。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.11.0-48-archive.log`；上傳日誌：`/tmp/niu-testflight-1.11.0-48-upload.log`。
