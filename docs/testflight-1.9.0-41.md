# TestFlight 1.9.0 (41)

## 測試內容

1. 館藏查詢（小工具）：串接圖書館 webpacx GraphQL，可依關鍵字、書名、作者、主題、ISBN 搜尋。結果列以同一請求批次取得整頁館藏，直接顯示在館本數、樓層與索書號。搜尋列下方篩選 chip 點選即生效：實體館藏（記住開關）、出版年（近 1/3/5/10 年）、語言、資料類型、館別、作者、主題、叢書。保留最近 8 筆搜尋。學校的「僅查詢目前可利用館藏」（`isCanLend=Y`）一律回 0 筆，未納入。
2. 校務登入：學校 SSO 改把存取權杖（JWE）放在 HttpOnly cookie `niu_sso_at`，App 改由 `WKHTTPCookieStore` 讀取，到期時間改用 `Authorization/info` 回傳的 `exp`。初次登入顯示校方頁面時，頂端提示「如需人機驗證請點選驗證框，否則請勿操作畫面」。
3. 版本：App Store Connect 上的 1.8.1 實際是 1.8.0 binary，導致已是最新版仍提示更新；本版高於商店版本即可解除。`check-app-store.py --archive` 新增「封存版本須高於商店版本」檢查。
4. 「本次更新內容」新增 1.9.0「館藏查詢」「修正校務登入」。

## 封存與上傳

- 版本：新增使用者功能，升 Minor 版 1.9.0；建置號 41（原為未上傳的 1.8.2 (41)，未曾使用）。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`2790408`（main），包含 `d71bee9` SSO cookie 修正、`9359571` 版本檢查、`6b19efe` 館藏查詢。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-10/NIU-TestFlight-1.9.0-41.xcarchive`，套件快取 `/tmp/niu-dd-release-41`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.9.0 (41)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的「App 與 Widget 最低 iOS 相同」一項（18.6／18.0）與先前相同，屬既有設定差異；因此中斷而未執行的商店版本檢查另行手動確認：封存 1.9.0 高於商店 1.8.1。
- 驗證範圍：`check-whats-new.py`、`check-app-store.py`、館藏查詢兩檔 typecheck、模擬器 Debug 編譯（館藏查詢初版）、Release 封存；SSO cookie 與館藏 API 以 curl 對學校實際服務確認。使用者已在本機確認館藏查詢畫面。SSO 新流程與真機尚未完整驗證；未遇到已借出館藏，借出狀態顯示未以實際資料驗證。
- 台北時間 2026-12-10 01:29:51，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.9.0-41-archive.log`；上傳日誌：`/tmp/niu-testflight-1.9.0-41-upload.log`。
