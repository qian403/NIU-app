import Foundation
import SwiftUI
import WidgetKit
import Combine

@MainActor
final class ClassScheduleViewModel: ObservableObject {

    // MARK: - State

    enum LoadState: Equatable {
        case idle
        case loading
        case cached    // Showing valid cached data
        case fresh     // Just fetched from network
        case error(String)
    }

    /// School data only; this is what gets cached and shared with the Live Activity uploader.
    @Published var schedule: ClassSchedule? {
        didSet { rebuildDisplaySchedule() }
    }
    /// `schedule` plus this device's custom courses. Display only, never cached.
    @Published private(set) var displaySchedule: ClassSchedule?
    let customCourses: CustomCourseStore
    private var customCourseSubscription: AnyCancellable?
    @Published var loadState: LoadState = .idle
    @Published var selectedDayIndex: Int = 0
    @Published var isFetchingInBackground = false  // background refresh while showing cache
    @Published private(set) var isRefreshing = false

    /// Public campus calendar for "第幾週"; no student data, kept across logout.
    @Published private(set) var academicCalendar: CampusCalendarDocument?

    // Controls whether the invisible WebView is in the hierarchy
    @Published var showWebView = false

    /// Guard to prevent infinite retry loops if re-auth succeeds but schedule
    /// fetch still fails due to a server-side issue.
    private var sessionRefreshAttempted = false
    private(set) var loadGeneration = 0
    private var loadingAccount: String?
    private var loadingSessionID: String?
    private var sessionRefreshTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private let loadTimeout: Duration
    private let now: () -> Date
    /// A new-semester update nobody asked for: it never prompts for login or replaces courses with nothing.
    private var isAutomatic = false
    private static let lastAutomaticUpdateKey = "classSchedule.lastAutomaticUpdate"

    private let cacheKey = "classSchedule.v2.cachedData"
    private let appGroupIdentifier = "group.dev.chien.niuapp"

    /// `nil` resolves to `.shared` inside the main-actor init; a default argument would be
    /// evaluated in the caller's nonisolated context.
    init(customCourses: CustomCourseStore? = nil, loadTimeout: Duration = .seconds(90),
         now: @escaping () -> Date = { Date() }) {
        let customCourses = customCourses ?? .shared
        self.loadTimeout = loadTimeout
        self.now = now
        self.customCourses = customCourses
        // @Published emits before the store's value changes, so use the emitted list.
        customCourseSubscription = customCourses.$courses.dropFirst().sink { [weak self] courses in
            self?.rebuildDisplaySchedule(courses: courses)
        }
    }

    /// "Now" for custom course expiry and week placement; fixed in UI fixtures.
    var referenceDate: Date {
        #if DEBUG
        if ClassScheduleUIFixture.requested { return ClassScheduleUIFixture.now }
        #endif
        return Date()
    }

    private func rebuildDisplaySchedule(courses: [CustomCourse]? = nil) {
        displaySchedule = schedule?.merging(courses ?? customCourses.courses, weekContaining: referenceDate)
    }

    // MARK: - Computed helpers

    private static let weekdayNames = ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"]
    private static let shortNames    = ["一", "二", "三", "四", "五", "六", "日"]

    /// Fixed Mon–Fri tabs, plus any weekend days actually present in the fetched schedule.
    /// This guarantees Monday is always visible even when the school table omits it.
    var displayDayHeaders: [String] {
        let base = Array(Self.weekdayNames.prefix(5))   // always Mon-Fri
        let extra = Self.weekdayNames.dropFirst(5).filter { day in
            displaySchedule?.dayHeaders.contains(day) == true
        }
        return base + Array(extra)
    }

    var displayShortLabels: [String] {
        displayDayHeaders.map { day in
            Self.shortNames[Self.weekdayNames.firstIndex(of: day) ?? 0]
        }
    }

    /// For a given tab index in `displayDayHeaders`, returns the column index
    /// inside `schedule.dayHeaders` (nil if that weekday isn't in the fetched schedule).
    func scheduleColumnIndex(for displayIndex: Int) -> Int? {
        guard displayIndex < displayDayHeaders.count else { return nil }
        let day = displayDayHeaders[displayIndex]
        return displaySchedule?.dayHeaders.firstIndex(of: day)
    }

    var periods: [ClassPeriod] {
        displaySchedule?.periods ?? []
    }

    /// Relative time string for cache age, e.g. "3 小時前"
    var cacheAgeText: String? {
        guard let schedule = schedule else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_TW")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: schedule.fetchedAt, relativeTo: Date())
    }

    /// Nil when today's weekday is not included in the school's schedule.
    var actualTodayDayIndex: Int? {
        let weekday = ScheduleClock.calendar.component(.weekday, from: Date())
        let mondayBased = (weekday + 5) % 7   // 0=Mon…6=Sun
        let todayName = mondayBased < Self.weekdayNames.count
            ? Self.weekdayNames[mondayBased] : "星期一"
        return displayDayHeaders.firstIndex(of: todayName)
    }

