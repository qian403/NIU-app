# TestFlight 1.8.0 (40)

## 測試內容

1. 新版快速點名：學校新增 `local/niuattendancequick` 外掛，可用 QR、GPS＋QR、僅 GPS 三種模式。掃描與貼上連結接受 `qrcheckin.php`／`checkin.php?sessionid&code`，依外掛字串判讀確認頁、簽到已暫存、已簽到、QR Code 失效、超出 GPS 範圍與點名未開放。「確認簽到」與「簽到已暫存」頁保留學校網頁；暫存時網路短暫失敗不收起頁面。快速點名不提供分享與重新驗證。
2. GPS 簽到：新增定位用途說明；iOS 27 起只有快速點名頁直接取得定位，其他 M 園區頁面維持 WebKit 詢問，其他網站拒絕。
3. 「本次更新內容」新增 1.8.0「支援新版快速點名」。

## 封存與上傳

- 版本：新增使用者功能，依版本規則由 1.7.1 升 Minor 版 1.8.0，建置號由 39 遞增為 40；App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`8c701f1`（main），包含 `519fceb` 快速點名支援。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-04/NIU-TestFlight-1.8.0-40.xcarchive`，套件快取 `/tmp/niu-dd-release-40`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.8.0 (40)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過；封存內含 `NSLocationWhenInUseUsageDescription`。
- `scripts/check-app-store.py --archive` 的「App 與 Widget 最低 iOS 相同」一項（18.6／18.0）與先前相同，屬既有設定差異。
- 驗證範圍：`check-attendance-response.py`（56 個解析案例、23 個 WebKit HTML fixture）、`check-lifetimes.py`、`check-whats-new.py`、`check-widgets.py`、模擬器編譯、Release 封存；在 iOS 27 模擬器以離線假頁面跑過 QR 確認／暫存／複核／寫入、失效、暫存時斷線、GPS 範圍內外。未連線學校實際頁面，真機尚未驗證。
- 台北時間 2026-12-04 14:56:18，Xcode 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。App Store Connect 隱私標籤是否需補「精確位置」尚待確認。
- 封存日誌：`/tmp/niu-testflight-1.8.0-40-archive.log`；上傳日誌：`/tmp/niu-testflight-1.8.0-40-upload.log`。
