import Foundation

/// 停車場承租管理系統 v2（`https://ccsys1.niu.edu.tw/ParkingV2/`）：學生自己的機車、汽車車位，
/// 讀的是校方網頁同一組 API（`/ParkingV2/API`）。申請、續約、車籍變更、退租、繳費單等寫入操作
/// 一律在校方網頁完成，App 不送任何寫入。
nonisolated enum ParkingKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case scooter, car

    /// SSO 入口「停車續約申請」磚的位址；GUID 依 app 授權（grant），不是帳號 GUID。
    static let portalAddress = "https://ccsys1.niu.edu.tw/ParkingV2/"

    var id: String { rawValue }
    var label: String { self == .scooter ? "機車" : "汽車" }
    var code: String { self == .scooter ? "S" : "C" }
    var symbol: String { self == .scooter ? "moped.fill" : "car.fill" }
    /// 校方網頁的承租首頁與新申請表單（站內路徑）。
    var home: String { self == .scooter ? "/parking/scooter" : "/parking/car" }
    var application: String { self == .scooter ? "/parking/scooter/application" : "/parking/car/application" }

    /// 新申請與續約要先經過管理辦法頁，同意後由該頁帶到表單。
    func throughRules(_ target: String) -> String {
        "/rules?type=\(code)&return=\(ParkingText.encodeComponent(target))"
    }
}

/// `parking/*/me` 與兩個 `*-applications/init` 的內容，依校方網頁的欄位解析。
nonisolated struct ParkingOverview: Equatable, Sendable {
    let scooter: ParkingDashboard
    let car: ParkingDashboard

    /// `raw` 的鍵與 Android 版相同：scooter、scooterInit、car、carInit。
    init(raw: [String: Any]) {
        scooter = ParkingDashboard(kind: .scooter, me: ParkingJSON.map(raw["scooter"]),
                                   initial: ParkingJSON.map(raw["scooterInit"]))
        car = ParkingDashboard(kind: .car, me: ParkingJSON.map(raw["car"]),
                               initial: ParkingJSON.map(raw["carInit"]))
    }

    init(data: Data) throws {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParkingError.invalidResponse
        }
        self.init(raw: raw)
    }

    func dashboard(_ kind: ParkingKind) -> ParkingDashboard { kind == .scooter ? scooter : car }

    /// 已有汽車車位、沒有機車車位時先顯示汽車，其餘先顯示機車。
    var preferredKind: ParkingKind {
        !car.vehicles.isEmpty && scooter.vehicles.isEmpty ? .car : .scooter
    }
}

nonisolated struct ParkingLabeledValue: Hashable, Sendable {
    let label: String
    let value: String
}

nonisolated struct ParkingRate: Hashable, Sendable {
    let label: String
    let amount: Int
}

