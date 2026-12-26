#!/usr/bin/env python3
"""選課試排：把正式的模型、資料驗證、下載快取與 ViewModel 加上測試替身編譯執行（TZ=UTC，不連網路）。

用法：python3 scripts/check-course-planner.py [--real-data DIR]
--real-data 指向已下載的 index.json 與 terms/<學期>.json（或同層的 <學期>.json），只做解析檢查。
"""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--real-data", help="已下載的公開課程資料目錄（離線解析）")
args = parser.parse_args()

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "Features/CoursePlanner"
SOURCES = [BASE / "Models/CoursePlannerModels.swift", BASE / "Services/CoursePlannerRepository.swift",
           BASE / "ViewModels/CoursePlannerViewModel.swift"]

checks = r'''
import Foundation

nonisolated struct FakeFetcher: CoursePlannerFetching {
    let responses: [String: Result<(Data, Int), URLError>]
    func data(from url: URL) async throws -> (Data, Int) {
        guard let result = responses[url.absoluteString] else { throw URLError(.badURL) }
        return try result.get()
    }
}

@MainActor final class DelayedRepository: CoursePlannerRepositoryProtocol {
    var cachedSnapshot: CoursePlannerSnapshot?
    var pending: [CheckedContinuation<CoursePlannerSnapshot, Error>] = []
    nonisolated func cached() async -> CoursePlannerSnapshot? { await readCached() }
    nonisolated func fetchLatest() async throws -> CoursePlannerSnapshot { try await enqueue() }
    func readCached() -> CoursePlannerSnapshot? { cachedSnapshot }
    func enqueue() async throws -> CoursePlannerSnapshot {
        try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func wait(_ count: Int) async { while pending.count < count { await Task.yield() } }
}

func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

func course(_ id: String, _ name: String, _ slots: [[Any]], teacher: String = "王老師", type: String = "必修",
            department: String = "資訊工程學系", classes: [String] = ["大學資工1"], credits: Any = 3) -> [String: Any] {
    ["id": id, "code": "B4CS\(id)", "name": name, "teacher": teacher, "department": department, "classes": classes,
     "slots": slots, "credits": credits, "type": type, "limit": 60, "enrolled": 12]
}

let periodList: [[String: String]] = [("0", "特早課"), ("1", "第一節"), ("2", "第二節"), ("3", "第三節"), ("4", "第四節"), ("5", "第五節"),
    ("6", "第六節"), ("7", "第七節"), ("8", "第八節"), ("A", "第A節")].map { ["id": $0.0, "label": $0.1, "time": ""] }

func catalogObject(term: Any = "1152", schema: Any = 1, courses: [[String: Any]]? = nil, periods: [[String: String]]? = nil) -> [String: Any] {
    ["schemaVersion": schema, "term": term, "generatedAt": "2026-12-21T07:09:40+00:00", "periods": periods ?? periodList,
     "courses": courses ?? [
        course("AAA1", "計算機程式", [[2, "1", "資204"], [2, "2", "資204"], [2, "3", "資204"], [4, "5", "資204"]]),
        course("BBB2", "微積分 二", [[2, "3", "教104"], [2, "4", "教104"]], teacher: "葉老師"),
        course("CCC3", "HC在地空間與多元文化", [[3, "7", "教105"], [3, "8", "教105"]], type: "選修",
               department: "通識教育中心核心必修", classes: ["通識核心課程(三)78"], credits: 2),
        course("DDD4", "台灣開發史", [[3, "A", "教105"]], type: "選修", department: "外國語文學系", classes: ["大學外語2"], credits: 1.5),
     ]]
}

func expectInvalid(_ object: [String: Any], expectedTerm: String? = "1152", _ label: String) {
    do {
        _ = try CoursePlannerDecoder.catalog(from: json(object), expectedTerm: expectedTerm)
        fatalError("should reject: \(label)")
    } catch let error as CoursePlannerDataError {
        guard case .invalid = error else { fatalError("wrong error for \(label): \(error)") }
    } catch {
        fatalError("wrong error for \(label): \(error)")
    }
}

@main struct Checks {
    @MainActor static func main() async throws {
        precondition(TimeZone.current.secondsFromGMT() == 0, "run with TZ=UTC")
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--real" {
            try realData(URL(fileURLWithPath: arguments[2]))
            return
        }
        try parsing()
        try await repository()
        rules()
        sharing()
        await viewModel()
        print("PASS: 選課試排 offline checks")
    }

    static func realData(_ folder: URL) throws {
        let entry = try CoursePlannerDecoder.latestTerm(fromIndex: try Data(contentsOf: folder.appendingPathComponent("index.json")))
        var file = folder.appendingPathComponent(entry.path)
        if !FileManager.default.fileExists(atPath: file.path) { file = folder.appendingPathComponent("\(entry.term).json") }
        let catalog = try CoursePlannerDecoder.catalog(from: try Data(contentsOf: file), expectedTerm: entry.term)
        precondition(catalog.courses.count > 100 && catalog.periods.count >= 9)
        precondition(catalog.courses.allSatisfy { !$0.timeText(catalog.periods).isEmpty && PlannerShare(term: catalog.term, courseIDs: [$0.id]) != nil })
        let general = catalog.search("", filter: .init(kind: "通識")).count
        print("PASS: real data \(entry.term) \(catalog.termLabel): \(catalog.courses.count) courses, \(catalog.periods.count) periods, \(general) 通識, updated \(catalog.generatedAt.map(CoursePlannerRules.shortDateTime) ?? "?") Asia/Taipei")
    }

    static func parsing() throws {
        let catalog = try CoursePlannerDecoder.catalog(from: json(catalogObject()), expectedTerm: "1152")
        precondition(catalog.termLabel == "115 學年度第 2 學期")
        precondition(CoursePlannerRules.termLabel("1151") == "115 學年度第 1 學期")
        let program = catalog.byID["AAA1"]!
        precondition(program.timeText(catalog.periods) == "二 1-3、四 5", program.timeText(catalog.periods))
        precondition(program.rooms == ["資204"])
        precondition(catalog.byID["CCC3"]!.isGeneral && !program.isGeneral)
        precondition(catalog.byID["DDD4"]!.timeText(catalog.periods) == "三 A")
        precondition(catalog.byID["DDD4"]!.credits == 1.5)
        precondition(catalog.generatedAt.map(CoursePlannerRules.shortDateTime) == "12/21 15:09", "generatedAt shown in Asia/Taipei")
        let early = PlannerCourse(id: "EEE5", name: "早", slots: [CourseSlot(day: 1, period: "0", room: ""), CourseSlot(day: 1, period: "2", room: "")])
        precondition(early.timeText(catalog.periods) == "一 早,2", early.timeText(catalog.periods))
        precondition(catalog.shownPeriods(for: [program]).map(\.id) == ["1", "2", "3", "4", "5", "6", "7", "8"])
        precondition(catalog.shownPeriods(for: [catalog.byID["DDD4"]!]).last?.id == "A")

        // 個別壞資料略過：小寫代碼、沒有課名、重複代碼、不存在的節次或星期。
        var courses = (catalogObject()["courses"] as! [[String: Any]])
        courses += [course("bad1", "小寫", [[1, "1", "x"]]), course("FFF6", "", [[1, "1", "x"]]),
                    course("AAA1", "重複", [[1, "1", "x"]]),
                    course("GGG7", "部分節次", [[1, "Z", "x"], [8, "1", "x"], [1, "2", "教1"], ["一", "3", "x"]])]
        let tolerant = try CoursePlannerDecoder.catalog(from: json(catalogObject(courses: courses)), expectedTerm: "1152")
        precondition(tolerant.courses.map(\.id) == ["AAA1", "BBB2", "CCC3", "DDD4", "GGG7"])
        precondition(tolerant.byID["AAA1"]!.name == "計算機程式" && tolerant.byID["GGG7"]!.slots.count == 1)

        expectInvalid(catalogObject(schema: 2), "schemaVersion 2")
        expectInvalid(catalogObject(schema: "1"), "schemaVersion text")
        expectInvalid(catalogObject(term: "1151"), "term mismatch")
        expectInvalid(catalogObject(term: "115"), expectedTerm: nil, "short term")
        expectInvalid(catalogObject(periods: []), "no periods")
        expectInvalid(catalogObject(periods: [["id": "1", "label": "a", "time": ""], ["id": "1", "label": "b", "time": ""]]), "duplicate period")
        expectInvalid(catalogObject(courses: []), "no courses")
        expectInvalid(catalogObject(courses: [course("AAA1", "ok", [[1, "1", ""]]), course("x", "", []), course("y", "", [])]), "mostly broken")
        for bad in [Data("[]".utf8), Data("<html>".utf8), Data()] {
            precondition((try? CoursePlannerDecoder.catalog(from: bad, expectedTerm: nil)) == nil)
        }

        // index：取最大的學期，路徑只能在資料根目錄底下。
        let index = json(["schemaVersion": 1, "terms": [["term": "1151", "path": "terms/1151.json"], ["term": "1152", "path": "terms/1152.json"],
                                                         ["term": "1161", "path": "../evil.json"], ["term": "1162", "path": "https://evil.test/x.json"],
                                                         ["term": "1171", "path": "/etc/x.json"], ["term": "x", "path": "terms/x.json"]]])
        let latest = try CoursePlannerDecoder.latestTerm(fromIndex: index)
        precondition(latest == CoursePlannerIndexEntry(term: "1152", path: "terms/1152.json"))
        precondition((try? CoursePlannerDecoder.latestTerm(fromIndex: json(["schemaVersion": 2, "terms": [["term": "1152", "path": "terms/1152.json"]]]))) == nil)
        precondition((try? CoursePlannerDecoder.latestTerm(fromIndex: json(["schemaVersion": 1, "terms": []]))) == nil)
        precondition(CoursePlannerSource.termURL(path: "terms/1152.json")?.absoluteString == CoursePlannerSource.baseURL.absoluteString + "terms/1152.json")
        for path in ["terms/../../x.json", "terms//x.json", "terms/1152.json?x=1", "terms/%2e%2e/x.json", "terms/1152.txt", ""] {
            precondition(CoursePlannerSource.termURL(path: path) == nil, path)
        }
        print("PASS: schema/term/period/course validation, tolerant rows, latest term, safe paths, Taipei update time (process TZ=UTC)")
    }

    static func repository() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("niu-planner-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = CoursePlannerCache(fileURL: folder.appendingPathComponent("latest.json"))
        let indexURL = CoursePlannerSource.baseURL.absoluteString + "index.json"
        let termURL = CoursePlannerSource.baseURL.absoluteString + "terms/1152.json"
        let index = json(["schemaVersion": 1, "terms": [["term": "1152", "path": "terms/1152.json", "courses": 4]]])
        let good = json(catalogObject())
        func repo(_ responses: [String: Result<(Data, Int), URLError>]) -> CoursePlannerRepository {
            CoursePlannerRepository(fetcher: FakeFetcher(responses: responses), cache: cache, now: { Date(timeIntervalSince1970: 0) })
        }
        let initial = await repo([:]).cached()
        precondition(initial == nil)
        let fresh = try await repo([indexURL: .success((index, 200)), termURL: .success((good, 200))]).fetchLatest()
        precondition(fresh.catalog.courses.count == 4 && cache.read()?.data == good)

        func expectFailure(_ responses: [String: Result<(Data, Int), URLError>], _ expected: (CoursePlannerDataError) -> Bool, _ label: String) async {
            do {
                _ = try await repo(responses).fetchLatest()
                fatalError("should fail: \(label)")
            } catch let error as CoursePlannerDataError {
                precondition(expected(error), "\(label): \(error)")
            } catch {
                fatalError("\(label): \(error)")
            }
            precondition(cache.read()?.data == good, "\(label) must keep the valid cache")
        }
        let wrongTerm = json(catalogObject(term: "1151"))
        await expectFailure([indexURL: .success((index, 200)), termURL: .success((wrongTerm, 200))], { if case .invalid = $0 { true } else { false } }, "wrong term")
        await expectFailure([indexURL: .success((index, 200)), termURL: .success((json(catalogObject(schema: 9)), 200))], { if case .invalid = $0 { true } else { false } }, "schema")
        await expectFailure([indexURL: .success((index, 200)), termURL: .success((Data("<html>".utf8), 200))], { if case .invalid = $0 { true } else { false } }, "html")
        await expectFailure([indexURL: .success((index, 200)), termURL: .success((good, 500))], { $0 == .http(500) }, "http 500")
        await expectFailure([indexURL: .failure(URLError(.notConnectedToInternet))], { $0 == .offline }, "offline")
        await expectFailure([indexURL: .failure(URLError(.timedOut))], { $0 == .timedOut }, "timeout")
        do {
            _ = try await repo([indexURL: .failure(URLError(.cancelled))]).fetchLatest()
            fatalError("cancel should throw")
        } catch is CancellationError {
        }
        // The mirror is read only when the primary address cannot be reached, and never replaces newer data.
        let mirrorIndex = CoursePlannerSource.legacyBaseURL.absoluteString + "index.json"
        let mirrorTerm = CoursePlannerSource.legacyBaseURL.absoluteString + "terms/1152.json"
        var stamped = catalogObject()
        stamped["generatedAt"] = "2026-12-20T00:00:00+00:00"
        let older = json(stamped)
        stamped["generatedAt"] = "2026-12-22T00:00:00+00:00"
        let newer = json(stamped)
        func mirrored(_ body: Data, _ primary: Result<(Data, Int), URLError>) -> [String: Result<(Data, Int), URLError>] {
            [indexURL: primary, mirrorIndex: .success((index, 200)), mirrorTerm: .success((body, 200))]
        }
        await expectFailure(mirrored(older, .failure(URLError(.timedOut))), { $0 == .timedOut }, "older mirror")
        await expectFailure(mirrored(newer, .failure(URLError(.notConnectedToInternet))), { $0 == .offline }, "offline skips the mirror")
        await expectFailure(mirrored(newer, .success((Data("<html>".utf8), 200))), { if case .invalid = $0 { true } else { false } }, "invalid primary skips the mirror")
        for primary in [Result<(Data, Int), URLError>.failure(URLError(.cannotFindHost)), .success((Data(), 503))] {
            try cache.write(good)
            _ = try await repo(mirrored(newer, primary)).fetchLatest()
            precondition(cache.read()?.data == newer, "mirror replaces the unreachable primary")
        }
        let survived = await repo([:]).cached()
        precondition(survived?.catalog.term == "1152", "offline copy survives failed refreshes")
        try Data("broken".utf8).write(to: cache.fileURL)
        let damaged = await repo([:]).cached()
        precondition(damaged == nil, "a damaged cache is ignored, not shown")
        print("PASS: download validates before writing; bad schema/term/HTML/HTTP/offline keep the cache; cancel vs offline vs timeout")
    }

    static func rules() {
        let catalog = try! CoursePlannerDecoder.catalog(from: json(catalogObject()), expectedTerm: "1152")
        precondition(catalog.search("葉").map(\.id) == ["BBB2"])
        precondition(catalog.search("資工 程式").map(\.id) == ["AAA1"])
        precondition(catalog.search("  HC  ").map(\.id) == ["CCC3"], "case-insensitive words")
        precondition(catalog.search("", filter: .init(kind: "通識")).map(\.id) == ["CCC3"])
        precondition(catalog.search("", filter: .init(kind: "選修")).map(\.id) == ["DDD4"], "通識 is not 選修")
        precondition(catalog.search("", filter: .init(kind: "必修")).map(\.id) == ["AAA1", "BBB2"])
        precondition(catalog.search("", filter: .init(day: 3)).count == 2)
        let busy = catalog.byID["AAA1"]!.times
        precondition(catalog.search("", filter: .init(freeOnly: true), busy: busy).map(\.id) == ["CCC3", "DDD4"], "free only drops clashing and planned")
        precondition(catalog.search("", filter: .init(day: 2, freeOnly: true), busy: busy).isEmpty)
        precondition(catalog.search("", filter: .init(freeOnly: true)).count == 4, "nothing planned, nothing busy")

        let plan = [catalog.byID["AAA1"]!, catalog.byID["BBB2"]!]
        precondition(Array(CoursePlannerMath.clashes(plan).keys) == [CourseTime(day: 2, period: "3")])
        precondition(CoursePlannerMath.clashes([catalog.byID["AAA1"]!, catalog.byID["CCC3"]!]).isEmpty)
        precondition(CoursePlannerMath.clashes(of: catalog.byID["BBB2"]!, in: plan).map(\.id) == ["AAA1"])
        precondition(CoursePlannerMath.summary(plan) == "2 門課・6 學分・2 門衝堂", CoursePlannerMath.summary(plan))
        precondition(CoursePlannerMath.credits(catalog.courses) == 9.5)
        precondition(CoursePlannerMath.summary([catalog.byID["CCC3"]!, catalog.byID["DDD4"]!]) == "2 門課・3.5 學分")
        precondition(CoursePlannerRules.number(0) == "0" && CoursePlannerRules.number(2) == "2")

        let syllabus = CoursePlannerSyllabus.url(for: "A19S6MQ0")!
        precondition(syllabus.host == "acade.niu.edu.tw" && syllabus.path == "/NIU/outside.aspx")
        let encoded = URLComponents(url: syllabus, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "mainPage" }!.value!
        precondition(!encoded.contains(" "), "base64 + must be percent-encoded")
        let bytes = [UInt8](Data(base64Encoded: encoded)!)
        let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        precondition(String(decoding: units, as: UTF16.self) == "/Application/TKE/PRG/PRG1100_02.aspx?OP=Y&PKNO=A19S6MQ0")
        precondition(CoursePlannerSyllabus.url(for: "a<b") == nil)
        print("PASS: words/kind/day/free-time search, clashes, credits with halves, summary text, syllabus link")
    }

    static func sharing() {
        let share = PlannerShare(term: "1152", courseIDs: ["AAA1", "BBB2"])!
        precondition(share.url.absoluteString == "https://niu-life.app/plan?t=1152&c=AAA1.BBB2", share.url.absoluteString)
        precondition(PlannerShare(url: share.url) == share)
        precondition(PlannerShare(text: "  https://niu-life.app/plan/?t=1152&c=AAA1..BBB2&utm=x \n") == share, "trailing slash, empty parts, extra query")
        precondition(PlannerShare(text: "HTTPS://NIU-LIFE.APP/plan?t=1152&c=AAA1.BBB2") == share)
        for bad in ["https://evil.test/plan?t=1152&c=AAA1", "http://niu-life.app/plan?t=1152&c=AAA1",
                    "niuapp://plan?t=1152&c=AAA1", "/plan?t=1152&c=AAA1", "https://niu-life.app.evil.test/plan?t=1152&c=AAA1",
                    "https://user@niu-life.app/plan?t=1152&c=AAA1", "https://niu-life.app:8443/plan?t=1152&c=AAA1",
                    "https://niu-life.app/open/plan?t=1152&c=AAA1", "https://niu-life.app/plan/x?t=1152&c=AAA1",
                    "https://niu-life.app/plan?t=115&c=AAA1", "https://niu-life.app/plan?t=11522&c=AAA1",
                    "https://niu-life.app/plan?t=１１５２&c=AAA1", "https://niu-life.app/plan?t=1152&c=aaa1",
                    "https://niu-life.app/plan?t=1152&c=a%3Cb", "https://niu-life.app/plan?t=1152&c=ABC",
                    "https://niu-life.app/plan?t=1152&c=AAAAAAAAAAAAAAAAA", "https://niu-life.app/plan?t=1152&c=",
                    "https://niu-life.app/plan?t=1152", "NIUTT1:abc", ""] {
            precondition(PlannerShare(text: bad) == nil, bad)
        }
        let many = (0..<41).map { String(format: "ID%04d", $0) }
        precondition(PlannerShare(term: "1152", courseIDs: many) == nil && PlannerShare(term: "1152", courseIDs: Array(many.prefix(40))) != nil)
        precondition(PlannerShare(url: URL(string: "https://niu-life.app/plan?t=1152&c=" + many.joined(separator: "."))!) == nil)

        precondition(PlannerImportMode.replace.apply(current: ["X1X1"], incoming: ["AAA1", "BBB2", "AAA1"]) == ["AAA1", "BBB2"])
        precondition(PlannerImportMode.merge.apply(current: ["DDD4", "AAA1"], incoming: ["AAA1", "CCC3", "CCC3"]) == ["DDD4", "AAA1", "CCC3"])
        let catalog = try! CoursePlannerDecoder.catalog(from: json(catalogObject()), expectedTerm: "1152")
        precondition(PlannerImportCheck.check(PlannerShare(term: "1152", courseIDs: ["AAA1", "GONE9", "AAA1"])!, against: catalog)
                     == .ready(PlannerImportCandidate(term: "1152", known: ["AAA1"], missing: 1)))
        precondition(PlannerImportCheck.check(PlannerShare(term: "1151", courseIDs: ["AAA1"])!, against: catalog) == .otherTerm(shared: "1151", current: "1152"))
        precondition(PlannerImportCheck.check(PlannerShare(term: "1152", courseIDs: ["GONE9"])!, against: catalog) == .nothingKnown)
        print("PASS: share link build/parse; rejects other hosts, schemes, ports, users, paths, terms and codes; replace/merge dedupe")
    }

    static func snapshot(_ object: [String: Any] = catalogObject()) -> CoursePlannerSnapshot {
        CoursePlannerSnapshot(catalog: try! CoursePlannerDecoder.catalog(from: json(object), expectedTerm: nil), savedAt: nil)
    }

    @MainActor static func viewModel() async {
        let suite = "niu-planner-checks-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CoursePlannerStore(defaults: defaults)

        // 過期回應：第二次讀取開始後，第一次的結果不能覆蓋畫面。
        let delayed = DelayedRepository()
        let model = CoursePlannerViewModel(repository: delayed, store: store, searchDelay: .milliseconds(30))
        model.start()
        await delayed.wait(1)
        precondition(model.status == .loading)
        model.load()
        await delayed.wait(2)
        var newer = catalogObject()
        newer["generatedAt"] = "2026-12-22T00:00:00+00:00"
        delayed.pending[1].resume(returning: snapshot(newer))
        while model.status != .current { await Task.yield() }
        delayed.pending[0].resume(returning: snapshot())
        for _ in 0..<20 { await Task.yield() }
        precondition(model.catalog?.generatedAt == CoursePlannerDecoder.parseDate("2026-12-22T00:00:00+00:00"), "stale response discarded")

        // 重新整理失敗：保留畫面上的資料並標示。
        model.load()
        precondition(model.status == .refreshing && model.catalog != nil)
        await delayed.wait(3)
        delayed.pending[2].resume(throwing: CoursePlannerDataError.offline)
        while model.status == .refreshing { await Task.yield() }
        precondition(model.status == .stale(.offline) && model.catalog?.courses.count == 4)

        // 試排、衝堂、復原、存檔鍵。
        let a = model.catalog!.byID["AAA1"]!, b = model.catalog!.byID["BBB2"]!
        model.toggle(a)
        model.toggleFromDetail(b)
        precondition(model.detail == nil && model.undo?.message == "已加入「微積分 二」")
        precondition(defaults.stringArray(forKey: "coursePlanner.1152") == ["AAA1", "BBB2"])
        precondition(model.clashingIDs == ["AAA1", "BBB2"] && model.clashes.keys.count == 1)
        model.undoLast()
        precondition(model.plan == ["AAA1"] && model.undo == nil)
        model.toggleFromDetail(a)
        precondition(model.plan.isEmpty && model.undo?.added == false)
        model.undoLast()
        precondition(model.plan == ["AAA1"])

        // 只看有空時段跟著試排變動。
        model.filter.freeOnly = true
        precondition(model.results.map(\.id) == ["CCC3", "DDD4"])
        model.toggle(model.catalog!.byID["CCC3"]!)
        precondition(model.results.map(\.id) == ["DDD4"])
        model.filter = .init()

        // 匯入：詢問後取代或合併。
        model.receive(PlannerShare(term: "1152", courseIDs: ["BBB2", "GONE9"])!)
        let candidate = model.importCandidate!
        precondition(candidate.known == ["BBB2"] && candidate.missing == 1 && model.importSummary(candidate).contains("有 1 門課已經不在課程資料裡"))
        model.confirmImport(candidate, mode: .merge)
        precondition(model.plan == ["AAA1", "CCC3", "BBB2"])
        model.receive(PlannerShare(term: "1152", courseIDs: ["DDD4"])!)
        model.confirmImport(model.importCandidate!, mode: .replace)
        precondition(model.plan == ["DDD4"] && store.read(term: "1152") == ["DDD4"])
        model.receive(PlannerShare(term: "1151", courseIDs: ["DDD4"])!)
        precondition(model.importCandidate == nil && model.message?.contains("115 學年度第 1 學期") == true)
        model.message = nil

        // 下載中收到其他學期的分享：等新資料到了再判斷。
        model.load()
        await delayed.wait(4)
        model.receive(PlannerShare(term: "1161", courseIDs: ["ZZZ9"])!)
        precondition(model.message == nil && model.importCandidate == nil)
        delayed.pending[3].resume(returning: snapshot(catalogObject(term: "1161", courses: [course("ZZZ9", "新學期", [[1, "1", ""]])])))
        while model.status != .current { await Task.yield() }
        precondition(model.catalog?.term == "1161" && model.plan.isEmpty, "a new term loads its own plan")
        precondition(model.importCandidate?.known == ["ZZZ9"])
        model.importCandidate = nil
        precondition(store.read(term: "1152") == ["DDD4"], "other terms keep their plans")

        // 沒有資料又失敗：錯誤，不是空清單。
        let failing = DelayedRepository()
        let empty = CoursePlannerViewModel(repository: failing, store: store)
        empty.start()
        await failing.wait(1)
        failing.pending[0].resume(throwing: CoursePlannerDataError.invalid("x"))
        while empty.status == .loading { await Task.yield() }
        precondition(empty.status == .failed(.invalid("x")) && empty.catalog == nil && empty.results.isEmpty)

        // 先顯示快取再更新。
        let cachedRepo = DelayedRepository()
        cachedRepo.cachedSnapshot = snapshot()
        let cachedModel = CoursePlannerViewModel(repository: cachedRepo, store: store)
        cachedModel.start()
        await cachedRepo.wait(1)
        precondition(cachedModel.status == .refreshing && cachedModel.catalog?.term == "1152" && cachedModel.plan == ["DDD4"])
        cachedRepo.pending[0].resume(throwing: CoursePlannerDataError.offline)
        while cachedModel.status == .refreshing { await Task.yield() }
        precondition(cachedModel.status == .stale(.offline))

        // 分頁：先 100 門，接近底部再加 100 門；換關鍵字或篩選回到 100。
        let manyCourses = (0..<250).map { course(String(format: "C%04d", $0), "課程 \($0)", [[1 + $0 % 5, "\(1 + $0 % 8)", "教101"]]) }
        let pagingRepo = DelayedRepository()
        let paging = CoursePlannerViewModel(repository: pagingRepo, store: CoursePlannerStore(defaults: defaults), searchDelay: .milliseconds(30))
        paging.start()
        await pagingRepo.wait(1)
        pagingRepo.pending[0].resume(returning: snapshot(catalogObject(term: "1171", courses: manyCourses)))
        while paging.status != .current { await Task.yield() }
        precondition(paging.results.count == 250 && paging.visibleResults.count == 100 && paging.hasMoreResults)
        paging.resultAppeared(paging.results[50])
        precondition(paging.visibleCount == 100, "far from the end")
        paging.resultAppeared(paging.results[95])
        precondition(paging.visibleCount == 200)
        paging.resultAppeared(paging.results[95])
        precondition(paging.visibleCount == 200, "one page at a time")
        paging.resultAppeared(paging.results[199])
        precondition(paging.visibleCount == 250 && !paging.hasMoreResults)
        paging.filter.day = 1
        precondition(paging.visibleCount == 100 && paging.results.count == 50)
        paging.filter.day = nil
        paging.resultAppeared(paging.results[99])
        precondition(paging.visibleCount == 200)
        // 課號是 B4CS + 代碼，C01 只對到 C0100–C0199。
        paging.query = "C01"
        precondition(paging.results.count == 250, "debounced: not yet filtered")
        try? await Task.sleep(for: .milliseconds(150))
        precondition(paging.results.count == 100 && paging.visibleCount == 100, "\(paging.results.count)")
        paging.query = "c024"
        paging.commitSearch()
        precondition(paging.results.map(\.name) == (240..<250).map { "課程 \($0)" })
        print("PASS: stale responses dropped, cache kept on failure, failure vs empty, plan/undo/clash, import replace/merge/other term, 100-course paging, debounced search")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="niu-course-planner-") as directory:
    folder = Path(directory)
    (folder / "Checks.swift").write_text(checks)
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
                    "-enable-upcoming-feature", "InferIsolatedConformances",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    *map(str, SOURCES), str(folder / "Checks.swift"), "-o", str(binary)], check=True)
    env = {**os.environ, "TZ": "UTC"}
    subprocess.run([str(binary)], env=env, check=True, timeout=60)
    if args.real_data:
        subprocess.run([str(binary), "--real", args.real_data], env=env, check=True, timeout=60)

# 靜態檢查：資料來源集中、入口、連結處理、fixture 與無障礙。
models = (BASE / "Models/CoursePlannerModels.swift").read_text()
feature_sources = "\n".join(p.read_text() for p in BASE.rglob("*.swift"))
assert feature_sources.count("raw.githubusercontent.com") == 1, "the mirror lives in one constant"
assert feature_sources.count("api.niu-life.app") == 1, "the data source lives in one constant"
assert "static let baseURL = URL(string: \"https://api.niu-life.app/v1/courses/\")!" in models
for forbidden in ["StorageKeys.username", "StorageKeys.password", "Keychain", "authSessionID", "print("]:
    assert forbidden not in feature_sources, forbidden
home = (ROOT / "Features/Home/Views/HomeView.swift").read_text()
features = home[home.index("private enum HomeFeatures"):]
features = features[:features.index("\n}")]
group = features[features.index('"課業"'):].split("]", 1)[0]
assert group.count("destination: .coursePlanner)") == features.count("destination: .coursePlanner)") == 1, "選課試排 is listed once, in 課業"
assert "case .coursePlanner: CoursePlannerView()" in home
assert "plannerInbox.pending" in home
root_view = (ROOT / "App/RootView.swift").read_text()
assert root_view.index("PlannerShare(url: url)") < root_view.index("CampusDestination(url: url)")
view = (BASE / "Views/CoursePlannerView.swift").read_text()
assert "ForEach(model.visibleResults)" in view and ".onAppear { model.resultAppeared(course) }" in view
assert "model.search" not in view and "catalog.search" not in view, "filtering stays in the ViewModel"
assert view.count("minHeight: 44") >= 6 and "accessibilityLabel(isPlanned ? \"移出試排\" : \"加入試排\")" in view
assert ".refreshable { await model.refreshAndWait() }" in view
fixture = (BASE / "Fixtures/CoursePlannerUIFixture.swift").read_text()
assert fixture.startswith("#if DEBUG") and fixture.rstrip().endswith("#endif") and "http" not in fixture.replace("https://", "")
assert "-NIUCoursePlannerUIFixture" in fixture and "CoursePlannerUIFixture.requested" in (ROOT / "App/NIUApp.swift").read_text()
project = (ROOT / "NIU-App.xcodeproj/project.pbxproj").read_text()
for path in BASE.rglob("*.swift"):
    relative = path.relative_to(ROOT).as_posix()
    assert project.count(f"/* {relative} in Sources */") == 2, relative
print("PASS: single data source constant, no account data, home entry in 課業, link routing, lazy paging, 44 pt targets, DEBUG fixture, project membership")
