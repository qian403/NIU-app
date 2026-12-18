# TestFlight 1.9.2 (43)

## 測試內容

1. 在學證明：學校 2026-12 起「查詢註冊」只列登入者本人、拿掉學號查詢欄與列印按鈕，PDF 改為只服務由選單一次性連結開啟的 session。沒有學號欄與列印按鈕時，有本人註冊資料即可列印；PDF 先沿用查詢時的 acade session 開「列印在學證明」選單，取得 `StudyProvedSso?GUID=` 連結後下載，session 失效才換一次 GUID。移除舊網址用的 MvcTeam 登入頁備援。
2. 圖書館通行碼：兩種圖碼共用 qrcode-ticket，五分鐘內再開頁面或切換圖碼直接顯示記憶體中的圖碼並背景預取另一種；token 仍有時間時續期在背景進行；圖碼 API 拒絕 ticket 時只換 ticket，不續期或重新登入。
3. 「本次更新內容」新增 1.9.2「修正在學證明」「圖書館通行碼更快」。

## 封存與上傳

- 版本：App Store 已上架 1.9.1（2026-12-17），本版以修正為主，升 Patch 版 1.9.2；建置號 43（前一個已上傳建置為 42）。App／Widget 的 Debug／Release 設定同步修改。使用者已在 App Store Connect 建立 1.9.2。
- 程式來源：`593d250`（main），包含 `c3eabbb` 通行碼、`5975cd9` 在學證明。移除後端接入的工作中途停止，未包含在本版。
- 發行團隊：Very Fast Network LTD（G4LXL97NF9）。
- 封存：`~/Library/Developer/Xcode/Archives/2026-12-18/NIU-TestFlight-1.9.2-43.xcarchive`，套件快取 `/tmp/niu-dd-release-43`。Release archive 成功，封存日誌 0 warning。
- App／Widget 均為 1.9.2 (43)，簽章團隊 G4LXL97NF9，`codesign --verify --deep --strict` 通過。
- `scripts/check-app-store.py --archive` 的「App 與 Widget 最低 iOS 相同」一項（18.6／18.0）與先前相同，屬既有設定差異；商店版本檢查另行手動確認：封存 1.9.2 高於商店 1.9.1。
- 驗證範圍：`check-library-code.py`、`check-enrollment-page.js`、`check-enrollment-state.py`、`check-enrollment-pdf.py`、`check-enrollment-webview.py`（iOS 26.2 模擬器）、`check-lifetimes.py`、`check-whats-new.py`、`check-app-store.py`、模擬器 Debug 編譯、Release 封存。在學證明新流程以爬蟲用真實帳號確認可取得 PDF，App 內尚未以真實帳號驗證；通行碼未以學校實際服務驗證速度與人機驗證頻率。
- 台北時間 2026-12-18 14:54:06，`xcodebuild -exportArchive` 回報 `Upload succeeded` 與 `EXPORT SUCCEEDED`；尚未在 App Store Connect 確認處理狀態。
- 本次未設定外部測試群組或送審。
- 封存日誌：`/tmp/niu-testflight-1.9.2-43-archive.log`；上傳日誌：`/tmp/niu-testflight-1.9.2-43-upload.log`。
