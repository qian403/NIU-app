# TestFlight 1.11.0 (47)

## 測試內容

1. 信箱載入更多：以已載入最舊的 UID 定位，每次只抓較舊的 50 封；失敗後重試只重抓該頁，UIDVALIDITY 改變時整份重新載入。
2. 課表：校方回報登入過期時強制重新登入，不沿用一小時內的登入；失敗時顯示原因。已有的本地課表不受影響。
3. 「本次更新內容」1.11.0 補上「小工具」功能移到首頁分類的說明。
4. 其餘內容同 1.11.0 (46)：首頁與行事曆改版、作業確認流程、作業重複修正等。

## 封存與上傳

- 版本：1.11.0 尚未發布，沿用版本號；建置號 47（前一個已上傳建置為 46，其送審由使用者撤回）。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`8a61f47`（main）。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-26/NIU-TestFlight-1.11.0-47.xcarchive`，套件快取 `/tmp/niu-dd-release-47`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.11.0 (47)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項屬既有設定差異；略過該項後其餘檢查通過。
- 驗證範圍：72 項檢查腳本全部通過（含需指定模擬器者），模擬器 Debug 編譯與 Release 封存成功。信箱分頁只以模擬信箱測試，未連校方伺服器；課表重新登入未以真實過期的登入驗證。
- 已知限制：課表快取沒有期限，換學期後需使用者下拉更新才會取得新課表。
- 台北時間 2026-12-26 16:51:21，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。FirebaseAnalytics 與 GoogleAppMeasurement 缺少 dSYM，符號上傳有警告，不影響建置上傳。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.11.0-47-archive.log`；上傳日誌：`/tmp/niu-testflight-1.11.0-47-upload.log`。