nonisolated struct ParkingDashboard: Equatable, Sendable {
    let kind: ParkingKind
    let used: Int
    let limit: Int
    /// 不能新申請的原因，校方原文。
    let reason: String
    let canApplyNew: Bool
    let isOpen: Bool
    /// 汽車才有：Open、BeforeOpen、AwaitingLottery、AfterLottery。
    let phase: String
    let notice: String
    let windows: [ParkingLabeledValue]
    let vehicles: [ParkingVehicle]
    let history: [ParkingRecord]
    let rates: [ParkingRate]
    let memo: String

    init(kind: ParkingKind, me: [String: Any], initial: [String: Any]) {
        self.kind = kind
        let capacity = ParkingJSON.map(me["capacity"])
        let window = ParkingJSON.map(me["openWindow"])
        used = ParkingJSON.int(capacity["used"])
        limit = ParkingJSON.int(capacity["limit"])
        let capacityReason = ParkingJSON.text(capacity["disabledReason"])
        reason = capacityReason.isEmpty ? ParkingJSON.text(window["disabledReason"]) : capacityReason
        canApplyNew = ParkingJSON.isTrue(me["canApplyNew"])
        isOpen = ParkingJSON.isTrue(window["isOpen"])
        phase = ParkingJSON.text(window["phase"])
        notice = ParkingJSON.text(window["notice"])
        windows = Self.windows(kind, me: window, initial: ParkingJSON.map(initial["openWindow"]))
        vehicles = ParkingJSON.list(me["activeVehicles"]).compactMap {
            ($0 as? [String: Any]).map { ParkingVehicle(kind: kind, json: $0) }
        }
        history = ParkingJSON.list(me["history"]).compactMap {
            ($0 as? [String: Any]).map(ParkingRecord.init(json:))
        }
        rates = Self.rates(kind, ParkingJSON.map(initial["rates"]))
        memo = ParkingText.memo(ParkingJSON.text(initial["applicationMemo"]))
    }

    /// 申請期間的狀態，照校方網頁的說法。
    var status: String {
        switch kind {
        case .scooter: return isOpen ? "受理中" : "未開放申請"
        case .car:
            switch phase {
            case "Open": return "受理中"
            case "BeforeOpen": return "即將開放"
            case "AwaitingLottery": return "抽籤作業中"
            default: return isOpen ? "受理中" : "申請已截止"
            }
        }
    }

    enum StatusTone: Sendable { case open, upcoming, closed }

    var statusTone: StatusTone {
        switch status {
        case "受理中": .open
        case "申請已截止", "未開放申請": .closed
        default: .upcoming
        }
    }

    private static func windows(_ kind: ParkingKind, me: [String: Any], initial: [String: Any]) -> [ParkingLabeledValue] {
        func period(_ from: Any?, _ to: Any?) -> String? {
            let start = ParkingTime.day(from), end = ParkingTime.day(to)
            return start.isEmpty || end.isEmpty ? nil : "\(start)～\(end)"
        }
        var result: [ParkingLabeledValue] = []
        switch kind {
        case .scooter:
            if let value = period(me["yearStartAt"], me["yearCloseAt"]) { result.append(.init(label: "學年制", value: value)) }
            if let value = period(me["smsStartAt"], me["smsCloseAt"]) { result.append(.init(label: "學期制", value: value)) }
        case .car:
            if let value = period(me["startAt"], me["closeAt"]) { result.append(.init(label: "申請登記", value: value)) }
            let lottery = ParkingTime.day(me["lotteryAt"])
            if !lottery.isEmpty { result.append(.init(label: "抽籤", value: lottery)) }
            if let value = period(initial["yearStartAt"], initial["yearCloseAt"]) {
                result.append(.init(label: "租用期間", value: value))
            }
        }
        return result
    }

    private static func rates(_ kind: ParkingKind, _ rates: [String: Any]) -> [ParkingRate] {
        let keys: [(String, String)] = switch kind {
        case .scooter: [
            ("yearAmount", "學年制"), ("smsAmount", "學期制"),
            ("middleYearAmount", "學年制（中低收入戶）"), ("middleSmsAmount", "學期制（中低收入戶）"),
            ("lowYearAmount", "學年制（低收入戶）"), ("lowSmsAmount", "學期制（低收入戶）"),
        ]
        case .car: [("monthAmount", "月制"), ("yearAmount", "年制")]
        }
        return keys.compactMap { key, label in
            ParkingJSON.number(rates[key]).map { ParkingRate(label: label, amount: Int($0.rounded())) }
        }
    }
}

/// 車位上的一個按鈕：voucher（繳費單）、renew（續約）、vehicleChange（車籍變更）、refund（退租）。
nonisolated struct ParkingAction: Hashable, Sendable {
    let enabled: Bool
    let reason: String
    let url: String

    init(json: [String: Any]) {
        enabled = ParkingJSON.isTrue(json["enabled"])
        reason = ParkingJSON.text(json["reason"])
        url = ParkingJSON.text(json["url"])
    }

    /// 只接受停車系統站內的相對路徑，不接受完整網址或 `//host`、`/\host` 這類協定相對路徑。
    var usable: Bool { enabled && ParkingText.isSitePath(url) }
}

