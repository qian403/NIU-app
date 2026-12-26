#!/usr/bin/env python3
"""Exercise the production timetable loading lifecycle with synthetic responses and isolated storage."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
web = (ROOT / "Features/ClassSchedule/Services/ClassScheduleWebView.swift").read_text()
result_enum = web[web.index("enum ClassScheduleWebResult {"):web.index("// MARK: - UIViewRepresentable wrapper")]
error_handler = web[web.index("private func handleNavigationError"):web.index("func webViewWebContentProcessDidTerminate")]
for callback in ["didFailProvisionalNavigation navigation", "didFail navigation"]:
    body = web[web.index(callback):].split("}", 1)[0]
    assert "handleNavigationError(error)" in body, f"{callback} must share the cancellation rule"
terminated = web[web.index("func webViewWebContentProcessDidTerminate"):].split("}", 1)[0]
assert "finish(.failure(" in terminated, "A dead web process must end the load"

CHECKS = r'''
import Foundation

enum StorageKeys {
    static let username = "app.user.username"
    static let authSessionID = "app.auth.sessionID"
}
extension Notification.Name { static let classScheduleDidUpdate = Notification.Name("fixtureScheduleUpdate") }
final class MemoryDefaults: UserDefaults {
    nonisolated(unsafe) static let app = MemoryDefaults(suiteName: nil)!
    nonisolated(unsafe) static let group = MemoryDefaults(suiteName: nil)!
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}
struct CampusCalendarDocument {}
enum CampusCalendarDate { static func academicYear(at date: Date) -> Int { 115 } }
actor AcademicCalendarStore {
    static let shared = AcademicCalendarStore()
    func cached(year: Int) -> (document: CampusCalendarDocument?, stale: Bool) { (nil, false) }
}
@MainActor final class SSOSessionService {
    static let shared = SSOSessionService()
    var requests = 0
    var unforced = 0
    var completesImmediately = false
    var lastFailureMessage: String?
    var pending: CheckedContinuation<Bool, Never>?
    func requestRefresh(force: Bool = false) async -> Bool {
        requests += 1
        if !force { unforced += 1 }
        if completesImmediately { return true }
        return await withCheckedContinuation { pending = $0 }
    }
    func complete(_ success: Bool) { pending?.resume(returning: success); pending = nil }
}
final class NavigationErrors {
    var results: [ClassScheduleWebResult] = []
    func finish(_ result: ClassScheduleWebResult) { results.append(result) }
    func report(_ domain: String, _ code: Int) -> Int {
        handleNavigationError(NSError(domain: domain, code: code)); return results.count
    }
    ERROR_HANDLER
}

func require(_ condition: @autoclosure () -> Bool, _ message: String) { precondition(condition(), message) }
let rows = [["節次時間", "星期一"], ["第1節\n08:10~09:00", "合成課程"]]
let timeoutMessage = "課表更新逾時，請稍後再試"

@main struct Checks {
    @MainActor static func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
    @MainActor static func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            require(ContinuousClock.now < deadline, message)
            try await pause(5)
        }
    }
    @MainActor static func model(_ milliseconds: Int = 300) -> ClassScheduleViewModel {
        ClassScheduleViewModel(loadTimeout: .milliseconds(milliseconds))
    }
    @MainActor static func main() async throws {
        let defaults = MemoryDefaults.app
        let service = SSOSessionService.shared
        defaults.set("synthetic", forKey: StorageKeys.username)
        defaults.set("session-1", forKey: StorageKeys.authSessionID)

        // First load that never reports.
        let stuck = model()
        stuck.loadSchedule()
        let stuckGeneration = stuck.loadGeneration
        require(stuck.loadState == .loading && stuck.showWebView, "a first load starts the hidden page")
        try await waitUntil("a stuck first load must time out") { stuck.loadState == .error(timeoutMessage) }
        require(!stuck.showWebView && !stuck.isRefreshing, "timeout releases the WebView")
        stuck.handleWebResult(.success(rows), generation: stuckGeneration)
        require(stuck.schedule == nil && stuck.loadState == .error(timeoutMessage), "late result after timeout is ignored")
        stuck.refresh()
        require(stuck.loadState == .loading && stuck.showWebView, "retry after timeout starts again")
        stuck.handleWebResult(.success(rows), generation: stuckGeneration)
        require(stuck.schedule == nil && stuck.showWebView, "the old page cannot answer the retry")
        stuck.cancelLoading()
        print("PASS: stuck first load times out, releases the WebView, ignores late results and can retry")

        // Pull-to-refresh during the first load joins it, and a cancelled wait does not kill it.
        let joined = model(500)
        joined.loadSchedule()
        let joinedGeneration = joined.loadGeneration
        var returned = false
        let waiting = Task { await joined.refreshAndWait(); returned = true }
        let abandoned = Task { await joined.refreshAndWait() }
        try await pause(50)
        joined.refresh()
        joined.loadSchedule()
        require(!returned && joined.loadGeneration == joinedGeneration && joined.showWebView, "refresh joins the load in progress")
        abandoned.cancel()
        await abandoned.value
        require(joined.showWebView && joined.isRefreshing, "a cancelled wait leaves the load running")
        await waiting.value
        require(joined.loadState == .error(timeoutMessage), "the joined wait ends with the load")
        print("PASS: refresh during a first load waits for that load and always ends")

        // Cancelling stops the timeout.
        let cancelled = model(100)
        cancelled.loadSchedule()
        cancelled.cancelLoading()
        require(cancelled.loadState == .idle && !cancelled.showWebView && !cancelled.isRefreshing, "cancel leaves no spinner")
        try await pause(250)
        require(cancelled.loadState == .idle, "cancel stops the timeout")
        let replaced = model(400)
        replaced.loadSchedule()
        try await pause(250)
        replaced.cancelLoading()
        replaced.loadSchedule()
        try await pause(250)
        require(replaced.loadState == .loading && replaced.showWebView, "a cancelled load's timeout cannot end its successor")
        replaced.cancelLoading()
        print("PASS: cancel stops the timeout and allows a fresh load")

        // Re-login has its own budget; loading gets a new one afterwards.
        let expired = model(200)
        expired.loadSchedule()
        expired.handleWebResult(.sessionExpired, generation: expired.loadGeneration)
        try await waitUntil("re-login must start") { service.pending != nil }
        try await pause(500)
        require(expired.loadState == .loading && expired.isRefreshing && !expired.showWebView, "network timeout must not cut off re-login")
        expired.loadSchedule()
        expired.refresh()
        require(!expired.showWebView && service.requests == 1, "no second load starts during re-login")
        service.complete(true)
        try await waitUntil("loading resumes after re-login") { expired.showWebView }
        try await waitUntil("the timeout restarts after re-login") { expired.loadState == .error(timeoutMessage) }

        let twice = model(2_000)
        service.completesImmediately = true
        twice.loadSchedule()
        twice.handleWebResult(.sessionExpired, generation: twice.loadGeneration)
        await Task.yield()
        require(!twice.showWebView, "the finished WebView must be removed before the retry")
        try await waitUntil("an immediate re-login retries") { twice.showWebView }
        twice.handleWebResult(.sessionExpired, generation: twice.loadGeneration)
        require(twice.loadState == .error("登入工作階段已過期，請重新登入") && service.requests == 2, "re-login happens once per load")
        service.completesImmediately = false

        // The reason for a failed re-login is shown, and the load ends.
        let rejected = model()
        rejected.loadSchedule()
        rejected.handleWebResult(.sessionExpired, generation: rejected.loadGeneration)
        try await waitUntil("re-login must start") { service.pending != nil }
        service.lastFailureMessage = "合成失敗原因"
        service.complete(false)
        try await waitUntil("a failed re-login ends the load") { rejected.loadState == .error("合成失敗原因") }
        require(!rejected.showWebView && !rejected.isRefreshing, "a failed re-login releases the load")
        service.lastFailureMessage = nil

        let abandonedLogin = model()
        abandonedLogin.loadSchedule()
        abandonedLogin.handleWebResult(.sessionExpired, generation: abandonedLogin.loadGeneration)
        try await waitUntil("re-login must start") { service.pending != nil }
        abandonedLogin.cancelLoading()
        service.complete(true)
        try await pause(200)
        require(!abandonedLogin.showWebView && abandonedLogin.loadState == .idle, "a dismissed screen's re-login loads nothing")
        require(service.unforced == 0, "an expired session must never reuse a recent login")
        print("PASS: re-login is not cut off, the timeout restarts afterwards, one re-login per load")

        // School message without a timetable.
        let closed = model()
        closed.loadSchedule()
        closed.handleWebResult(.notAvailable("暫不開放"), generation: closed.loadGeneration)
        require(closed.loadState == .error("暫不開放") && !closed.isRefreshing, "the school's message is shown")

        // Another session's answer is dropped.
        let switched = model()
        switched.loadSchedule()
        defaults.set("session-2", forKey: StorageKeys.authSessionID)
        switched.handleWebResult(.success(rows), generation: switched.loadGeneration)
        require(switched.schedule == nil, "a result for the previous session is ignored")
        switched.cancelLoading()
        defaults.set("session-1", forKey: StorageKeys.authSessionID)
        print("PASS: school message shown, previous session ignored")

        // With a cached timetable, failures stay silent.
        let first = model()
        first.loadSchedule()
        first.handleWebResult(.success(rows), generation: first.loadGeneration)
        require(first.loadState == .fresh && !first.isRefreshing, "a result ends the load")
        try await pause(400)
        require(first.loadState == .fresh, "success stops the timeout")
        let cached = model()
        cached.loadSchedule()
        require(cached.loadState == .cached && !cached.showWebView, "a cached timetable needs no network")
        let content = cached.schedule?.fetchedAt
        let refresh = Task { await cached.refreshAndWait() }
        try await waitUntil("refresh starts") { cached.showWebView }
        require(cached.isFetchingInBackground && cached.loadState == .cached, "cache stays visible while refreshing")
        await refresh.value
        require(cached.loadState == .cached && content != nil && cached.schedule?.fetchedAt == content && !cached.showWebView
                && !cached.isFetchingInBackground, "timeout keeps the cached timetable")
        print("PASS: cached timetable survives a timeout")

        let errors = NavigationErrors()
        require(errors.report(NSURLErrorDomain, NSURLErrorCancelled) == 0, "a superseded navigation is not a failure")
        require(errors.report("WebKitErrorDomain", 102) == 0, "an interrupted frame load is not a failure")
        require(errors.report(NSURLErrorDomain, NSURLErrorNotConnectedToInternet) == 1, "offline is a failure")
        print("PASS: cancelled navigations are not failures")
    }
}
'''.replace("ERROR_HANDLER", error_handler)

# Keep every preference in memory: neither this Mac's defaults nor a real App Group is opened.
def isolated(source):
    for real, memory in [("UserDefaults.standard", "MemoryDefaults.app"), ("defaults = .standard", "defaults = MemoryDefaults.app"),
                         ("UserDefaults(suiteName: appGroupIdentifier)", "Optional(MemoryDefaults.group)")]:
        source = source.replace(real, memory)
    assert ".standard" not in source and "suiteName:" not in source, "A new preference store needs isolating here"
    return source


with tempfile.TemporaryDirectory(prefix="niu-schedule-loading-") as directory:
    folder = Path(directory)
    sources = []
    for path in ["NIU-LiveActivities/ClassScheduleModels.swift", "NIU-LiveActivities/CustomCourseModels.swift",
                 "Features/ClassSchedule/Services/CustomCourseStore.swift",
                 "Features/ClassSchedule/ViewModels/ClassScheduleViewModel.swift"]:
        copy = folder / Path(path).name
        copy.write_text(isolated((ROOT / path).read_text()))
        sources.append(str(copy))
    checks = folder / "Checks.swift"
    checks.write_text(result_enum + CHECKS)
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-module-cache-path", str(folder / "ModuleCache"),
                    "-parse-as-library", *sources, str(checks), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=60)
