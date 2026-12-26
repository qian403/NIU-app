import Foundation

// 選課試排：下學期每門課的時間、教室與學分，排出不衝堂的課表。
// 資料格式見 NIU-Life/data 的 courses/README.md；規則改動時 iOS、Android 與網頁版要一起改。

/// 選課試排的課程資料來源。
///
/// 正本在 NIU-Life/data 的 `courses/`，Android 與網頁版讀同一份；其他程式都從這裡組網址。
nonisolated enum CoursePlannerSource {
    static let baseURL = URL(string: "https://api.niu-life.app/v1/courses/")!
    /// 舊版 App 讀的鏡像；只在 `baseURL` 連不上時使用。
    static let legacyBaseURL = URL(string: "https://raw.githubusercontent.com/windlessme/niu-app-android/main/course-data/")!
    /// 只接受這個版本的資料格式；格式改了要先更新 App。
    static let schemaVersion = 1

    /// index.json 內的學期檔路徑只能是 `base` 底下的相對路徑。
    static func termURL(path: String, base: URL = baseURL) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/_.-")
        guard !path.isEmpty, path.count <= 128, !path.hasPrefix("/"), !path.contains(".."), !path.contains("//"),
              path.hasSuffix(".json"), path.unicodeScalars.allSatisfy(allowed.contains),
              let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host,
              url.path.hasPrefix(base.path) else { return nil }
        return url
    }
}

