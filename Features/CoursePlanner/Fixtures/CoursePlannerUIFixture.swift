#if DEBUG
import SwiftUI

/// 只用記憶體裡的合成課程資料，不連網路、不讀帳密，試排存在獨立的 UserDefaults suite。
/// 啟動參數：`-NIUCoursePlannerUIFixture <plan|clash|search|search-empty|detail|share|empty|offline|stale|loading|import>`
enum CoursePlannerUIFixture {
    static var screen: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-NIUCoursePlannerUIFixture") else { return nil }
        return arguments.indices.contains(index + 1) ? arguments[index + 1] : "plan"
    }

    static var requested: Bool { screen != nil }

    /// 合成的學期檔：幾門有名字的課加上 240 門編號課程，讓找課有超過一頁。
    static func termJSON() -> Data {
        let periods: [[String: String]] = [
            ["id": "0", "label": "特早課", "time": "07:10-08:00"], ["id": "1", "label": "第一節", "time": "08:10-09:00"],
            ["id": "2", "label": "第二節", "time": "09:10-10:00"], ["id": "3", "label": "第三節", "time": "10:10-11:00"],
            ["id": "4", "label": "第四節", "time": "11:10-12:00"], ["id": "5", "label": "第五節", "time": "13:10-14:00"],
            ["id": "6", "label": "第六節", "time": "14:10-15:00"], ["id": "7", "label": "第七節", "time": "15:10-16:00"],
            ["id": "8", "label": "第八節", "time": "16:10-17:00"], ["id": "9", "label": "第九節", "time": "17:10-18:00"],
            ["id": "A", "label": "第A節", "time": "18:20-19:10"], ["id": "B", "label": "第B節", "time": "19:15-20:05"]
        ]
        func course(_ id: String, _ name: String, _ slots: [[Any]], teacher: String = "示範老師", type: String = "必修",
                    department: String = "資訊工程學系", classes: [String] = ["大學資工2"], credits: Double = 3,
                    english: String = "", objective: String = "") -> [String: Any] {
            ["id": id, "code": "B4CS\(id.suffix(4))", "name": name, "english": english, "teacher": teacher, "coTeachers": "",
             "department": department, "classes": classes, "openTo": classes, "slots": slots, "credits": credits,
             "type": type, "span": "單學期", "limit": 60, "enrolled": 21, "englishTaught": false, "distance": false,
             "remark": "", "objective": objective, "prerequisite": ""]
        }
        var courses: [[String: Any]] = [
            course("FX0001AA", "資料結構", [[2, "1", "資204"], [2, "2", "資204"], [2, "3", "資204"]],
                   english: "Data Structures", objective: "介紹陣列、串列、樹與圖等資料結構，以及常見演算法的時間複雜度分析。"),
            course("FX0002BB", "微積分（二）", [[2, "3", "教104"], [2, "4", "教104"], [4, "5", "教104"]], teacher: "示範教授"),
            course("FX0003CC", "跨領域人工智慧與永續智慧城市系統設計實務專題", [[3, "5", "綜301"], [3, "6", "綜301"], [3, "7", "綜301"]],
                   type: "選修", credits: 3),
            course("FX0004DD", "在地空間與多元文化", [[4, "7", "教105"], [4, "8", "教105"]], type: "選修",
                   department: "通識教育中心", classes: ["通識核心課程"], credits: 2),
            course("FX0005EE", "夜間程式設計工作坊", [[1, "A", "資101"], [1, "B", "資101"]], type: "選修", credits: 2),
            course("FX0006FF", "英文簡報技巧", [[5, "2", "教201"], [5, "3", "教201"]], type: "選修", department: "外國語文學系",
                   classes: ["大學外語2"], credits: 2)
        ]
        for index in 0..<240 {
            courses.append(course(String(format: "FXN%05d", index), "示範課程 \(index + 1)",
                                  [[1 + index % 5, "\(1 + index % 8)", "教\(101 + index % 20)"]],
                                  teacher: "老師 \(index % 17 + 1)", type: index % 3 == 0 ? "選修" : "必修",
                                  credits: Double(1 + index % 3)))
        }
        let object: [String: Any] = ["schemaVersion": 1, "term": "1152", "generatedAt": "2026-12-21T07:09:40+00:00",
                                     "periods": periods, "courses": courses]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    static func catalog() -> CourseCatalog? {
        try? CoursePlannerDecoder.catalog(from: termJSON(), expectedTerm: "1152")
    }

    @MainActor
    final class Repository: CoursePlannerRepositoryProtocol {
        let cachedSnapshot: CoursePlannerSnapshot?
        let result: Result<CoursePlannerSnapshot, CoursePlannerDataError>?

        init(cached: CoursePlannerSnapshot?, result: Result<CoursePlannerSnapshot, CoursePlannerDataError>?) {
            cachedSnapshot = cached
            self.result = result
        }

        func cached() async -> CoursePlannerSnapshot? { cachedSnapshot }

        func fetchLatest() async throws -> CoursePlannerSnapshot {
            guard let result else {
                // 一直停在讀取中，用來看載入畫面。
                try await Task.sleep(for: .seconds(3600))
                throw CancellationError()
            }
            return try result.get()
        }
    }

    @MainActor
    static func makeModel(screen: String) -> CoursePlannerViewModel {
        let defaults = UserDefaults(suiteName: "dev.chien.niuapp.course-planner-fixture")!
        defaults.removePersistentDomain(forName: "dev.chien.niuapp.course-planner-fixture")
        let store = CoursePlannerStore(defaults: defaults)
        let snapshot = catalog().map { CoursePlannerSnapshot(catalog: $0, savedAt: Date(timeIntervalSince1970: 1_766_400_000)) }
        switch screen {
        case "plan", "share": store.write(["FX0001AA", "FX0004DD", "FX0006FF"], term: "1152")
        case "clash", "detail", "stale": store.write(["FX0001AA", "FX0002BB", "FX0003CC", "FX0005EE"], term: "1152")
        case "import": store.write(["FX0006FF"], term: "1152")
        default: break
        }
        let repository: Repository
        switch screen {
        case "offline": repository = Repository(cached: nil, result: .failure(.offline))
        case "stale": repository = Repository(cached: snapshot, result: .failure(.offline))
        case "loading": repository = Repository(cached: nil, result: nil)
        default: repository = Repository(cached: nil, result: snapshot.map { .success($0) } ?? .failure(.invalid("fixture")))
        }
        let model = CoursePlannerViewModel(repository: repository, store: store)
        switch screen {
        case "search": model.tab = .search
        case "search-empty":
            model.tab = .search
            model.query = "不存在的課"
        default: break
        }
        return model
    }
}

@MainActor
struct CoursePlannerUIFixtureRoot: View {
    @StateObject private var model: CoursePlannerViewModel
    private let screen: String

    init() {
        let screen = CoursePlannerUIFixture.screen ?? "plan"
        self.screen = screen
        _model = StateObject(wrappedValue: CoursePlannerUIFixture.makeModel(screen: screen))
    }

    var body: some View {
        NavigationStack {
            CoursePlannerView(model: model)
        }
        .task {
            // 等第一次讀取完成，再打開要看的彈窗。
            while model.status == .idle || model.status == .loading || model.status == .refreshing {
                if screen == "loading" { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            switch screen {
            case "detail": model.detail = model.catalog?.byID["FX0002BB"]
            case "share": model.beginSharing()
            case "import":
                if let share = PlannerShare(term: "1152", courseIDs: ["FX0001AA", "FX0004DD", "GONE0001"]) {
                    model.receive(share)
                }
            default: break
            }
        }
    }
}
#endif
