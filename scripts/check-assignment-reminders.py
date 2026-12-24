#!/usr/bin/env python3
"""Run the production AppState refresh flow and assignment reminder source with synthetic data.
Defaults, credentials, Moodle transport and the notification center are in-memory doubles:
no Keychain, network, simulator or real notification center is used.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = (root / "Core/Models/AppState.swift").read_text()
production = app[app.index("@MainActor\nfinal class AppState"):app.index("/// Successful academic years replace only")]
production += app[app.index("public extension String {"):app.index("#if canImport(ActivityKit)\n@available")]
service = (root / "Features/Moodle/Services/MoodleService.swift").read_text()
methods = "\n".join(re.search(r"    func " + name + r"\(.*?\n    \}", service, re.S)[0]
                    for name in ["fetchCourses", "fetchAssignments", "fetchUpcomingAssignments"])
moodle_error = service[service.index("enum MoodleError: LocalizedError"):service.index("// MARK: - String Extension")]
request = service[service.index("private func webServiceRequest("):].split("\n    }", 1)[0]
assert 'request.httpMethod = "POST"' in request and "request.httpBody = await MoodleRequestBody.form(fields)" in request, \
    "Course IDs must travel in a POST body: a long list would not fit in a URL"

stubs = r'''
import Foundation
import Combine

/// Shadows Foundation's type inside this module, so nothing touches real preferences.
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    init() {}
    init?(suiteName: String) {}
    func string(forKey key: String) -> String? { values[key] as? String }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
    func dictionaryRepresentation() -> [String: Any] { values }
    func removeAll() { values = [:] }
}
final class HTTPCookieStorage { static let shared = HTTPCookieStorage(); func removeCookies(since: Date) {} }
final class URLCache { static let shared = URLCache(); func removeAllCachedResponses() {} }
final class WKWebsiteDataStore {
    static func `default`() -> WKWebsiteDataStore { .init() }
    static func allWebsiteDataTypes() -> Set<String> { [] }
    func removeData(ofTypes: Set<String>, modifiedSince: Date) async {}
}
final class WidgetCenter { static let shared = WidgetCenter(); func reloadAllTimelines() {} }

final class Service {
    static let shared = Service()
    func clear() {}; func clearMemory() {}; func reset() {}; func cancel() {}; func stop() {}; func disable() {}
    func disableAutoRefresh() {}; func enableAutoRefresh() {}; func fetchEUNILink() {}; func retryCleanup() {}
    func scheduleIfNeeded() {}; func clearCredentials() {}; func setForeground(_ value: Bool) {}
    func report() async {}; func endAll() async {}
    func requestRefresh() async -> Bool { true }
    func renewIfNeeded() async -> Bool { true }
    func refreshFromScheduleCache(forceRebuild: Bool) async {}
    let euniFullURL: String? = "synthetic"
    func getSavedCredentials() -> (username: String, password: String)? { ("synthetic", "synthetic") }
}
typealias EventFavoritesStore = Service
typealias ScheduleExchangeStore = Service
typealias SSOTokenRenewer = Service
typealias SSOTokenStore = Service
typealias SSOSessionService = Service
typealias SSOEUNISettings = Service
typealias MoodleSessionManager = Service
typealias MailViewModel = Service
typealias NativeMailViewModel = Service
typealias UsageHeartbeatClient = Service
typealias LoginRepository = Service
typealias LibraryCodeService = Service
typealias ClassLiveActivityBackgroundRefreshCoordinator = Service
typealias ClassLiveActivityCoordinator = Service
final class LiveActivityRemoteClient {
    static let shared = LiveActivityRemoteClient(); static let consentKey = "consent"
    func stop() {}; func disable() {}; func retryCleanup() {}
}
struct StudentInfo { let name: String; let department: String; let grade: String }
struct AppliedEvent { let eventSerialID = ""; let name = ""; let eventTime = ""; let state = ""; let event_state = "" }
final class EventRegistrationClient {
    static let shared = EventRegistrationClient()
    let sessionRevision = UUID()
    var fail = false
    var calls = 0
    func reset() {}
    func appliedEvents() async throws -> [AppliedEvent] {
        calls += 1
        if fail { throw URLError(.notConnectedToInternet) }
        return []
    }
}
extension Notification.Name {
    static let classLiveActivitySettingDidChange = Notification.Name("classLiveActivitySettingDidChange")
    static let didChangeEventRegistration = Notification.Name("didChangeEventRegistration")
    static let didConfirmEventCancellation = Notification.Name("didConfirmEventCancellation")
}
struct CalendarDocument {}
final class AcademicCalendarStore {
    static let shared = AcademicCalendarStore()
    func refresh(year: Int, now: Date) async -> (document: CalendarDocument?, Void) { (nil, ()) }
}
enum CalendarNotificationSource {
    static func load(now: Date, existing: [PendingManagedNotification], owner: String?,
                     document: (Int, Date) async -> CalendarDocument?) async throws -> [ManagedNotification] { [] }
}

final class UNUserNotificationCenter {
    enum Status { case authorized, provisional, ephemeral, notDetermined, denied }
    struct Settings { let authorizationStatus: Status }
    enum Option { case alert, sound, badge }
    static let shared = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { shared }
    var status = Status.authorized
    var requests: [String: PendingManagedNotification] = [:]
    func notificationSettings() async -> Settings { Settings(authorizationStatus: status) }
    func requestAuthorization(options: [Option]) async throws -> Bool { true }
    func removeAllDeliveredNotifications() {}
}
final class SystemReminderNotificationCenter: ReminderNotificationCenter {
    private let center: UNUserNotificationCenter
    init(center: UNUserNotificationCenter = .current()) { self.center = center }
    func isAuthorized() async -> Bool { center.status == .authorized }
    func pending() async -> [PendingManagedNotification] { Array(center.requests.values) }
    func add(_ value: ManagedNotification, session: String) async throws {
        center.requests[value.id] = PendingManagedNotification(id: value.id, session: session, value: value)
    }
    func remove(_ ids: [String]) { ids.forEach { center.requests.removeValue(forKey: $0) } }
    func removeDelivered(_ ids: [String]) {}
}

final class MoodleService {
    static let shared = MoodleService()
    var isAuthenticated = true
    var userId: Int? = 1
    var functions: [String] = []
    var parameters: [[String: String]] = []
    var courses: [MoodleCourse] = []
    var assignments: [MoodleAssignment] = []
    var inaccessible: Set<Int> = []
    var unexplained: Set<Int> = []
    var failing: String?
    var held: String?
    var gate: CheckedContinuation<Void, Never>?
    func count(_ function: String) -> Int { functions.filter { $0 == function }.count }
    func resetCalls() { functions = []; parameters = [] }
    func release() { held = nil; gate?.resume(); gate = nil }
    func authenticate(username: String, password: String) async throws { fatalError("Session already exists") }
    func logout() {}
    private func callAPI<T: Decodable>(function: String, params: [String: String]) async throws -> T {
        functions.append(function); parameters.append(params)
        if held == function { await withCheckedContinuation { gate = $0 } }
        if failing == function { throw URLError(.timedOut) }
        if function == "core_enrol_get_users_courses" {
            return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(courses))
        }
        let ids = params.filter { $0.key.hasPrefix("courseids[") }.compactMap { Int($0.value) }
        // Answer in a different course order from the request, as a server may.
        let answered = ids.filter { !inaccessible.contains($0) && !unexplained.contains($0) }.sorted(by: >)
        let response = MoodleUpcomingAssignmentsResponse(
            courses: answered.map { id in .init(id: id, assignments: assignments.filter { $0.course == id }) },
            warnings: ids.filter(inaccessible.contains).map { .init(warningcode: "1", item: "course", itemid: $0) })
        return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(response))
    }
    // PRODUCTION_METHODS
}
'''.replace("    // PRODUCTION_METHODS", methods)

checks = r'''
let courseList = "core_enrol_get_users_courses"
let batch = "mod_assign_get_assignments"
extension AppState {
    /// Same file as the production class, so its private timestamp can be aged instead of waiting.
    func ageForegroundRefresh(_ seconds: TimeInterval) {
        lastNotificationForegroundRefresh = lastNotificationForegroundRefresh?.addingTimeInterval(-seconds)
    }
}
extension NotificationScheduler {
    func assignments() async throws -> [ManagedNotification] {
        try await scheduleAssignmentDeadlines(username: "synthetic", password: "synthetic")
    }
    func idle() async { await reconciler.waitForIdle() }

    /// The per-course implementation this replaced, kept as the reference result.
    func referenceAssignments() async throws -> [ManagedNotification] {
        var result: [ManagedNotification] = []
        let courses = try await MoodleService.shared.fetchCourses()
        var all: [(courseName: String, assignment: MoodleAssignment)] = []
        for course in courses {
            for assignment in try await MoodleService.shared.fetchAssignments(courseId: course.id) {
                all.append((course.cleanName, assignment))
            }
        }
        let now = Date()
        let upperBound = Calendar.current.date(byAdding: .day, value: 14, to: now) ?? now
        let candidates = all.filter {
            guard let due = $0.assignment.dueDateValue else { return false }
            return due > now && due <= upperBound
        }.sorted {
            ($0.assignment.dueDateValue ?? .distantFuture) < ($1.assignment.dueDateValue ?? .distantFuture)
        }.prefix(20)
        for item in candidates {
            guard let due = item.assignment.dueDateValue else { continue }
            let fireDate = due.addingTimeInterval(-24 * 60 * 60)
            guard fireDate > now else { continue }
            result.append(ManagedNotification(id: "notify.assignment.\(item.assignment.id)", category: .assignment,
                title: "作業即將截止",
                body: "\(item.assignment.name)（\(item.courseName)）將於 \(due.formatted(date: .abbreviated, time: .shortened)) 截止",
                fireDate: fireDate))
        }
        return result
    }
}

func require(_ result: @autoclosure () -> Bool, _ message: String) {
    if !result() { print("FAIL: \(message) calls=\(MoodleService.shared.functions)"); exit(1) }
}
func waitUntil(_ message: String, _ condition: () -> Bool) async {
    for _ in 0..<20000 { if condition() { return }; await Task.yield() }
    require(false, "never reached: \(message)")
}
/// Lets every queued main-actor task finish.
func settle() async {
    for _ in 0..<5 {
        for _ in 0..<500 { await Task.yield() }
        await NotificationScheduler.shared.idle()
    }
}
func course(_ id: Int, _ name: String) -> MoodleCourse {
    try! JSONDecoder().decode(MoodleCourse.self, from: Data("""
    {"id":\(id),"shortname":"","fullname":"","displayname":"\(name)(1151_\(id))","enrolledusercount":1,"idnumber":"1151_\(id)",
     "visible":1,"summary":"","format":"","showgrades":true,"startdate":0,"enddate":0,"isfavourite":false,"hidden":false}
    """.utf8))
}
func assignment(_ id: Int, _ course: Int, hours: Double?) -> MoodleAssignment {
    let due = hours.map { Int(Date().timeIntervalSince1970 + $0 * 3600) } ?? 0
    return try! JSONDecoder().decode(MoodleAssignment.self, from: Data("""
    {"id":\(id),"cmid":\(id + 1000),"course":\(course),"name":"合成作業 \(id)","duedate":\(due),"allowsubmissionsfromdate":0,"timemodified":0}
    """.utf8))
}

@main struct Checks {
    static func signIn(assignments: Bool = true, events: Bool = false) {
        let defaults = UserDefaults.standard
        defaults.removeAll()
        defaults.set("synthetic", forKey: StorageKeys.username)
        defaults.set("合成使用者", forKey: StorageKeys.name)
        defaults.set("系", forKey: StorageKeys.department)
        defaults.set("年級", forKey: StorageKeys.grade)
        defaults.set(assignments, forKey: "app.notification.assignmentDeadlineEnabled")
        defaults.set(events, forKey: "app.notification.eventReminderEnabled")
        UNUserNotificationCenter.shared.requests = [:]
        UNUserNotificationCenter.shared.status = .authorized
        MoodleService.shared.failing = nil
        MoodleService.shared.resetCalls()
        EventRegistrationClient.shared.fail = false
        EventRegistrationClient.shared.calls = 0
    }

    static func main() async throws {
        let moodle = MoodleService.shared, center = UNUserNotificationCenter.shared
        let user = User(username: "synthetic-b", name: "合成使用者 B", department: "系", grade: "年級")

        // Many courses, equal due dates across courses, >20 candidates and every window boundary.
        moodle.courses = [course(30, "課程丙"), course(10, "課程甲"), course(20, "課程乙"), course(40, "無作業")]
            + (100..<160).map { course($0, "歷年課程\($0)") }
        moodle.assignments = [assignment(1, 10, hours: 100), assignment(2, 30, hours: 100), assignment(3, 20, hours: 100),
            assignment(4, 10, hours: 23), assignment(5, 10, hours: -1), assignment(6, 20, hours: nil),
            assignment(7, 20, hours: 14 * 24 + 2), assignment(8, 30, hours: 14 * 24 - 2), assignment(9, 30, hours: 25)]
            + (0..<30).map { assignment(200 + $0, 100 + $0, hours: 150 + Double($0 / 4)) }
        let expected = try await NotificationScheduler.shared.referenceAssignments()
        require(moodle.functions.count == 65 && expected.count == 19, "reference makes 1 + N requests and hits the limit of 20")
        moodle.resetCalls()
        let actual = try await NotificationScheduler.shared.assignments()
        require(actual == expected, "same identifiers, order, text and fire dates as per-course logic")
        require(actual.contains { $0.id == "notify.assignment.2" && $0.body.contains("（課程丙）") }, "course name belongs to the assignment")
        require(moodle.functions == [courseList, batch], "one course list and one batch request")
        require(moodle.parameters[1].count == 64, "every course is requested once")
        moodle.courses = []; moodle.resetCalls()
        let none = try await NotificationScheduler.shared.assignments()
        require(none.isEmpty && moodle.functions == [courseList], "no courses needs no batch")
        print("PASS: 64 courses use 2 requests instead of 65 with identical reminders")

        moodle.courses = [course(1, "課程一"), course(2, "課程二")]
        moodle.assignments = [assignment(1, 1, hours: 72), assignment(2, 2, hours: 96)]
        let both: Set = ["notify.assignment.1", "notify.assignment.2"]

        // Launch: the scene becomes active while the restored session is still refreshing.
        signIn()
        moodle.held = courseList
        var state = AppState()
        await waitUntil("launch refresh") { moodle.gate != nil }
        let foreground = Task { await state.applicationDidBecomeActive() }
        let again = Task { await state.applicationDidBecomeActive() }
        for _ in 0..<500 { await Task.yield() }
        moodle.release()
        await foreground.value; await again.value; await settle()
        require(moodle.functions == [courseList, batch], "one launch produces one refresh")
        require(Set(center.requests.keys) == both, "launch schedules reminders")
        // Launch: the scene becomes active before the refresh task has started, and after it ended.
        signIn()
        state = AppState()
        await state.applicationDidBecomeActive(); await settle()
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch], "immediate or late activation does not repeat the launch refresh")
        print("PASS: launch and scene activation share one refresh")

        state.ageForegroundRefresh(290); moodle.resetCalls()
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions.isEmpty, "no foreground refresh within five minutes")
        state.ageForegroundRefresh(20)
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch], "foreground refresh after five minutes")
        for name in [Notification.Name.classScheduleDidUpdate, .didChangeEventRegistration, Notification.Name("didChangeEventRegistrationSession")] {
            moodle.resetCalls()
            NotificationCenter.default.post(name: name, object: nil)
            await settle()
            require(moodle.functions == [courseList, batch], "\(name.rawValue) always refreshes")
            require(Set(center.requests.keys) == both, "\(name.rawValue) leaves reminders scheduled")
        }
        moodle.resetCalls()
        await state.setAssignmentNotificationsEnabled(false); await settle()
        require(center.requests.isEmpty && moodle.functions.isEmpty, "switching off removes reminders")
        await state.setAssignmentNotificationsEnabled(true); await settle()
        require(moodle.functions == [courseList, batch] && Set(center.requests.keys) == both, "switching on refreshes at once")
        print("PASS: five-minute foreground, timetable, event, session and settings triggers still refresh")

        // Failure and incomplete answers keep what is scheduled.
        for failure in [courseList, batch] {
            moodle.failing = failure
            await state.refreshNotificationSchedules()
            require(Set(center.requests.keys) == both, "\(failure) failure keeps reminders")
        }
        moodle.failing = nil; moodle.unexplained = [2]
        await state.refreshNotificationSchedules()
        require(Set(center.requests.keys) == both, "a course missing without a reason keeps reminders")
        moodle.unexplained = []; moodle.inaccessible = [2]
        moodle.assignments.append(assignment(3, 1, hours: 120))
        await state.refreshNotificationSchedules()
        require(Set(center.requests.keys) == ["notify.assignment.1", "notify.assignment.3"],
                "a course Moodle names as inaccessible does not block the others")
        moodle.inaccessible = []; moodle.assignments.removeLast()
        await state.refreshNotificationSchedules()
        require(Set(center.requests.keys) == both, "the course returns with its reminders")
        print("PASS: failures keep reminders; only a course named inaccessible is left out")

        // Cancellation stops before the batch request and changes nothing.
        moodle.resetCalls(); moodle.held = courseList
        let cancelled = Task { try await NotificationScheduler.shared.assignments() }
        await waitUntil("cancellable read") { moodle.gate != nil }
        cancelled.cancel(); moodle.release()
        do { _ = try await cancelled.value; require(false, "cancelled read returned") } catch is CancellationError {}
        require(moodle.functions == [courseList], "no batch request after cancellation")
        moodle.held = batch
        let superseded = Task { await state.refreshNotificationSchedules() }
        await waitUntil("batch in flight") { moodle.gate != nil }
        moodle.assignments = [assignment(2, 2, hours: 96)]
        let newer = Task { await state.refreshNotificationSchedules() }
        for _ in 0..<500 { await Task.yield() }
        moodle.release()
        _ = await superseded.value; _ = await newer.value
        require(Set(center.requests.keys) == ["notify.assignment.2"], "a newer refresh wins")
        moodle.assignments.append(assignment(1, 1, hours: 72))
        print("PASS: cancellation and superseded refresh")

        // A launch refresh that did not happen leaves the foreground path free to do it.
        signIn(); moodle.failing = batch
        moodle.held = courseList
        state = AppState()
        await waitUntil("failing launch") { moodle.gate != nil }
        let retry = Task { await state.applicationDidBecomeActive() }
        for _ in 0..<500 { await Task.yield() }
        moodle.release()
        await waitUntil("launch failure") { moodle.count(batch) == 1 }
        moodle.failing = nil
        await retry.value; await settle()
        require(moodle.count(batch) == 2 && Set(center.requests.keys) == both, "foreground retries a failed launch refresh")
        signIn(events: true); EventRegistrationClient.shared.fail = true
        state = AppState(); await settle()
        await state.applicationDidBecomeActive(); await settle()
        require(EventRegistrationClient.shared.calls == 2, "foreground retries a failed event read")
        signIn(); center.status = .denied
        state = AppState(); await settle()
        require(moodle.functions.isEmpty, "no request without notification permission")
        center.status = .authorized // allowed in iOS Settings, then back to the app
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch] && Set(center.requests.keys) == both, "foreground refreshes once authorized")
        // The timetable cache is local: its absence must not repeat the Moodle requests.
        signIn(); UserDefaults.standard.set(true, forKey: "app.notification.classReminderEnabled")
        state = AppState(); await settle()
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch], "missing timetable cache does not repeat the launch refresh")
        print("PASS: failed, unauthorized and unauthenticated launch refreshes are retried on activation")

        // Signed out at launch, then login; then a switch to another account within five minutes.
        signIn(); UserDefaults.standard.removeAll()
        state = AppState()
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions.isEmpty, "signed out does nothing")
        for round in 1...2 {
            UserDefaults.standard.set(true, forKey: "app.notification.assignmentDeadlineEnabled")
            state.notificationSettings = .load()
            moodle.resetCalls()
            state.login(user: user)
            await state.applicationDidBecomeActive(); await settle()
            require(moodle.functions == [courseList, batch], "login \(round) refreshes exactly once")
            require(center.requests.values.allSatisfy { $0.session == UserDefaults.standard.string(forKey: StorageKeys.authSessionID) }
                    && Set(center.requests.keys) == both, "reminders belong to login \(round)")
            state.logout()
            await waitUntil("logout cleanup") { !state.isLoggingOut }
            await settle()
            require(center.requests.isEmpty, "logout removes reminders")
        }
        // A login whose own refresh failed is retried even though the last account refreshed moments ago.
        UserDefaults.standard.set(true, forKey: "app.notification.assignmentDeadlineEnabled")
        moodle.failing = batch
        state.login(user: user); await settle()
        moodle.failing = nil; moodle.resetCalls()
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch] && Set(center.requests.keys) == both, "account switch resets the five-minute limit")
        // The old account's launch refresh ends after logout: it must not count for the next account.
        moodle.held = courseList
        state.login(user: user)
        await waitUntil("old account in flight") { moodle.gate != nil }
        state.logout(); moodle.release()
        await waitUntil("logout cleanup") { !state.isLoggingOut }
        await settle()
        UserDefaults.standard.set(true, forKey: "app.notification.assignmentDeadlineEnabled")
        moodle.resetCalls()
        state.login(user: user)
        await state.applicationDidBecomeActive(); await settle()
        require(moodle.functions == [courseList, batch] && Set(center.requests.keys) == both, "late old-account refresh does not suppress the next one")
        print("PASS: login refreshes once; logout and account switch refresh immediately")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="niu-assignment-reminders-") as directory:
    folder = Path(directory)
    source = folder / "Checks.swift"
    source.write_text("\n".join([stubs, moodle_error, production, checks]))
    binary = folder / "checks"
    files = ["Core/Models/User.swift", "NIU-LiveActivities/ClassScheduleModels.swift",
             "Features/Moodle/Models/MoodleModels.swift", "Features/Moodle/Upcoming/MoodleUpcomingModels.swift",
             "Features/EventRegistration/Reminders/EventReminderScheduler.swift"]
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    *[str(root / path) for path in files], str(source), "-o", str(binary)], check=True)
    # Logout deletes a folder in the temporary directory; keep that inside this test's own folder.
    subprocess.run([str(binary)], env={**os.environ, "TMPDIR": str(folder)}, check=True, timeout=120)
