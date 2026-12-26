import Foundation

// MARK: - 解析與驗證

nonisolated enum CoursePlannerDataError: Error, Equatable, Sendable {
    case offline
    case timedOut
    case http(Int)
    /// 格式不符：schemaVersion、學期、節次或課程欄位不對。
    case invalid(String)
    case network

    var message: String {
        switch self {
        case .offline: "目前沒有網路連線。"
        case .timedOut: "連線逾時，請稍後再試。"
        case let .http(status): "伺服器暫時無法回應（HTTP \(status)）。"
        case .invalid: "下載的課程資料格式不符，沒有更新。"
        case .network: "暫時無法連線到課程資料。"
        }
    }

    static func from(_ error: Error) -> CoursePlannerDataError {
        if let error = error as? CoursePlannerDataError { return error }
        if error is DecodingError { return .invalid("decoding") }
        guard let error = error as? URLError else { return .network }
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut: return .timedOut
        default: return .network
        }
    }
}

nonisolated struct CoursePlannerIndexEntry: Equatable, Sendable {
    let term: String
    let path: String
}

nonisolated enum CoursePlannerDecoder {
    /// 最新（學期代碼最大）且路徑合法的學期。
    static func latestTerm(fromIndex data: Data) throws -> CoursePlannerIndexEntry {
        let index = try JSONDecoder().decode(RawIndex.self, from: data)
        guard index.schemaVersion == CoursePlannerSource.schemaVersion else { throw CoursePlannerDataError.invalid("schemaVersion") }
        let terms = (index.terms ?? []).compactMap(\.value).filter {
            CoursePlannerRules.isTerm($0.term) && CoursePlannerSource.termURL(path: $0.path) != nil
        }
        guard let latest = terms.max(by: { $0.term < $1.term }) else { throw CoursePlannerDataError.invalid("terms") }
        return CoursePlannerIndexEntry(term: latest.term, path: latest.path)
    }

    /// 驗證整份學期檔；`expectedTerm` 為 nil 時（讀快取）只檢查形狀。
    /// 個別壞掉的課略過，但超過一半是壞的就當整份格式不符。
    static func catalog(from data: Data, expectedTerm: String?) throws -> CourseCatalog {
        let raw = try JSONDecoder().decode(RawCatalog.self, from: data)
        guard raw.schemaVersion == CoursePlannerSource.schemaVersion else { throw CoursePlannerDataError.invalid("schemaVersion") }
        guard CoursePlannerRules.isTerm(raw.term) else { throw CoursePlannerDataError.invalid("term") }
        if let expectedTerm, raw.term != expectedTerm { throw CoursePlannerDataError.invalid("term mismatch") }

        var periods: [CoursePeriod] = []
        var periodIDs = Set<String>()
        for case let period? in (raw.periods ?? []).map(\.value) {
            guard !period.id.isEmpty, periodIDs.insert(period.id).inserted else { throw CoursePlannerDataError.invalid("periods") }
            periods.append(CoursePeriod(id: period.id, label: period.label.isEmpty ? period.id : period.label, time: period.time))
        }
        guard !periods.isEmpty else { throw CoursePlannerDataError.invalid("periods") }

        let rawCourses = raw.courses ?? []
        var seen = Set<String>()
        let courses: [PlannerCourse] = rawCourses.compactMap { item in
            guard let course = item.value, CoursePlannerRules.isCourseID(course.id), !course.name.isEmpty,
                  seen.insert(course.id).inserted else { return nil }
            let slots = course.slots.filter { (1...7).contains($0.day) && periodIDs.contains($0.period) }
                .map { CourseSlot(day: $0.day, period: $0.period, room: $0.room) }
            guard !slots.isEmpty else { return nil }
            return PlannerCourse(id: course.id, code: course.code, name: course.name, english: course.english,
                                 teacher: course.teacher, coTeachers: course.coTeachers, department: course.department,
                                 classes: course.classes, openTo: course.openTo, slots: slots, credits: course.credits,
                                 type: course.type, span: course.span, limit: course.limit, enrolled: course.enrolled,
                                 englishTaught: course.englishTaught, distance: course.distance, remark: course.remark,
                                 objective: course.objective, prerequisite: course.prerequisite)
        }
        guard !courses.isEmpty, courses.count * 2 >= rawCourses.count else { throw CoursePlannerDataError.invalid("courses") }
        return CourseCatalog(term: raw.term, generatedAt: parseDate(raw.generatedAt), periods: periods, courses: courses)
    }

    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    // MARK: Raw JSON

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct RawIndex: Decodable {
        let schemaVersion: Int?
        let terms: [Lossy<RawIndexTerm>]?
    }

    private struct RawIndexTerm: Decodable {
        let term: String
        let path: String
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            term = container.text("term")
            path = try container.decode(String.self, forKey: AnyKey("path"))
        }
    }

    private struct RawCatalog: Decodable {
        let schemaVersion: Int?
        let term: String
        let generatedAt: String
        let periods: [Lossy<RawPeriod>]?
        let courses: [Lossy<RawCourse>]?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            schemaVersion = try? container.decodeIfPresent(Int.self, forKey: AnyKey("schemaVersion"))
            term = container.text("term")
            generatedAt = container.text("generatedAt")
            periods = try? container.decodeIfPresent([Lossy<RawPeriod>].self, forKey: AnyKey("periods"))
            courses = try? container.decodeIfPresent([Lossy<RawCourse>].self, forKey: AnyKey("courses"))
        }
    }

    private struct RawPeriod: Decodable {
        let id: String, label: String, time: String
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            id = container.text("id")
            label = container.text("label")
            time = container.text("time")
        }
    }

    private struct RawSlot: Decodable {
        let day: Int, period: String, room: String
        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            day = try container.decode(Int.self)
            if let text = try? container.decode(String.self) {
                period = text
            } else {
                period = String(try container.decode(Int.self))
            }
            room = ((try? container.decode(String.self)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct RawCourse: Decodable {
        let id, code, name, english, teacher, coTeachers, department: String
        let classes, openTo: [String]
        let slots: [RawSlot]
        let credits: Double?
        let type, span: String
        let limit, enrolled: Int?
        let englishTaught, distance: Bool
        let remark, objective, prerequisite: String

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.text("id")
            code = c.text("code")
            name = c.text("name")
            english = c.text("english")
            teacher = c.text("teacher")
            coTeachers = c.text("coTeachers")
            department = c.text("department")
            classes = c.texts("classes")
            openTo = c.texts("openTo")
            slots = ((try? c.decodeIfPresent([Lossy<RawSlot>].self, forKey: AnyKey("slots"))) ?? []).compactMap(\.value)
            credits = (try? c.decodeIfPresent(Double.self, forKey: AnyKey("credits"))).flatMap { $0 }
            type = c.text("type")
            span = c.text("span")
            limit = (try? c.decodeIfPresent(Int.self, forKey: AnyKey("limit"))).flatMap { $0 }
            enrolled = (try? c.decodeIfPresent(Int.self, forKey: AnyKey("enrolled"))).flatMap { $0 }
            englishTaught = (try? c.decodeIfPresent(Bool.self, forKey: AnyKey("englishTaught"))) == true
            distance = (try? c.decodeIfPresent(Bool.self, forKey: AnyKey("distance"))) == true
            remark = c.text("remark")
            objective = c.text("objective")
            prerequisite = c.text("prerequisite")
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

nonisolated private extension KeyedDecodingContainer {
    /// 字串或數字都收，前後空白去掉；缺欄位或 null 是空字串。
    func text(_ name: String) -> String {
        guard let key = Key(stringValue: name) else { return "" }
        if let text = try? decodeIfPresent(String.self, forKey: key) { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = try? decodeIfPresent(Int.self, forKey: key) { return String(number) }
        return ""
    }

    func texts(_ name: String) -> [String] {
        guard let key = Key(stringValue: name),
              let values = try? decodeIfPresent([String?].self, forKey: key) else { return [] }
        return values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

// MARK: - 下載與快取

nonisolated protocol CoursePlannerFetching: Sendable {
    /// 回傳內容與 HTTP 狀態碼。
    func data(from url: URL) async throws -> (Data, Int)
}

nonisolated final class CoursePlannerHTTPFetcher: CoursePlannerFetching {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    @concurrent
    func data(from url: URL) async throws -> (Data, Int) {
        let (data, response) = try await session.data(from: url)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// 上次驗證通過的學期檔副本（公開資料，不含帳號）。只有新資料驗證成功才會覆寫。
nonisolated struct CoursePlannerCache: Sendable {
    let fileURL: URL

    static var live: CoursePlannerCache {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return CoursePlannerCache(fileURL: base.appendingPathComponent("CoursePlanner/latest.json"))
    }

    func read() -> (data: Data, savedAt: Date?)? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let savedAt = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        return (data, savedAt)
    }

    func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic])
    }
}

nonisolated struct CoursePlannerSnapshot: Equatable, Sendable {
    let catalog: CourseCatalog
    /// 這份資料下載（存進裝置）的時間。
    let savedAt: Date?
}

nonisolated protocol CoursePlannerRepositoryProtocol: Sendable {
    func cached() async -> CoursePlannerSnapshot?
    func fetchLatest() async throws -> CoursePlannerSnapshot
}

nonisolated struct CoursePlannerRepository: CoursePlannerRepositoryProtocol {
    var fetcher: CoursePlannerFetching = CoursePlannerHTTPFetcher()
    var cache: CoursePlannerCache = .live
    var now: @Sendable () -> Date = { Date() }

    @concurrent
    func cached() async -> CoursePlannerSnapshot? {
        guard let stored = cache.read(),
              let catalog = try? CoursePlannerDecoder.catalog(from: stored.data, expectedTerm: nil) else { return nil }
        return CoursePlannerSnapshot(catalog: catalog, savedAt: stored.savedAt)
    }

    /// 正本連不上時改讀一次鏡像；兩邊都失敗就回報正本的錯誤。
    @concurrent
    func fetchLatest() async throws -> CoursePlannerSnapshot {
        do {
            let (data, catalog) = try await download()
            try Task.checkCancellation()
            // 寫不進快取只影響離線時能不能看，不影響這次顯示。
            try? cache.write(data)
            return CoursePlannerSnapshot(catalog: catalog, savedAt: now())
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw CoursePlannerDataError.from(error)
        }
    }

    private func download() async throws -> (Data, CourseCatalog) {
        do {
            return try await download(from: CoursePlannerSource.baseURL)
        } catch {
            try Task.checkCancellation()
            guard (error as? URLError)?.code != .cancelled else { throw error }
            switch CoursePlannerDataError.from(error) {
            case .timedOut, .http, .network: break
            case .offline, .invalid: throw error
            }
            guard let mirror = try? await download(from: CoursePlannerSource.legacyBaseURL) else {
                try Task.checkCancellation()
                throw error
            }
            // 鏡像可能較慢更新，不能蓋掉裝置上較新的資料。
            if let saved = await cached()?.catalog, Self.isNewer(saved, than: mirror.1) { throw error }
            return mirror
        }
    }

    private static func isNewer(_ lhs: CourseCatalog, than rhs: CourseCatalog) -> Bool {
        if lhs.term != rhs.term { return lhs.term > rhs.term }
        return (lhs.generatedAt ?? .distantPast) > (rhs.generatedAt ?? .distantPast)
    }

    /// 讀 index.json 找最新學期，再讀同一來源的學期檔。
    private func download(from base: URL) async throws -> (Data, CourseCatalog) {
        let entry = try CoursePlannerDecoder.latestTerm(fromIndex: try await get(base.appendingPathComponent("index.json")))
        guard let url = CoursePlannerSource.termURL(path: entry.path, base: base) else { throw CoursePlannerDataError.invalid("path") }
        let data = try await get(url)
        return (data, try CoursePlannerDecoder.catalog(from: data, expectedTerm: entry.term))
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, status) = try await fetcher.data(from: url)
        try Task.checkCancellation()
        guard (200..<300).contains(status) else { throw CoursePlannerDataError.http(status) }
        guard data.count <= 20 * 1024 * 1024 else { throw CoursePlannerDataError.invalid("size") }
        return data
    }
}

// MARK: - 試排

/// 每學期一個鍵，只存課程代碼（公開資料），不存任何帳號資訊。Android 與網頁版用同樣的鍵名。
@MainActor
final class CoursePlannerStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func key(_ term: String) -> String { "coursePlanner.\(term)" }

    func read(term: String) -> [String] {
        (defaults.stringArray(forKey: Self.key(term)) ?? []).filter(CoursePlannerRules.isCourseID)
    }

    func write(_ ids: [String], term: String) {
        guard CoursePlannerRules.isTerm(term) else { return }
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.key(term))
        } else {
            defaults.set(ids, forKey: Self.key(term))
        }
    }
}