nonisolated struct ParkingVehicle: Hashable, Sendable {
    /// 卡片上按鈕的順序與文字。
    static let actionOrder: [(key: String, label: String, symbol: String)] = [
        ("voucher", "繳費單", "doc.text"),
        ("renew", "續約", "arrow.clockwise"),
        ("vehicleChange", "車籍變更", "arrow.left.arrow.right"),
        ("refund", "退租", "rectangle.portrait.and.arrow.right"),
    ]

    let kind: ParkingKind
    let plate: String
    let color: String
    let rentKind: String
    let rentType: String
    let starts: String
    let closes: String
    let status: String
    let statusLabel: String
    let amount: Int?
    let payment: String
    let paidAt: String
    let memo: String
    let canModify: Bool
    let canCancel: Bool
    let actions: [String: ParkingAction]
    let changes: [ParkingLabeledValue]

    init(kind: ParkingKind, json: [String: Any]) {
        self.kind = kind
        plate = ParkingJSON.text(json["carNumber"])
        color = ParkingJSON.text(json["carColor"])
        let rawKind = ParkingJSON.text(json["rentKind"])
        let kinds = kind == .scooter ? ["年": "學年制", "學期": "學期制"] : ["年": "年制", "月": "月制"]
        rentKind = kinds[rawKind] ?? rawKind
        rentType = ParkingJSON.text(json["rentType"])
        starts = ParkingJSON.text(json["rentStartAt"])
        closes = ParkingJSON.text(json["rentCloseAt"])
        status = ParkingJSON.text(json["status"])
        statusLabel = ParkingJSON.text(json["statusLabel"])
        amount = ParkingJSON.number(json["amount"]).map { Int($0.rounded()) }
        payment = [ParkingJSON.text(json["discountName"]), ParkingJSON.text(json["paymentLabel"])]
            .first { !$0.isEmpty } ?? ""
        paidAt = ParkingTime.day(json["paymentTime"])
        memo = ParkingJSON.text(json["memo"])
        canModify = ParkingJSON.isTrue(json["canModifyApplication"])
        canCancel = ParkingJSON.isTrue(json["canCancelApplication"])
        var actions: [String: ParkingAction] = [:]
        for (key, value) in ParkingJSON.map(json["actions"]) {
            if let value = value as? [String: Any] { actions[key] = ParkingAction(json: value) }
        }
        self.actions = actions
        changes = ParkingJSON.map(json["subApplications"]).keys.sorted().compactMap { key in
            guard let value = ParkingJSON.map(json["subApplications"])[key] as? [String: Any] else { return nil }
            return ParkingLabeledValue(label: key == "refund" ? "退租申請" : "車籍變更",
                                       value: ParkingJSON.text(value["statusLabel"]))
        }
    }

    var period: String {
        let start = ParkingTime.day(starts), end = ParkingTime.day(closes)
        return start.isEmpty && end.isEmpty ? "" : "\(start)～\(end)"
    }

    /// 使用中顯示「還剩 N 天」，和校方卡片一樣；待生效另外標示。
    func daysLeft(now: Date) -> String {
        if status == "pending-start" { return "待生效" }
        guard ["active", "expiring"].contains(status), let end = ParkingTime.instant(closes) else { return "" }
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return "" }
        // 不滿一天也算一天，最後一天不會出現「還剩 0 天」。
        return "還剩 \(Int((seconds / 86_400).rounded(.up))) 天"
    }

    /// 退件時校方把原因放在 memo。
    var rejection: String { status == "rejected" ? memo : "" }

    /// 可以按的按鈕：只有站內路徑。續約先經過管理辦法頁。
    var usableActions: [ParkingActionItem] {
        Self.actionOrder.compactMap { item in
            guard let action = actions[item.key], action.usable else { return nil }
            return ParkingActionItem(label: item.label, symbol: item.symbol,
                                     path: item.key == "renew" ? kind.throughRules(action.url) : action.url)
        }
    }

    /// 停用中但校方有說明原因的按鈕，讓使用者知道為什麼不能按。
    var disabledReasons: [ParkingLabeledValue] {
        Self.actionOrder.compactMap { item in
            guard let action = actions[item.key], !action.enabled, !action.reason.isEmpty else { return nil }
            return ParkingLabeledValue(label: item.label, value: action.reason)
        }
    }

    var modifyTitle: String? {
        switch (canModify, canCancel) {
        case (true, true): "修改或取消申請"
        case (true, false): "修改申請"
        case (false, true): "取消申請"
        case (false, false): nil
        }
    }

    enum Tone: Sendable { case success, warning, accent, error, neutral }

    var tone: Tone {
        switch status {
        case "active": .success
        case "expiring", "pending-payment": .warning
        case "pending-start", "pending-lottery", "reviewing": .accent
        case "rejected": .error
        default: .neutral
        }
    }
}

