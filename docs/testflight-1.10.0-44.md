# TestFlight 1.10.0 (44)

## 測試內容

1. 獎助學金（首頁，在學證明之後）：讀校務系統獎助學金列表，可搜尋、依受理中／即將開始／未提供期限／已截止篩選；詳情含申請資格、應繳資料、注意事項與相關辦法，acade 檔案以校務登入下載後在 App 內顯示 PDF。「我的紀錄」讀獎助學金申請、學雜費減免、就學貸款三頁。移植 Android `f9e9dfa`。
2. 停車位申請（小工具、桌面小工具、捷徑）：以 SSO grant GUID 登入 ParkingV2，唯讀顯示機車／汽車車位、申請期間、費率與須知；申請、續約、車籍變更、退租、繳費單交給校方網頁。校方網頁的 alert／confirm 以系統對話框顯示。移植 Android `936d0f0`、`3332270`。
3. M 園區所有課程公告：彙整、只看未讀、依課程篩選；公告連結可點，開啟公告時以 `mod_forum_mark_posts_read` 同步已讀。移植 Android `dd99735`、`a0b5235`（未含通知頁、最近教材、繳交前檢查）。
4. M 園區即將截止：寫出星期與時間、倒數徽章，依 `cutoffdate` 分「逾期・還能補交」與「已截止」。移植 Android `8252221`。
5. 「本次更新內容」新增 1.10.0。

## 封存與上傳

- 版本：上一個上傳建置為 1.9.2 (43)；本版新增使用者功能，升次版號 1.10.0，建置號 44。App／Widget 的 Debug／Release 設定同步修改。
- 程式來源：`3b729de`（main），包含 `a554de2`、`6a7c346`、`12556c4`、`6b6560b`、`7532899`、`559d0df`。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-21/NIU-TestFlight-1.10.0-44.xcarchive`，套件快取 `/tmp/niu-dd-release-44`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.10.0 (44)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的 MinimumOSVersion（App 18.6／Widget 18.0）一項與先前相同，屬既有設定差異。
- 驗證範圍：14 支 `check-moodle-*.py`、`check-parking.py`、`check-scholarships.py`、`check-widgets.py`、`check-school-trust.py`、`check-sso-storage.py`、`check-lifetimes.py`、`check-whats-new.py`、`check-sso-login.js`、模擬器 Debug 編譯、Release 封存；各功能模擬器畫面以離線 fixture 檢查。三項新功能與已讀同步、停車網頁的對話框都未以真實帳號驗證。
- 台北時間 2026-12-21 23:50:22，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.10.0-44-archive.log`；上傳日誌：`/tmp/niu-testflight-1.10.0-44-upload.log`。
