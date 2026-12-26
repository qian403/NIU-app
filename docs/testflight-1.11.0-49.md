# TestFlight 1.11.0 (49)

## 測試內容

1. iPhone Duo 首頁：狀態列在側邊、上方沒有安全區域時補足上邊距，日期不再貼近螢幕邊緣與圓角；轉向與開闔時跟著調整。
2. 其餘內容同 1.11.0 (48)。

## 封存與上傳

- 版本：1.11.0 尚未發布，沿用版本號；建置號 49（前一個已上傳建置為 48）。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`71f9bcf`（main）。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-26/NIU-TestFlight-1.11.0-49.xcarchive`，套件快取 `/tmp/niu-dd-release-49`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.11.0 (49)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項屬既有設定差異；略過該項後其餘檢查通過。
- 驗證範圍：與 48 的程式差異只有 `HomeView.swift` 的上邊距。首頁導覽、生命週期與 Widget 3 項檢查通過，未重跑全部 72 項；iPhone Duo（iOS 27.1）模擬器檢視內外螢幕、直橫向與大字級，iPhone 17 模擬器首頁截圖修改前後相同。未以 Duo 真機驗證。
- 台北時間 2026-12-26 19:55:31，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。FirebaseAnalytics 與 GoogleAppMeasurement 缺少 dSYM，符號上傳有警告，不影響建置上傳。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.11.0-49-archive.log`；上傳日誌：`/tmp/niu-testflight-1.11.0-49-upload.log`。