nonisolated enum CoursePlannerRules {
    static let days = ["一", "二", "三", "四", "五", "六", "日"]
    /// 找課一次多列的門數。
    static let pageSize = 100
    static let timeZone = TimeZone(identifier: "Asia/Taipei")!

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func isTerm(_ text: String) -> Bool {
        text.count == 4 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 課程大綱代碼（PKNO），只看形狀：4–16 個大寫英文或數字。
    static func isCourseID(_ text: String) -> Bool {
        (4...16).contains(text.count) && text.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// 1152 → 115 學年度第 2 學期。
    static func termLabel(_ term: String) -> String {
        guard isTerm(term) else { return term }
        return "\(term.prefix(3)) 學年度第 \(term.suffix(1)) 學期"
    }

    /// 3 → "3"、1.5 → "1.5"。
    static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// 12/21 15:09（台北時間）。
    static func shortDateTime(_ date: Date) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%d/%d %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }
}

nonisolated struct CoursePeriod: Hashable, Sendable {
    let id: String
    let label: String
    let time: String

    /// 第一節 → 1、第A節 → A、特早課 → 早。
    var short: String { label == "特早課" ? "早" : id }
}

nonisolated struct CourseTime: Hashable, Sendable {
    let day: Int
    let period: String
}

nonisolated struct CourseSlot: Hashable, Sendable {
    let day: Int
    let period: String
    let room: String
}

nonisolated struct PlannerCourse: Identifiable, Equatable, Sendable {
    let id: String
    let code: String
    let name: String
    let english: String
    let teacher: String
    let coTeachers: String
    let department: String
    let classes: [String]
    let openTo: [String]
    let slots: [CourseSlot]
    let credits: Double?
    /// 必修、選修…
    let type: String
    let span: String
    let limit: Int?
    let enrolled: Int?
    let englishTaught: Bool
    let distance: Bool
    let remark: String
    let objective: String
    let prerequisite: String

    let times: Set<CourseTime>
    let rooms: [String]
    let isGeneral: Bool
    /// 搜尋用的小寫文字，解析時算好一次。
    let searchText: String

    init(id: String, code: String = "", name: String, english: String = "", teacher: String = "",
         coTeachers: String = "", department: String = "", classes: [String] = [], openTo: [String] = [],
         slots: [CourseSlot], credits: Double? = nil, type: String = "", span: String = "", limit: Int? = nil,
         enrolled: Int? = nil, englishTaught: Bool = false, distance: Bool = false, remark: String = "",
         objective: String = "", prerequisite: String = "") {
        self.id = id
        self.code = code
        self.name = name
        self.english = english
        self.teacher = teacher
        self.coTeachers = coTeachers
        self.department = department
        self.classes = classes
        self.openTo = openTo
        self.slots = slots
        self.credits = credits
        self.type = type
        self.span = span
        self.limit = limit
        self.enrolled = enrolled
        self.englishTaught = englishTaught
        self.distance = distance
        self.remark = remark
        self.objective = objective
        self.prerequisite = prerequisite
        times = Set(slots.map { CourseTime(day: $0.day, period: $0.period) })
        var seenRooms = Set<String>()
        rooms = slots.map(\.room).filter { !$0.isEmpty && seenRooms.insert($0).inserted }
        isGeneral = department.contains("通識") || classes.contains { $0.hasPrefix("通識") }
        searchText = ([name, english, teacher, coTeachers, code, department] + classes + openTo)
            .joined(separator: " ").lowercased()
    }

    /// 二 1-3、四 5-6，依資料內的節次順序。
    func timeText(_ periods: [CoursePeriod]) -> String {
        var order: [String: Int] = [:]
        for (index, period) in periods.enumerated() where order[period.id] == nil { order[period.id] = index }
        func short(_ id: String) -> String { periods.first { $0.id == id }?.short ?? id }
        var parts: [String] = []
        for day in 1...7 {
            let ids = Set(slots.filter { $0.day == day }.map(\.period))
                .sorted { (order[$0] ?? .max, $0) < (order[$1] ?? .max, $1) }
            guard !ids.isEmpty else { continue }
            var runs: [String] = []
            var start = 0
            for index in 1...ids.count {
                let broken = index == ids.count
                    || order[ids[index]] == nil || order[ids[index - 1]] == nil
                    || order[ids[index]]! != order[ids[index - 1]]! + 1
                guard broken else { continue }
                let first = short(ids[start]), last = short(ids[index - 1])
                runs.append(start == index - 1 ? first : "\(first)-\(last)")
                start = index
            }
            parts.append("\(CoursePlannerRules.days[day - 1]) \(runs.joined(separator: ","))")
        }
        return parts.joined(separator: "、")
    }

    /// 必修／選修／通識，給列表副標題用。
    var kindLabel: String { isGeneral ? "通識" : type }

    var creditsText: String? { credits.map { "\(CoursePlannerRules.number($0)) 學分" } }
}

nonisolated struct CoursePlannerFilter: Equatable, Sendable {
    /// 必修、選修、通識；nil 是全部。
    var kind: String?
    var day: Int?
    /// 只看和試排不衝堂的課。
    var freeOnly = false

    static let kinds: [String?] = [nil, "必修", "選修", "通識"]

    func accepts(_ course: PlannerCourse) -> Bool {
        if let day, !course.slots.contains(where: { $0.day == day }) { return false }
        switch kind {
        case nil: return true
        case "通識": return course.isGeneral
        case let kind?: return course.type == kind && !course.isGeneral
        }
    }
}

nonisolated struct CourseCatalog: Equatable, Sendable {
    /// 例如 1152：115 學年度第 2 學期。
    let term: String
    let generatedAt: Date?
    let periods: [CoursePeriod]
    let courses: [PlannerCourse]
    let byID: [String: PlannerCourse]

    init(term: String, generatedAt: Date?, periods: [CoursePeriod], courses: [PlannerCourse]) {
        self.term = term
        self.generatedAt = generatedAt
        self.periods = periods
        self.courses = courses
        var byID: [String: PlannerCourse] = [:]
        for course in courses where byID[course.id] == nil { byID[course.id] = course }
        self.byID = byID
    }

    static func == (lhs: CourseCatalog, rhs: CourseCatalog) -> Bool {
        lhs.term == rhs.term && lhs.generatedAt == rhs.generatedAt && lhs.periods == rhs.periods && lhs.courses == rhs.courses
    }

    var termLabel: String { CoursePlannerRules.termLabel(term) }

    /// 第 1–8 節一定顯示；特早課、第 9 節與夜間只在試排有課時顯示。
    func shownPeriods(for plan: [PlannerCourse]) -> [CoursePeriod] {
        let used = Set(plan.flatMap { $0.slots.map(\.period) })
        return periods.filter { period in
            if let number = Int(period.id), (1...8).contains(number) { return true }
            return used.contains(period.id)
        }
    }

    func search(_ query: String, filter: CoursePlannerFilter = .init(), busy: Set<CourseTime> = []) -> [PlannerCourse] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return courses.filter { course in
            words.allSatisfy { course.searchText.contains($0) }
                && filter.accepts(course)
                && (!filter.freeOnly || course.times.isDisjoint(with: busy))
        }
    }
}

nonisolated enum CoursePlannerMath {
    /// 兩門以上試排課程共用的時段。
    static func clashes(_ plan: [PlannerCourse]) -> [CourseTime: [PlannerCourse]] {
        var at: [CourseTime: [PlannerCourse]] = [:]
        for course in plan {
            for time in course.times { at[time, default: []].append(course) }
        }
        return at.filter { $0.value.count > 1 }
    }

    static func clashingIDs(_ plan: [PlannerCourse]) -> Set<String> {
        Set(clashes(plan).values.flatMap { $0.map(\.id) })
    }

    /// 和 `course` 衝堂的其他試排課程。
    static func clashes(of course: PlannerCourse, in plan: [PlannerCourse]) -> [PlannerCourse] {
        plan.filter { $0.id != course.id && !$0.times.isDisjoint(with: course.times) }
    }

    static func credits(_ plan: [PlannerCourse]) -> Double {
        plan.reduce(0) { $0 + ($1.credits ?? 0) }
    }

    /// 試排摘要：「2 門課・6 學分・2 門衝堂」。
    static func summary(_ plan: [PlannerCourse]) -> String {
        let clashing = clashingIDs(plan).count
        return "\(plan.count) 門課・\(CoursePlannerRules.number(credits(plan))) 學分" + (clashing == 0 ? "" : "・\(clashing) 門衝堂")
    }
}