nonisolated struct ParkingActionItem: Hashable, Sendable {
    let label: String
    let symbol: String
    let path: String
}

nonisolated struct ParkingRecord: Hashable, Sendable {
    let plate: String
    let rentType: String
    let result: String
    let period: String

    init(json: [String: Any]) {
        plate = ParkingJSON.text(json["carNumber"])
        rentType = ParkingJSON.text(json["rentType"])
        let verify = ParkingJSON.text(json["verifyStatusLabel"])
        result = verify.isEmpty ? ParkingJSON.text(json["statusLabel"]) : verify
        period = [ParkingTime.day(json["rentStartAt"]), ParkingTime.day(json["rentCloseAt"])]
            .filter { !$0.isEmpty }.joined(separator: "～")
    }

    var title: String { [plate, rentType].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// 校方的時間沒有時區，一律是台北時間。
nonisolated enum ParkingTime {
    static let taipei = TimeZone(identifier: "Asia/Taipei")!

    /// `2026-08-05T00:00:00` → `2026/08/05`。
    static func day(_ value: Any?) -> String {
        let text = ParkingJSON.text(value)
        guard let match = text.firstMatch(of: /^(\d{4})-(\d{2})-(\d{2})/) else { return "" }
        return "\(match.1)/\(match.2)/\(match.3)"
    }

    static func instant(_ value: String) -> Date? {
        guard let match = value.firstMatch(of: /^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2}))?)?/) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = taipei
        return calendar.date(from: DateComponents(
            year: Int(match.1), month: Int(match.2), day: Int(match.3),
            hour: match.4.flatMap { Int($0) } ?? 0, minute: match.5.flatMap { Int($0) } ?? 0,
            second: match.6.flatMap { Int($0) } ?? 0))
    }
}

