# TestFlight 1.10.0 (45)

## 測試內容

1. 選課試排（首頁，校園信箱之後）：讀 Android repo `course-data` 的 GitHub raw（暫時做法，之後改自行維護），找課、篩選、週課表標出衝堂、學分加總，連結與 QR Code 分享匯入。移植 Android `a4ed67f`、`cafa10b`、`aa7dcad`。
2. M 園區即將截止載入失敗修正：繳交狀態回 `dml_missing_record_exception`（作業已刪除或隱藏）時略過該作業；行事曆不可編輯作業查不到本人紀錄時也略過；失敗訊息附錯誤代碼。已在模擬器以真實帳號確認恢復。
3. 「本次更新內容」1.10.0 補上選課試排。
4. 其餘內容同 1.10.0 (44)：獎助學金、停車位申請、所有課程公告、即將截止改版。

## 封存與上傳

- 版本：1.10.0 尚未發布，沿用版本號；建置號 45（前一個已上傳建置為 44）。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`106ec3e`（main），在 1.10.0 (44) 之後加入 `52c3ef4` 選課試排、`b4fbdd2` 檢查腳本修正、`191c7a3` 即將截止修正。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-22/NIU-TestFlight-1.10.0-45.xcarchive`，套件快取 `/tmp/niu-dd-release-45`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.10.0 (45)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項與先前相同，屬既有設定差異。
- 驗證範圍：14 支 `check-moodle-*.py`、`check-course-planner.py`、`check-lifetimes.py`、`check-whats-new.py`、模擬器 Debug 編譯與真實帳號即將截止、Release 封存。選課試排的相機掃描、App 內實際下載與分享連結開 App 未驗證。
- 台北時間 2026-12-22 01:18:18，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.10.0-45-archive.log`；上傳日誌：`/tmp/niu-testflight-1.10.0-45-upload.log`。