// MARK: - 分享連結

/// `https://niu-life.app/plan?t=1152&c=A19S67YX.A19S6MQ0`，Android 與網頁版用同一種格式。
nonisolated struct PlannerShare: Equatable, Sendable {
    static let host = "niu-life.app"
    static let path = "/plan"
    static let maxCourses = 40

    let term: String
    let courseIDs: [String]

    init?(term: String, courseIDs: [String]) {
        guard CoursePlannerRules.isTerm(term), !courseIDs.isEmpty, courseIDs.count <= Self.maxCourses,
              courseIDs.allSatisfy(CoursePlannerRules.isCourseID) else { return nil }
        self.term = term
        self.courseIDs = courseIDs
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = Self.path
        components.queryItems = [URLQueryItem(name: "t", value: term),
                                 URLQueryItem(name: "c", value: courseIDs.joined(separator: "."))]
        return components.url!
    }

    /// 只收 https://niu-life.app/plan、4 位數學期與大寫英數代碼；其他一律不是試排連結。
    init?(url: URL) {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == Self.host,
              url.user == nil, url.password == nil, url.port == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        guard segments == ["plan"] else { return nil }
        let items = components.queryItems ?? []
        let term = items.first { $0.name == "t" }?.value ?? ""
        let ids = (items.first { $0.name == "c" }?.value ?? "").split(separator: ".").map(String.init)
        self.init(term: term, courseIDs: ids)
    }

    init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let url = URL(string: trimmed) else { return nil }
        self.init(url: url)
    }
}

nonisolated enum PlannerImportMode: Sendable {
    case replace, merge

    /// 合併時保留原本順序，只把沒有的課接在後面。
    func apply(current: [String], incoming: [String]) -> [String] {
        var seen = Set<String>()
        let unique = incoming.filter { seen.insert($0).inserted }
        switch self {
        case .replace: return unique
        case .merge:
            let existing = Set(current)
            return current + unique.filter { !existing.contains($0) }
        }
    }
}

/// 分享來的試排比對目前課程資料後的結果。
nonisolated enum PlannerImportCheck: Equatable, Sendable {
    case ready(PlannerImportCandidate)
    case otherTerm(shared: String, current: String)
    case nothingKnown

    static func check(_ share: PlannerShare, against catalog: CourseCatalog) -> PlannerImportCheck {
        guard share.term == catalog.term else { return .otherTerm(shared: share.term, current: catalog.term) }
        var seen = Set<String>()
        let unique = share.courseIDs.filter { seen.insert($0).inserted }
        let known = unique.filter { catalog.byID[$0] != nil }
        guard !known.isEmpty else { return .nothingKnown }
        return .ready(PlannerImportCandidate(term: share.term, known: known, missing: unique.count - known.count))
    }

    var message: String? {
        switch self {
        case .ready: nil
        case let .otherTerm(shared, current):
            "這份試排是\(CoursePlannerRules.termLabel(shared))的，和目前的課程資料（\(CoursePlannerRules.termLabel(current))）不同。"
        case .nothingKnown: "找不到這份試排裡的課程。"
        }
    }
}

nonisolated struct PlannerImportCandidate: Identifiable, Equatable, Sendable {
    var id: String { term + ":" + known.joined(separator: ".") }
    let term: String
    let known: [String]
    /// 已經不在課程資料裡的門數。
    let missing: Int
}

// MARK: - 課程大綱

nonisolated enum CoursePlannerSyllabus {
    /// 校方課程大綱頁，經 outside.aspx 免登入開啟；mainPage 是路徑的 UTF-16LE base64。
    static func url(for id: String) -> URL? {
        guard CoursePlannerRules.isCourseID(id) else { return nil }
        let page = "/Application/TKE/PRG/PRG1100_02.aspx?OP=Y&PKNO=\(id)"
        var bytes: [UInt8] = []
        for unit in page.utf16 {
            bytes.append(UInt8(unit & 0xff))
            bytes.append(UInt8(unit >> 8))
        }
        // base64 的 + 不編碼會被伺服器當成空白，所以 + / = 都要編碼。
        let value = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: "/", with: "%2F")
            .replacingOccurrences(of: "=", with: "%3D")
        return URL(string: "https://acade.niu.edu.tw/NIU/outside.aspx?mainPage=\(value)")
    }
}