nonisolated enum ParkingText {
    /// 和 JavaScript `encodeURIComponent` 相同的保留字元。
    static func encodeComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        allowed.insert(charactersIn: "-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// 停車系統站內路徑：以單一 `/` 開頭，不是 `//host` 或 `/\host`。
    static func isSitePath(_ value: String) -> Bool {
        guard value.hasPrefix("/"), value.count > 0 else { return false }
        let second = value.dropFirst().first
        return second != "/" && second != "\\"
            && !value.contains(where: { $0.isNewline || $0 == "\t" })
    }

    /// 金額千分位：2000 → 2,000。
    static func money(_ amount: Int) -> String {
        let digits = String(abs(amount))
        var groups: [Substring] = []
        var end = digits.endIndex
        while end > digits.startIndex {
            let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
            groups.insert(digits[start..<end], at: 0)
            end = start
        }
        return (amount < 0 ? "-" : "") + groups.joined(separator: ",")
    }

    /// 申請須知：汽車是 HTML 富文字，機車是「一、二、」接在一起的純文字；都轉成一行一點。
    static func memo(_ html: String) -> String {
        var count = 0
        var text = ""
        var rest = html[...]
        while let match = rest.firstMatch(of: /(?i)<li[^>]*>/) {
            count += 1
            text += rest[..<match.range.lowerBound] + "\n\(count). "
            rest = rest[match.range.upperBound...]
        }
        text += rest
        text = text.replacing(/(?i)<br\s*\/?>|<\/p>|<\/div>/, with: "\n")
        text = text.replacing(/<[^>]+>/, with: "")
        for (entity, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        // 「一、…二、…」接在同一行時，在每個「二、」到「十、」前斷行。
        let numerals: Set<Character> = ["二", "三", "四", "五", "六", "七", "八", "九", "十"]
        let characters = Array(text)
        var split = ""
        for (index, character) in characters.enumerated() {
            if index > 0, characters[index - 1] != "\n", numerals.contains(character),
               index + 1 < characters.count, characters[index + 1] == "、" {
                split.append("\n")
            }
            split.append(character)
        }
        text = split
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacing(/[ \t　]+/, with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

/// `JSONSerialization` 結果的寬鬆讀取，和 Android 版相同：缺欄位、`null` 與字串 `"null"` 都當空白。
nonisolated enum ParkingJSON {
    static func map(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    static func list(_ value: Any?) -> [Any] { value as? [Any] ?? [] }

    static func isBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// 只有 JSON 的 `true` 算數，數字 1 或字串都不算。
    static func isTrue(_ value: Any?) -> Bool { isBoolean(value) && (value as? NSNumber)?.boolValue == true }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !isBoolean(value) else { return nil }
        return number.doubleValue
    }

    static func int(_ value: Any?) -> Int { number(value).map { Int($0.rounded()) } ?? 0 }

    static func text(_ value: Any?) -> String {
        let text: String
        switch value {
        case let value as String: text = value
        case let value as NSNumber where !isBoolean(value): text = value.stringValue
        case let value as NSNumber: text = value.boolValue ? "true" : "false"
        default: text = ""
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased() == "null" ? "" : trimmed
    }
}

/// 校方停車網頁可以開的範圍。
nonisolated enum ParkingWebPolicy {
    static let host = "ccsys1.niu.edu.tw"

    enum Decision: Equatable, Sendable { case allow, openExternally, cancel }

    /// 只允許 https 的 ccsys1 `/ParkingV2/`（路徑不分大小寫），不帶帳密、不改連接埠。
    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == host,
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return url.path.lowercased().hasPrefix("/parkingv2/")
    }

    /// 停車頁自己產生的空白頁或 blob 下載（例如繳費單 PDF）留在 WebView。
    static func isPageInternal(_ url: URL) -> Bool {
        let text = url.absoluteString.lowercased()
        return text == "about:blank" || text == "about:srcdoc" || text.hasPrefix("blob:https://\(host)/")
    }

    /// 使用者點的站外 https 連結交給系統瀏覽器，其餘一律擋下。
    static func decision(for url: URL, userInitiated: Bool) -> Decision {
        if isAllowed(url) || isPageInternal(url) { return .allow }
        if userInitiated, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil {
            return .openExternally
        }
        return .cancel
    }

    /// 停車系統被導到 SSO 登入頁：一次性登入已失效，要回到 App 重新開啟。
    static func isSSOLogin(_ url: URL) -> Bool {
        guard url.host?.lowercased() == host else { return false }
        let path = url.path.lowercased()
        return path == "/sso" || path.hasPrefix("/sso/")
    }

    /// `https://ccsys1.niu.edu.tw/ParkingV2/login?guid=…&returnUrl=<站內路徑>`；網頁換到登入後自己導過去。
    static func entryURL(guid: String, returnPath: String) -> URL? {
        guard ParkingText.isSitePath(returnPath), !guid.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/ParkingV2/login"
        components.percentEncodedQuery = "guid=\(ParkingText.encodeComponent(guid))&returnUrl=\(ParkingText.encodeComponent(returnPath))"
        return components.url
    }
}

nonisolated enum ParkingError: Error, Equatable, Sendable {
    /// 停車系統查無這個帳號（`SSO_ACCOUNT_NOT_FOUND`／`USER_NOT_FOUND_IN_DB`）。
    case accountNotFound
    /// sso-exchange 沒有設定 `pms_auth`。
    case signInIncomplete
    /// 停車系統的登入已過期。
    case sessionExpired
    case invalidResponse
    case server(Int)
}
