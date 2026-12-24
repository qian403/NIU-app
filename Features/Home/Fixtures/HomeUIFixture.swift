#if DEBUG
import SwiftUI

/// 啟動參數：`-NIUHomeUIFixture <day|empty|error>`，只用合成資料，不連網、不讀帳密。
/// 加上 `-NIUHomeUIFixtureBottom` 會直接停在頁面底部。
enum HomeUIFixture {
    static var scenario: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-NIUHomeUIFixture") else { return nil }
        return arguments.indices.contains(index + 1) ? arguments[index + 1] : "day"
    }
    static var requested: Bool { scenario != nil }
    static var startsAtBottom: Bool {
        requested && ProcessInfo.processInfo.arguments.contains("-NIUHomeUIFixtureBottom")
    }

    /// 2026-12-24（四）08:30，臺北時間。
    static let now = ISO8601DateFormatter().date(from: "2026-12-24T08:30:00+08:00")!

    static var schedule: ClassSchedule? {
        guard scenario != "error" else { return nil }
        let periods = scenario == "empty" ? [] : [
            ClassPeriod(id: "1", timeRange: "08:10~09:00", courses: [3: CourseInfo(name: "資料結構", classroom: "教101")]),
            ClassPeriod(id: "2", timeRange: "09:10~10:00", courses: [3: CourseInfo(name: "資料結構", classroom: "教101")]),
            ClassPeriod(id: "3", timeRange: "10:10~11:00", courses: [3: CourseInfo(name: "軟體工程", classroom: "教401")]),
            ClassPeriod(id: "4", timeRange: "11:10~12:00", courses: [3: CourseInfo(name: "軟體工程", classroom: "教401")])
        ]
        return ClassSchedule(periods: periods, dayCount: 5,
                             dayHeaders: ["星期一", "星期二", "星期三", "星期四", "星期五"], fetchedAt: now)
    }

    @MainActor static func makeAppState() -> AppState {
        // AppState 在預覽環境不還原登入狀態，也不啟動連線與通知排程。
        setenv("XCODE_RUNNING_FOR_PREVIEWS", "1", 1)
        let state = AppState()
        assert(!state.isAuthenticated)
        state.currentUser = User(username: "fixture", name: "王同學", department: "資訊工程學系", grade: "三年級")
        return state
    }
}

struct HomeUIFixtureRoot: View {
    @StateObject private var appState = HomeUIFixture.makeAppState()

    var body: some View {
        HomeView()
            .environmentObject(appState)
            .environmentObject(CampusRouter.shared)
    }
}
#endif
