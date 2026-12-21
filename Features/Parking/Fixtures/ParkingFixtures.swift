#if DEBUG
import Foundation

/// 離線資料。`real` 是 2026-12 停車系統的真實回應（已拿掉個資，與 Android 版測試同一份）；
/// `withSpaces` 是合成資料，因為測試帳號沒有車位。
enum ParkingFixtures {
    /// 2026-12-21 12:00（台北）。
    static let referenceDate = Date(timeIntervalSince1970: 1_797_825_600)

    static func real() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(realJSON.utf8)) as? [String: Any]) ?? [:]
    }

    static var withSpaces: [String: Any] {
        var raw = real()
        var scooter = raw["scooter"] as? [String: Any] ?? [:]
        scooter["capacity"] = ["used": 1, "limit": 1, "role": "學生", "disabledReason": "每人限申請一個機車車位"]
        scooter["canApplyNew"] = false
        scooter["activeVehicles"] = [[
            "pkno": 1, "carNumber": "ABC-1234", "carColor": "白", "rentKind": "年", "rentType": "新申請",
            "rentStartAt": "2026-08-01T00:00:00", "rentCloseAt": "2027-07-31T23:59:00",
            "status": "active", "statusLabel": "使用中", "amount": 600, "paymentLabel": "ATM 繳款",
            "paymentTime": "2026-07-30T10:12:00",
            "actions": [
                "voucher": ["enabled": true, "reason": NSNull(), "url": "/print/payment-slip/1"],
                "renew": ["enabled": false, "reason": "尚未到續約期間", "url": NSNull()],
                "vehicleChange": ["enabled": true, "reason": NSNull(), "url": "/parking/scooter/vehicle-change/apply?pkno=1"],
                "refund": ["enabled": true, "reason": NSNull(), "url": "https://elsewhere.example/refund"],
            ],
            "subApplications": ["vehicleChange": ["statusLabel": "審核中"]],
            "canModifyApplication": false, "canCancelApplication": false,
        ] as [String: Any]]
        scooter["history"] = [[
            "carNumber": "ABC-1234", "rentType": "新申請", "rentStartAt": "2026-08-01T00:00:00",
            "rentCloseAt": "2027-07-31T23:59:00", "verifyStatusLabel": "審核通過",
        ]]
        raw["scooter"] = scooter
        var car = raw["car"] as? [String: Any] ?? [:]
        car["activeVehicles"] = [[
            "carNumber": "XYZ-0987", "carColor": "黑", "rentKind": "月", "rentType": "新申請",
            "rentStartAt": "2026-09-01T00:00:00", "rentCloseAt": "2026-12-31T23:59:00",
            "status": "rejected", "statusLabel": "退件", "amount": 2000,
            "memo": "行照影本模糊，請重新上傳。",
            "actions": [:] as [String: Any],
            "canModifyApplication": true, "canCancelApplication": true,
        ] as [String: Any]]
        raw["car"] = car
        return raw
    }

    static let realJSON = #"""
{
 "scooter": {
  "capacity": {
   "used": 0,
   "limit": 1,
   "role": "學生",
   "disabledReason": null
  },
  "openWindow": {
   "yearStartAt": "2026-08-01T00:00:00",
   "yearCloseAt": "2027-07-31T23:59:00",
   "smsStartAt": "2027-02-01T00:00:00",
   "smsCloseAt": "2027-07-31T23:59:00",
   "isOpen": true,
   "disabledReason": null
  },
  "canApplyNew": true,
  "activeVehicles": [],
  "history": []
 },
 "scooterInit": {
  "rates": {
   "yearAmount": 600,
   "smsAmount": 400,
   "middleYearAmount": 400,
   "middleSmsAmount": 200,
   "lowYearAmount": 200,
   "lowSmsAmount": 100
  },
  "openWindow": {
   "year": {
    "startAt": "2026-08-01T00:00:00",
    "closeAt": "2027-07-31T23:59:00",
    "label": "學年制"
   },
   "sms": {
    "startAt": "2027-02-01T00:00:00",
    "closeAt": "2027-07-31T23:59:00",
    "label": "下學期預覽"
   }
  },
  "flags": {
   "yearLeaseDisabled": false,
   "yearLeaseDisabledReason": null,
   "hasActiveScooter": false,
   "role": "Student"
  },
  "bindableCars": [],
  "applicationMemo": "<p>一、停車清潔費收費如下<br>　　學年制: $600元(中低收入戶學生400元，低收入戶學生200元)，<br>　　學期制: $400元(中低收入戶學生200元，低收入戶學生100元)。<br>　　地下機車停車場出口是上坡路段，使用「微型電動二輪車」申請停車場前，請先確認車子有足夠的動力可行駛上坡路段。中途停止租用或退離時不予退費。<br>二、<span style=\"color: rgba(0, 176, 240, 1)\"><strong>禁止停放腳踏車</strong></span>，<span style=\"color: rgba(0, 176, 240, 1)\"><strong>重型機車不可停放汽車停車場</strong></span>。<br>三、每人申請一車位為限，申請時請檢附駕照、機車行車執照影印本。享有優惠者請檢附低收入戶或中低收入戶證明書。<br>四、承租人繳完清潔費後，收到簡訊通知已完成承租手續，表示可以車牌辨識入場使用，<span style=\"color: rgba(0, 176, 240, 1)\"><strong>機車停車場的入口在女中路(體育館側門旁</strong></span><strong>)</strong>。</p>\n<p>五、車籍變更每學期限申請一次。</p>",
  "salaryDeduction": {
   "openAt": "2026-06-20T00:00:00",
   "closeAt": "2026-07-10T23:59:00",
   "isOpen": false,
   "canSelect": false
  }
 },
 "car": {
  "capacity": {
   "used": 0,
   "limit": 1,
   "role": "學生",
   "disabledReason": "申請登記期已於 2026/08/21 截止；僅碩專 / 進修部（學號 P/C/N）可申請"
  },
  "openWindow": {
   "startAt": "2026-08-05T00:00:00",
   "closeAt": "2026-08-21T17:00:00",
   "daysLeft": null,
   "isOpen": false,
   "disabledReason": null,
   "notice": null,
   "lotteryAt": "2026-08-26T00:00:00",
   "phase": "AfterLottery"
  },
  "canApplyNew": false,
  "activeVehicles": [],
  "history": []
 },
 "carInit": {
  "rates": {
   "monthAmount": 2000,
   "yearAmount": 4000,
   "secondYearAmount": null,
   "retireYearAmount": null
  },
  "openWindow": {
   "startAt": "2026-08-05T00:00:00",
   "closeAt": "2026-08-21T17:00:00",
   "lotteryAt": "2026-08-26T00:00:00",
   "yearStartAt": "2026-09-01T00:00:00",
   "yearCloseAt": "2027-08-31T23:59:00",
   "yearKind": null,
   "yearKindLabel": null
  },
  "flags": {
   "isPorCStudent": false,
   "hadCars": 0,
   "role": "學生",
   "canSalaryDeduction": false
  },
  "applicationMemo": "<ol>\n<li><span style=\"font-size: 16px\"><span style=\"font-size: 16px\">依據停車管理辦法第十五條第二項第一款，</span>月制停車清潔費2,000元，年制停車清潔費4,000元，<span style=\"color: rgba(255, 0, 0, 1)\"><strong>中途自行停止租用者不予退費</strong></span>。<span style=\"font-size: 16px\">但有離退職、畢業或休退學等實際離校原因時，得依實際租用期限辦退費，未滿1個月者以1個月計費</span>。</span></li>\n<li><span style=\"font-size: 16px\"><span style=\"font-size: 12pt; font-family: &quot;Times New Roman&quot;\"><span style=\"color: rgba(0, 0, 0, 1); background-image: initial; background-position: initial; background-size: initial; background-repeat: initial; background-attachment: initial; background-origin: initial; background-clip: initial\"><span style=\"font-size: 16px\">依據停車管理辦法第十五條第二項第二款</span></span><span style=\"color: rgba(0, 0, 0, 1); background: rgba(255, 255, 0, 1)\"><span style=\"font-size: 16px\"></span><span style=\"background-color: rgba(0, 176, 240, 1)\"><span style=\"color: rgba(255, 0, 0, 1)\">學生申請汽車</span><span style=\"color: rgba(255, 255, 0, 1)\">停車限<span>1</span>輛以抽籤方式<span style=\"font-family: &quot;Times New Roman&quot;; font-size: 16px; background-color: rgba(0, 176, 240, 1)\">，</span>確定可停放時完成繳費</span></span><span style=\"color: rgba(255, 0, 0, 1)\"><span style=\"background-color: rgba(0, 176, 240, 1)\">，收到簡訊通知才能入場，提前進場均以臨時停車清潔費率計算</span></span><span style=\"background-color: rgba(0, 176, 240, 1)\">。</span></span></span></span></li>\n<li><span style=\"font-size: 16px\">新申請者請檢附<span style=\"color: rgba(255, 0, 0, 1)\"><strong>行車執照、駕照影印本</strong></span>。若車輛非本人所有,請附上含配偶之直系血親一等親以內證明文件。<strong><span style=\"color: rgba(255, 0, 0, 1)\">(若附身分證請務必正反兩面)</span></strong></span></li>\n<li><span style=\"font-size: 16px\">承租人繳完清潔費後,收到簡訊通知已完成承租手續,表示可以車牌辨識入場使用。<span style=\"background-color: rgba(255, 255, 0, 1)\"><span style=\"color: rgba(255, 0, 0, 1)\"><strong>停車場滿車位時只能等待車位入場,無法優先入場</strong></span></span>。</span></li>\n<li><span style=\"font-size: 16px\"><span style=\"background-color: rgba(255, 255, 0, 1)\"><strong><span style=\"color: rgba(255, 0, 0, 1)\">學生汽車限停地下停車場</span></strong></span>,由大門入場均以臨停車計價,由員工入口下地下停車場也是以臨停車計價,為了你年租的權益請勿入錯場區。</span></li>\n<li><span style=\"font-size: 16px; color: rgba(0, 176, 240, 1)\"><strong>若有需要車籍變更者,每學期限一次。</strong></span></li>\n</ol>"
 }
}
"""#
}
#endif
