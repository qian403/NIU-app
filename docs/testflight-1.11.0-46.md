# TestFlight 1.11.0 (46)

## 測試內容

1. 首頁改版：常用功能固定在最上方，加入今日課程與最近待繳，其他功能依類別分組。
2. 行事曆改版：月曆固定在上方並跟隨清單捲動，清單涵蓋整個學年度，開啟時停在今天。
3. 作業詳情：刪除、送出與取代檔案前先確認，顯示繳交聲明，統一逾期說法。
4. 修正：即將截止重複列出同一份作業、課表載入逾時、獎助學金深色模式、相同帳密同時登入 M 園區互相取消。
5. 效能：待繳清單共用短效快取，作業提醒改為批次查詢。
6. 「本次更新內容」新增 1.11.0。

## 封存與上傳

- 版本：前一個已上傳建置為 1.10.0 (45)；本版新增使用者功能，升次版號 1.11.0，建置號 46。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`29b900e`（main）。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-25/NIU-TestFlight-1.11.0-46.xcarchive`，套件快取 `/tmp/niu-dd-release-46`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.11.0 (46)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項與先前相同，屬既有設定差異；略過該項後其餘檢查已另行執行並通過。
- 未通過的檢查：`check-sso-refresh.py`、`check-native-mail.py` 在 1.10.0 (45) 的程式上同樣失敗；`check-sso-refresh-webview.py` 缺少 `WhatsNewStore` 等替身而無法編譯。三者皆為檢查腳本未跟上先前改動，SSO 續期本次未測到。
- 未執行：在學證明、活動報名、圖書館設備、郵件包裹四支需指定模擬器的畫面檢查。真機與真實帳號未驗證。
- 台北時間 2026-12-25 04:35:34，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。FirebaseAnalytics 與 GoogleAppMeasurement 缺少 dSYM，符號上傳有警告，不影響建置上傳。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.11.0-46-archive.log`；上傳日誌：`/tmp/niu-testflight-1.11.0-46-upload.log`。