    /// A valid initial tab, falling back to Monday when today is unavailable.
    var todayDayIndex: Int {
        actualTodayDayIndex ?? 0
    }

    // MARK: - Load

    func loadSchedule() {
        guard !isRefreshing else { return }
        customCourses.reload()
        if let cached = loadFromCache() {
            schedule = cached
            selectedDayIndex = todayDayIndex
            loadState = .cached
            updateForNewTermIfNeeded()
        } else {
            startLoading()
        }
    }

    /// Replaces a timetable left over from an earlier semester, keeping it on screen meanwhile.
    /// The school may switch days late, so this repeats, sparingly, until the courses change.
    func updateForNewTermIfNeeded() {
        guard !isRefreshing, let cached = loadFromCache() else { return }
        let current = now()
        let term = ScheduleShareTerm(containing: cached.coursesSince ?? cached.fetchedAt)
        guard term < ScheduleShareTerm(containing: current) else { return }
        let interval: TimeInterval = current.timeIntervalSince(term.endDate) < 45 * 86_400 ? 6 * 3600 : 86_400
        if let last = UserDefaults.standard.object(forKey: Self.lastAutomaticUpdateKey) as? Date,
           last <= current, current.timeIntervalSince(last) < interval { return }
        UserDefaults.standard.set(current, forKey: Self.lastAutomaticUpdateKey)
        schedule = cached
        startLoading()
        isAutomatic = true
    }

    /// Loads the bundled/cached campus calendar for the current academic year so the week
    /// view can label "第幾週". Reads locally only (no network); nil keeps the week blank.
    func loadAcademicCalendar() async {
        let year = CampusCalendarDate.academicYear(at: referenceDate)
        academicCalendar = await AcademicCalendarStore.shared.cached(year: year).document
    }

    func cancelLoading() {
        finishOperation()
        // Nothing is loading any more, so a later appearance must be able to start again.
        if loadState == .loading { loadState = .idle }
    }

    /// Joins the load in progress, if any; its timeout guarantees that it ends.
    func refresh() {
        // Joining an automatic update makes it the user's own.
        isAutomatic = false
        guard !isRefreshing else { return }
        startLoading()
    }

    private func startLoading() {
        loadGeneration &+= 1
        loadingAccount = UserDefaults.standard.string(forKey: StorageKeys.username)
        loadingSessionID = UserDefaults.standard.string(forKey: StorageKeys.authSessionID)
        isRefreshing = true
        isFetchingInBackground = schedule != nil
        if schedule == nil { loadState = .loading }
        sessionRefreshAttempted = false
        showWebView = true
        scheduleLoadTimeout()
    }

