# TestFlight 1.9.1 (42)

## 測試內容

1. 快速點名（移植 Android `e5ce334`）：學校快速點名的確認頁、暫存頁與複核碼都在網頁原地更新，以前 App 收不到結果。確認頁改為 App 畫面，依學校「請等待 N 秒」倒數後才能按「確認簽到」，學生按下後 App 才代按網頁按鈕；暫存頁改為 App 畫面。停在這些步驟時每秒讀取頁面，寫入後切到成功畫面，被抽中現場複核時切回網頁顯示複核碼並震動。兩個畫面都可「查看 M 園區頁面」。
2. 校務登入：SSO token 改以 portal 的 `niu_sso_at` cookie 送出（Authorization/info、GUID、續期），續期回應沒有 token 時改從 `Set-Cookie` 取得。
3. 圖書館通行碼：QRCode API 改為先以 SSO token 換取約兩分鐘有效的 ticket，再取得門禁 QR Code 與借書條碼。
4. User-Agent：App 與 Widget 統一使用依裝置 iOS 版本產生的行動版 Safari UA，取代各處寫死的桌面／iOS 17 UA（Moodle 行動版 API 維持 MoodleMobile）。
5. 「本次更新內容」新增 1.9.1「快速點名在 App 內完成」「修正圖書館通行碼」「校務登入更穩定」。

## 封存與上傳

- 版本：App Store 已上架 1.9.0（2026-12-10），本版以修正為主，升 Patch 版 1.9.1；建置號 42（前一個已上傳建置為 41）。App／Widget 的 Debug／Release 設定同步修改。使用者已在 App Store Connect 建立 1.9.1。
- 程式來源：`4f84f6b`（main），包含 `640989e` 快速點名、`638af2e` 裝置 UA、`d928923` SSO cookie 與圖書館 ticket。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-17/NIU-TestFlight-1.9.1-42.xcarchive`，套件快取 `/tmp/niu-dd-release-42`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.9.1 (42)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的「App 與 Widget 最低 iOS 相同」一項（18.6／18.0）與先前相同，屬既有設定差異；因此中斷而未執行的商店版本檢查另行手動確認：封存 1.9.1 高於商店 1.9.0。
- 驗證範圍：`check-attendance-response.py`、`check-moodle-questions.py`、`check-lifetimes.py`、SSO 登入／續期／學校憑證、圖書館相關檢查、`check-whats-new.py`、`check-app-store.py`、模擬器 Debug 編譯、Release 封存。快速點名新畫面未在模擬器或真機實際操作，App 代按「確認簽到」沒有自動化測試，需在實際快速點名時確認完整流程；SSO cookie 與圖書館 ticket 未在真機完整驗證。
- 台北時間 2026-12-17 22:36:15，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.9.1-42-archive.log`；上傳日誌：`/tmp/niu-testflight-1.9.1-42-upload.log`。
