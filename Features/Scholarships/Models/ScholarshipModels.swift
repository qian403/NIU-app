import Foundation

/// 獎助學金列表（SGM2015_01）的一列。欄位文字保留校方原文。
nonisolated struct Scholarship: Identifiable, Equatable, Sendable {
    nonisolated struct Link: Equatable, Hashable, Sendable {
        let label: String
        let url: URL
    }

    let id: Int
    let category: String
    let identities: [String]
    let name: String
    let amount: String
    let eligibility: String
    let documents: String
    let notes: String
    let period: String
    let links: [Link]
    /// 第一天的台北 0 點。
    let opens: Date?
    /// 最後一天算整天，所以是最後一天隔天的台北 0 點。
    let closes: Date?

    init(id: Int, json: [String: Any]) {
        self.id = id
        category = Self.text(json["分類"])
        identities = Self.text(json["身分條件"])
            .split(whereSeparator: { ",，、".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        name = Self.text(json["獎助學金名稱"])
        amount = Self.text(json["金額"])
        eligibility = Self.text(json["申請資格"])
        documents = Self.text(json["應繳資料"])
        notes = Self.text(json["注意事項"])
        period = Self.text(json["申請期限"])
        var seen = Set<URL>()
        links = (json["links"] as? [[String: Any]] ?? []).compactMap { link in
            let label = Self.text(link["label"])
            guard !label.isEmpty, let url = ScholarshipRules.publicLink(Self.text(link["url"])),
                  seen.insert(url).inserted else { return nil }
            return Link(label: label, url: url)
        }
        let days = ScholarshipRules.days(in: period)
        opens = days.first
        closes = days.count > 1 ? days.last.flatMap { ScholarshipRules.calendar.date(byAdding: .day, value: 1, to: $0) } : nil
    }

    /// 校方有些列沒有填名稱。
    var title: String { name.isEmpty ? "（學校未填名稱）" : name }

    func status(at now: Date) -> ScholarshipStatus {
        if let closes, now >= closes { return .closed }
        if let opens, now < opens { return .upcoming }
        if opens == nil && closes == nil { return .unknown }
        return .open
    }

    /// 受理中且一週內截止。
    func closesSoon(at now: Date) -> Bool {
        guard status(at: now) == .open, let closes else { return false }
        return closes.timeIntervalSince(now) < 7 * 86400
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return ([name, category, eligibility, documents, notes] + identities)
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func text(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        let text = "\(value)".replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.lowercased() == "null" ? "" : text
    }
}

nonisolated enum ScholarshipStatus: Int, CaseIterable, Comparable, Sendable {
    case open, upcoming, unknown, closed

    var label: String {
        switch self {
        case .open: return "受理中"
        case .upcoming: return "即將開始"
        case .unknown: return "未提供期限"
        case .closed: return "已截止"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

nonisolated enum ScholarshipRules {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei") ?? .gmt
        calendar.locale = Locale(identifier: "zh_TW")
        return calendar
    }

    /// 期限裡每個 `YYYY/M/D` 的台北 0 點；不存在的日期（如 2/30）略過。
    static func days(in period: String) -> [Date] {
        let calendar = calendar
        return period.matches(of: #/(\d{4})/(\d{1,2})/(\d{1,2})/#).compactMap { match in
            guard let year = Int(match.output.1), let month = Int(match.output.2), let day = Int(match.output.3),
                  let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return parts.year == year && parts.month == month && parts.day == day ? date : nil
        }
    }

    /// 只收 https，且不帶帳密或特殊連接埠。
    static func publicLink(_ raw: String) -> URL? {
        guard raw.lowercased().hasPrefix("https://"), let url = URL(string: raw),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// 受理中最早截止的在前，接著即將開始（越快開始越前），未提供期限，最後是已截止（最近截止的在前）。
    static func sorted(_ items: [Scholarship], now: Date) -> [Scholarship] {
        items.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            let sx = x.status(at: now), sy = y.status(at: now)
            if sx != sy { return sx < sy }
            let dx = sx == .upcoming ? x.opens : x.closes
            let dy = sy == .upcoming ? y.opens : y.closes
            switch (dx, dy) {
            case let (dx?, dy?) where dx != dy: return sx == .closed ? dx > dy : dx < dy
            case (nil, _?): return false
            case (_?, nil): return true
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// 什麼時候可以申請，用詞與「即將截止」一致，例如「2/3（三）24:00 截止 · 剩 2 天」。
    static func when(_ item: Scholarship, now: Date) -> String {
        switch item.status(at: now) {
        case .open:
            if let closes = item.closes { return "\(deadline(closes, now: now)) 截止 · \(countdown(closes, now: now))" }
        case .upcoming:
            if let opens = item.opens { return "\(day(opens))開始受理" }
        case .closed:
            let last = item.period.split(separator: "~").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return "已於 \(last.isEmpty ? item.period : last) 截止"
        case .unknown:
            break
        }
        return item.period.isEmpty ? "未提供申請期限" : item.period
    }

    /// `closes` 是隔天 0 點，顯示成最後一天的 24:00。
    static func deadline(_ closes: Date, now: Date) -> String {
        let calendar = calendar
        let last = calendar.date(byAdding: .day, value: -1, to: closes) ?? closes
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: last).day ?? 0
        switch days {
        case 0: return "今天 24:00"
        case 1: return "明天（\(weekday(last))）24:00"
        default: return "\(day(last))24:00"
        }
    }

    /// 剩 3 小時、剩 2 天。
    static func countdown(_ closes: Date, now: Date) -> String {
        let span = max(closes.timeIntervalSince(now), 0)
        let minutes = Int(span / 60), hours = Int(span / 3600)
        return "剩 " + (hours < 1 ? "\(max(minutes, 1)) 分鐘" : hours < 48 ? "\(hours) 小時" : "\(Int(span / 86400)) 天")
    }

    /// 台北日期，例如 12/26（六）。
    static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)/\(parts.day ?? 0)（\(weekday(date))）"
    }

    private static func weekday(_ date: Date) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][(calendar.component(.weekday, from: date) - 1) % 7]
    }

    static func decodeList(_ json: String) throws -> [Scholarship] {
        guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { throw ScholarshipError.invalidResponse }
        return items.enumerated().map { Scholarship(id: $0.offset, json: $0.element) }
    }
}

// MARK: - 我的紀錄

/// 校方表格的一列，欄位順序與名稱照原樣保留，但不含學號、姓名與空欄。
nonisolated struct ScholarshipRecordRow: Identifiable, Equatable, Sendable {
    nonisolated struct Field: Equatable, Sendable {
        let label: String
        let value: String
    }

    let id: Int
    let fields: [Field]

    private static let hidden: Set<String> = ["學號", "姓名", ""]
    private static let titleKeys = ["獎助學金名稱", "申請補助項目", "減免類別", "學年期"]

    init?(id: Int, pairs: [[Any]]) {
        self.id = id
        fields = pairs.compactMap { pair in
            guard pair.count == 2 else { return nil }
            let label = Scholarship.text(pair[0]), value = Scholarship.text(pair[1])
            guard !Self.hidden.contains(label), !value.isEmpty else { return nil }
            return Field(label: label, value: value)
        }
        if fields.isEmpty { return nil }
    }

    var titleField: Field? {
        Self.titleKeys.lazy.compactMap { key in self.fields.first { $0.label == key } }.first ?? fields.first
    }

    var statusField: Field? {
        fields.first { $0 != titleField && ($0.label.contains("狀態") || $0.label.contains("結果")) }
    }

    func title(kind: ScholarshipRecordKind) -> String {
        guard let field = titleField else { return kind.title }
        return field.label == "學年期" ? "\(Self.term(field.value)) \(kind.title)" : field.value
    }

    /// 標題與狀態以外的欄位，學年期顯示成 115-1。
    var details: [Field] {
        let title = titleField, status = statusField
        return fields.filter { $0 != title && $0 != status }
            .map { $0.label.contains("學年期") ? Field(label: $0.label, value: Self.term($0.value)) : $0 }
    }

    /// 1151 → 115-1。
    static func term(_ value: String) -> String {
        guard value.count == 4, value.allSatisfy(\.isASCII), Int(value) != nil else { return value }
        return "\(value.prefix(3))-\(value.suffix(1))"
    }

    static func tone(_ status: String) -> ScholarshipRecordTone {
        if status.contains(#/不通過|未通過|未獲|不同意|放棄|逾時/#) { return .negative }
        if status.contains(#/通過|已獲|同意|核准/#) { return .positive }
        return .pending
    }

    static func decode(_ json: String) throws -> [ScholarshipRecordRow] {
        guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rows = object["rows"] as? [[[Any]]] else { throw ScholarshipError.invalidResponse }
        return rows.enumerated().compactMap { ScholarshipRecordRow(id: $0.offset, pairs: $0.element) }
    }
}

nonisolated enum ScholarshipRecordTone: Sendable { case positive, negative, pending }

/// 「我的紀錄」背後的三個校務系統頁面。
nonisolated enum ScholarshipRecordKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case applications, waivers, loans

    var id: String { rawValue }

    var title: String {
        switch self {
        case .applications: return "獎助學金申請"
        case .waivers: return "學雜費減免補助"
        case .loans: return "就學貸款"
        }
    }

    var emptyTitle: String {
        switch self {
        case .applications: return "目前沒有獎助學金申請紀錄"
        case .waivers: return "目前沒有減免補助申請紀錄"
        case .loans: return "目前沒有就學貸款申請紀錄"
        }
    }

    var systemImage: String {
        switch self {
        case .applications: return "doc.text"
        case .waivers: return "banknote"
        case .loans: return "building.columns"
        }
    }

    var target: URL {
        let path: String
        switch self {
        case .applications: path = "SGM/SGM20/SGM2050_01.aspx?progcd=SGM2050"
        case .waivers: path = "SAC/SAC50/SAC5020_01.aspx?progcd=SAC5020"
        case .loans: path = "SAC/SAC50/SAC5010_01.aspx?progcd=SAC5010"
        }
        return URL(string: "https://acade.niu.edu.tw/NIU/Application/\(path)")!
    }
}

nonisolated enum ScholarshipError: Error, Equatable {
    case sessionExpired
    case invalidResponse
    case unavailable
    case notPDF
    case tooLarge
}

nonisolated enum ScholarshipEndpoint {
    static let mainFrame = URL(string: "https://acade.niu.edu.tw/NIU/MainFrame.aspx")!
    static let list = URL(string: "https://acade.niu.edu.tw/NIU/Application/SGM/SGM20/SGM2015_01.aspx?progcd=SGM2015")!

    /// acade 上的檔案要用校務登入下載，其他公開網址交給系統瀏覽器。
    static func needsSchoolSignIn(_ url: URL) -> Bool {
        url.host?.lowercased() == "acade.niu.edu.tw"
    }

    /// 下載與轉址只能經過 acade／ccsys 的 https。
    static func allowsDownloadHop(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && ["acade.niu.edu.tw", "ccsys.niu.edu.tw"].contains(url.host?.lowercased() ?? "")
            && url.port == nil && url.user == nil && url.password == nil
    }

    /// 讀取時隱藏 WebView 可停留的頁面。
    static func allowsPageNavigation(_ url: URL) -> Bool {
        (url.scheme?.lowercased() == "https" && url.host?.lowercased() == "acade.niu.edu.tw")
            || isLegacyPortalLanding(url) || url.absoluteString == "about:blank"
    }

    static func isLegacyPortalLanding(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "ccsys.niu.edu.tw"
            && ["/sso/std002.aspx", "/sso/stdmain.aspx"].contains(url.path.lowercased())
    }

    /// 下載途中被導到的登入、登出或逾時頁（與 SSOGUIDBridge.isSessionExpiredURL 同義，但不需主執行緒）。
    static func isSignInPage(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix("/timeoutpage.aspx") || path.hasSuffix("/default.aspx") || path.hasSuffix("/logout.aspx")
            || path.hasSuffix("/account/login") || path == "/sso/login"
            || (path.hasSuffix("/login.aspx") && !hasGUID(url))
    }

    /// `Login.aspx?GUID=` 是登入入口，不是登入失效。
    static func hasGUID(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains { $0.name.caseInsensitiveCompare("guid") == .orderedSame && !($0.value ?? "").isEmpty } ?? false
    }

    static func isCookieDomain(_ domain: String) -> Bool {
        ["acade.niu.edu.tw", ".acade.niu.edu.tw", "ccsys.niu.edu.tw", ".ccsys.niu.edu.tw", ".niu.edu.tw"]
            .contains(domain.lowercased())
    }

    static let downloadSizeLimit = 20 * 1024 * 1024

    static func isPDF(status: Int, mimeType: String?, data: Data) -> Bool {
        status == 200 && mimeType?.lowercased() == "application/pdf"
            && data.count <= downloadSizeLimit && data.starts(with: Data("%PDF-".utf8))
    }
}

// MARK: - 校務系統頁面腳本（與 Android 版相同的讀法）

nonisolated enum ScholarshipPageScript {
    /// SGM2015_01 的 #DataGrid：每列一項獎助學金，最後一欄是相關檔案與網站。
    static let listExtract = #"""
    (() => {
      const docs = [];
      function collect(w) { try { docs.push(w.document); for (let i = 0; i < w.frames.length; i++) collect(w.frames[i]); } catch (_) {} }
      collect(window);
      const doc = docs.find(d => d.location.hostname === 'acade.niu.edu.tw' &&
        d.location.pathname.toLowerCase().endsWith('/sgm2015_01.aspx') && d.getElementById('DataGrid'));
      if (!doc || doc.readyState !== 'complete') return null;
      const clean = v => String(v ?? '').replace(/\u00a0/g, ' ').replace(/[ \t]+/g, ' ').replace(/\s*\n\s*/g, '\n').trim();
      const grid = doc.getElementById('DataGrid');
      const rows = [...grid.rows];
      const header = rows.find(r => r.querySelector('th'));
      if (!header) return null;
      const headings = [...header.cells].map(c => clean(c.innerText));
      if (!['獎助學金名稱', '申請期限'].every(h => headings.includes(h))) return null;
      const files = headings.findIndex(h => h.startsWith('相關'));
      const list = rows.filter(r => r !== header && r.cells.length === headings.length).map(r => {
        const item = {};
        headings.forEach((h, i) => { if (i !== files) item[h] = clean(r.cells[i].innerText); });
        item.links = files < 0 ? [] : [...r.cells[files].querySelectorAll('a[href]')]
          .map(a => ({label: clean(a.innerText), url: a.href}))
          .filter(l => l.label && /^https:\/\//.test(l.url));
        return item;
      }).filter(i => Object.values(i).some(v => typeof v === 'string' && v));
      return JSON.stringify({items: list});
    })()
    """#

    /// 清空學年後按一次頁面自己的查詢，讓每個學年都列出。查詢可能整頁重載，
    /// 所以「已查詢」記在 sessionStorage；查詢後頁面穩定才算準備好。
    static let recordsPrepare = #"""
    (() => {
      const d = document;
      if (!/\/(sgm2050|sac5020|sac5010)_01\.aspx$/i.test(location.pathname)) return false;
      if (d.readyState !== 'complete') return false;
      const key = 'niuRecordsQueried:' + location.pathname.toLowerCase();
      const at = Number(sessionStorage.getItem(key) || 0);
      if (!at) {
        const button = d.getElementById('QUERY_BTN1');
        if (!button || button.disabled) return false;
        for (const id of ['Q_AYEAR', 'Q_APP_AYEAR', 'Q_SMS', 'Q_APP_SMS']) {
          const field = d.getElementById(id);
          if (field) field.value = '';
        }
        sessionStorage.setItem(key, String(Date.now()));
        button.click();
        return false;
      }
      const manager = window.Sys?.WebForms?.PageRequestManager?.getInstance();
      return !manager?.get_isInAsyncPostBack() && Date.now() - at > 1500;
    })()
    """#

    /// 查詢後的表格，每列是依欄位順序排列的 [欄名, 內容]。
    /// Android 版輸出物件；這裡改成陣列，因為 iOS 解析 JSON 物件不保留欄位順序。
    static let recordsExtract = #"""
    (() => {
      const d = document;
      if (!/\/(sgm2050|sac5020|sac5010)_01\.aspx$/i.test(location.pathname)) return null;
      if (!sessionStorage.getItem('niuRecordsQueried:' + location.pathname.toLowerCase())) return null;
      const clean = v => String(v ?? '').replace(/\u00a0/g, ' ').replace(/\s+/g, ' ').trim();
      const grid = d.getElementById('DataGrid');
      if (!grid) return JSON.stringify({rows: []});
      const rows = [...grid.rows];
      const header = rows.find(r => r.querySelector('th'));
      if (!header) return JSON.stringify({rows: []});
      const headings = [...header.cells].map(c => clean(c.innerText));
      const list = rows.filter(r => r !== header && r.cells.length === headings.length)
        .map(r => headings.map((h, i) => [h, clean(r.cells[i].innerText)]))
        .filter(r => r.some(([, v]) => v && v !== '查無符合資料!!'));
      return JSON.stringify({rows: list});
    })()
    """#

    /// 在每個同源 frame 裡執行，回傳第一個有值的結果。
    static func inFrames(_ script: String) -> String {
        let literal = (try? JSONSerialization.data(withJSONObject: script, options: [.fragmentsAllowed]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "''"
        return """
        (() => {
          function run(w) { try { const value = w.eval(\(literal)); if (value) return value; for (let i = 0; i < w.frames.length; i++) { const result = run(w.frames[i]); if (result) return result; } } catch (_) {} return null; }
          return run(window);
        })()
        """
    }
}