    /// Network loading has its own budget; interactive SSO has a separate timeout.
    private func scheduleLoadTimeout() {
        let generation = loadGeneration
        let timeout = loadTimeout
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.loadGeneration == generation, self.isRefreshing else { return }
            self.fail("課表更新逾時，請稍後再試")
        }
    }

    /// Waits for the load to end. A cancelled wait leaves the load running, bounded by its timeout.
    func refreshAndWait() async {
        refresh()
        let generation = loadGeneration
        while generation == loadGeneration && isRefreshing && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    // MARK: - WebView result handler

    func handleWebResult(_ result: ClassScheduleWebResult, generation: Int) {
        guard generation == loadGeneration, showWebView,
              let loadingAccount, loadingAccount == UserDefaults.standard.string(forKey: StorageKeys.username),
              let loadingSessionID, loadingSessionID == UserDefaults.standard.string(forKey: StorageKeys.authSessionID),
              !UserDefaults.standard.bool(forKey: "app.logoutCleanupPending") else { return }
        showWebView = false

        switch result {
        case .success(let rows):
            let wasAutomatic = isAutomatic
            finishOperation()
            var parsed = parseTableRows(rows)
            parsed.ownerSessionID = loadingSessionID
            parsed.coursesSince = parsed.fetchedAt
            if let previous = loadFromCache() {
                let isUnchanged = parsed.hasSameCourses(as: previous)
                if wasAutomatic, isUnchanged || parsed.periods.allSatisfy(\.courses.isEmpty) { return }
                if isUnchanged { parsed.coursesSince = previous.coursesSince ?? previous.fetchedAt }
            }
            schedule = parsed
            // Recalculate today's index now that we have the real day headers
            selectedDayIndex = todayDayIndex
            saveToCache(parsed)
            NotificationCenter.default.post(name: .classScheduleDidUpdate, object: nil)
            loadState = .fresh

        case .notAvailable(let message), .failure(let message):
            fail(message)

        case .sessionExpired:
            // Try a transparent SSO re-login first (only once per operation).
            // While re-auth is happening the user still sees the cached schedule
            // (or the loading spinner if there is no cache yet).
            // An automatic update must not bring up the login page; it is tried again later.
            guard !isAutomatic, !sessionRefreshAttempted else {
                fail("登入工作階段已過期，請重新登入")
                return
            }
            sessionRefreshAttempted = true
            // SSOSessionService bounds the re-login, which may wait for the user.
            timeoutTask?.cancel()
            timeoutTask = nil
            sessionRefreshTask?.cancel()
            sessionRefreshTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                // The school just rejected this session, so a recent login must not be reused.
                let refreshed = await SSOSessionService.shared.requestRefresh(force: true)
                // Let SwiftUI remove the finished WebView first, or the retry would keep
                // that one and never load.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self,
                      generation == self.loadGeneration else { return }
                guard loadingSessionID == UserDefaults.standard.string(forKey: StorageKeys.authSessionID) else {
                    self.fail("登入工作階段已過期，請重新登入")
                    return
                }
                guard refreshed else {
                    self.fail(SSOSessionService.shared.lastFailureMessage ?? "登入工作階段已過期，請重新登入")
                    return
                }
                // Shared cookie store is now refreshed – retry the schedule fetch
                self.scheduleLoadTimeout()
                self.showWebView = true
            }
        }
    }

    /// Ends the current load; anything it still delivers belongs to an old generation.
    private func finishOperation() {
        loadGeneration &+= 1
        sessionRefreshTask?.cancel()
        sessionRefreshTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        showWebView = false
        isRefreshing = false
        isFetchingInBackground = false
        sessionRefreshAttempted = false
        isAutomatic = false
    }

    /// A cached timetable stays on screen; only an empty screen shows the error.
    private func fail(_ message: String) {
        finishOperation()
        if schedule == nil { loadState = .error(message) }
    }

    // MARK: - HTML table → model

    private func parseTableRows(_ rows: [[String]]) -> ClassSchedule {
        guard rows.count > 1 else {
            return ClassSchedule(
                periods: [], dayCount: 5, dayHeaders: [], fetchedAt: now())
        }

        // Header row can be either:
        //   ["節次", "時間", "星期一", …]  (2 leading columns)
        //   ["節次時間", "星期一", …]       (1 combined leading column)
        // Dynamically find where the weekday columns start.
        let header = rows[0]
        let firstDayColumnIndex = header.firstIndex { $0.contains("星期") } ?? 2
        let dayHeaders = Array(header[firstDayColumnIndex...])
        let dayCount = dayHeaders.count

        var periods: [ClassPeriod] = []

        for row in rows.dropFirst() {
            guard row.count > firstDayColumnIndex else { continue }

            let periodId: String
            let timeRange: String

            if firstDayColumnIndex >= 2 {
                // Two separate leading columns: [period, time, courses...]
                periodId = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
                timeRange = row[1].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                // Single combined leading column: "第1節\n08:10~09:00"
                let combined = row[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = combined
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                periodId = parts.first ?? combined
                timeRange = parts.dropFirst().joined(separator: "\n")
            }

            guard !periodId.isEmpty else { continue }

            var courses: [Int: CourseInfo] = [:]
            for (dayIndex, cellText) in row.dropFirst(firstDayColumnIndex).enumerated() {
                guard dayIndex < dayCount else { break }
                let text = cellText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    courses[dayIndex] = CourseInfo(raw: text)
                }
            }

            periods.append(ClassPeriod(id: periodId, timeRange: timeRange, courses: courses))
        }

        return ClassSchedule(
            periods: periods,
            dayCount: dayCount,
            dayHeaders: dayHeaders,
            fetchedAt: now()
        )
    }

    // MARK: - Cache

    private func loadFromCache() -> ClassSchedule? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let decoded = try? JSONDecoder().decode(ClassSchedule.self, from: data),
              let sessionID = UserDefaults.standard.string(forKey: StorageKeys.authSessionID),
              decoded.ownerSessionID == sessionID
        else { return nil }
        // Repair App Group cache when upgrading from an App-only cached schedule.
        if let shared = UserDefaults(suiteName: appGroupIdentifier), shared.data(forKey: cacheKey) != data {
            shared.set(data, forKey: cacheKey)
            WidgetCenter.shared.reloadAllTimelines()
        }
        customCourses.syncShared()
        return decoded
    }

    private func saveToCache(_ schedule: ClassSchedule) {
        guard let sessionID = UserDefaults.standard.string(forKey: StorageKeys.authSessionID),
              schedule.ownerSessionID == sessionID,
              !UserDefaults.standard.bool(forKey: "app.logoutCleanupPending") else { return }
        if let data = try? JSONEncoder().encode(schedule) {
            UserDefaults.standard.set(data, forKey: cacheKey)
            UserDefaults(suiteName: appGroupIdentifier)?.set(data, forKey: cacheKey)
            customCourses.syncShared()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

}
