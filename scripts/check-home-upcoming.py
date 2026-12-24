#!/usr/bin/env python3
"""Compile the production home 最近待繳 loading/preview logic with offline doubles; no service or Keychain."""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "Features/Moodle"
section = (ROOT / "Features/Home/Views/HomeUpcomingSection.swift").read_text()
load = re.search(r"    private func load\(\) async \{.*?\n    \}", section, re.S)[0].replace("private func", "func")
request = re.search(r"    private var request: Int \{.*?\}\n", section)[0]
preview = section[section.index("extension MoodleUpcomingViewModel {"):]
repositories = (BASE / "Repositories/MoodleRepositories.swift").read_text()
course_protocol = repositories[repositories.index("@MainActor\nprotocol MoodleSessionProviding"):
                               repositories.index("@MainActor\nprotocol MoodleForumAPIClientProtocol")]
course_protocol += repositories[repositories.index("@MainActor\nprotocol MoodleCourseRepositoryProtocol"):
                                repositories.index("@MainActor\nprotocol MoodleAnnouncementsRepositoryProtocol")]
course_protocol += "extension MoodleService: MoodleCourseListAPIClientProtocol {}\n"
model_source = (BASE / "ViewModels/MoodleViewModel.swift").read_text()
model = model_source.split("// MARK: - Schedule")[0]
model += "enum MoodleScheduleCourseLookupViewModel {\n" + re.search(
    r"    static func currentSemesterCode\(.*?\n    \}", model_source, re.S)[0] + "\n}\n"
model += re.search(r"nonisolated enum ScheduleClock \{.*?\n\}",
                   (ROOT / "NIU-LiveActivities/ClassScheduleModels.swift").read_text(), re.S)[0]
service = (BASE / "Services/MoodleService.swift").read_text()
moodle_error = service[service.index("enum MoodleError: LocalizedError"):service.index("// MARK: - String Extension")]

checks = r'''
import Foundation
import Combine
@MainActor final class MoodleService {
    static var shared: MoodleService { fatalError("Live service must never be created") }
    var sessionRevision: Int { 0 }
    var isAuthenticated: Bool { fatalError() }
    func authenticate(username: String, password: String) async throws { fatalError() }
    func fetchCourses() async throws -> [MoodleCourse] { fatalError() }
    var calendarCapability: MoodleCalendarCapability { fatalError() }
    func fetchActionEvents(from: Int, to: Int, after: Int, limit: Int) async throws -> MoodleCalendarActionEvents { fatalError() }
    func fetchAssignments(courseId: Int) async throws -> [MoodleAssignment] { fatalError() }
    func fetchUpcomingAssignments(courseIDs: [Int]) async throws -> [MoodleAssignment] { fatalError() }
    func fetchSubmissionStatus(assignId: Int) async throws -> MoodleSubmissionStatus { fatalError() }
}
@MainActor final class LoginRepository {
    static let shared = LoginRepository()
    var saved: (username: String, password: String)?
    func getSavedCredentials() -> (username: String, password: String)? { saved }
}
@MainActor final class Courses: MoodleCourseRepositoryProtocol {
    var isAuthenticated = true
    var calls = 0
    /// Like MoodleService: the session notification is posted before the token arrives.
    func authenticate(username: String, password: String) async throws {
        NotificationCenter.default.post(name: .moodleSessionDidChange, object: nil)
        await Task.yield()
        isAuthenticated = true
    }
    func fetchCourses(notBefore: ContinuousClock.Instant?) async throws -> [MoodleCourse] {
        calls += 1
        return [syntheticCourse(1, "1151")]
    }
}
func syntheticCourse(_ id: Int, _ semester: String) -> MoodleCourse {
    MoodleCourse(id: id, shortname: "合成", fullname: "合成", displayname: "合成", enrolledusercount: 1,
        idnumber: "\(semester)_CS\(id)", visible: 1, summary: "", format: "topics", courseimage: nil, showgrades: true,
        progress: nil, completed: false, startdate: 0, enddate: 0, lastaccess: 0, isfavourite: false, hidden: false)
}
/// Transport double under the production repositories; counts every request.
@MainActor final class Client: MoodleCourseListAPIClientProtocol, MoodleUpcomingAPIClientProtocol {
    var sessionRevision = 0
    let calendarCapability = MoodleCalendarCapability()
    var isAuthenticated = true
    var courseCalls = 0, calendarCalls = 0, assignmentCalls = 0
    var assignments: [MoodleAssignment] = []
    var fails = false
    var holds = false
    var held: [CheckedContinuation<Void, Never>] = []
    var counts: [Int] { [courseCalls, calendarCalls, assignmentCalls] }
    private func answer() async throws {
        if holds { await withCheckedContinuation { held.append($0) } }
        try Task.checkCancellation()
        if fails { throw URLError(.notConnectedToInternet) }
    }
    func wait(_ count: Int) async { while held.count < count { await Task.yield() } }
    func release() { holds = false; let waiting = held; held = []; waiting.forEach { $0.resume() } }
    func authenticate(username: String, password: String) async throws { fatalError() }
    func fetchCourses() async throws -> [MoodleCourse] {
        courseCalls += 1
        try await answer()
        return [syntheticCourse(1, "1151"), syntheticCourse(2, "1142")]
    }
    func fetchActionEvents(from: Int, to: Int, after: Int, limit: Int) async throws -> MoodleCalendarActionEvents {
        calendarCalls += 1
        try await answer()
        return .init(events: [], lastid: nil)
    }
    func fetchUpcomingAssignments(courseIDs: [Int]) async throws -> [MoodleAssignment] {
        assignmentCalls += 1
        // Read before waiting, like a server that answers slowly.
        let current = assignments
        try await answer()
        return current.filter { courseIDs.contains($0.course) }
    }
    func fetchAssignments(courseId: Int) async throws -> [MoodleAssignment] { fatalError() }
    func fetchSubmissionStatus(assignId: Int) async throws -> MoodleSubmissionStatus {
        .init(lastattempt: .init(submission: .init(id: assignId, status: "new", timemodified: nil, plugins: nil), graded: false))
    }
    func changeAccount() {
        sessionRevision += 1
        NotificationCenter.default.post(name: .moodleSessionDidChange, object: self)
    }
}
@MainActor final class Upcoming: MoodleUpcomingRepositoryProtocol {
    var sessionRevision = 0
    var calls = 0
    var items: [MoodleUpcomingItem] = []
    var fails = false
    var holds = false
    var pending: [CheckedContinuation<Void, Never>] = []
    func fetchUpcoming(courses: [MoodleCourse], now: Date, notBefore: ContinuousClock.Instant?) async throws -> [MoodleUpcomingItem] {
        calls += 1
        if holds { await withCheckedContinuation { pending.append($0) } }
        if fails { throw URLError(.notConnectedToInternet) }
        return items
    }
    func resolveAssignment(_ item: MoodleUpcomingItem) async throws -> MoodleAssignment { fatalError() }
    func wait(_ count: Int) async { while pending.count < count { await Task.yield() } }
}
@MainActor final class Section {
    var refreshRequest = 0
    var retry = 0
    var isLoading = true
    let courses: MoodleViewModel
    let model: MoodleUpcomingViewModel
    init(_ courses: any MoodleCourseRepositoryProtocol, _ upcoming: any MoodleUpcomingRepositoryProtocol, now: Date) {
        self.courses = MoodleViewModel(repository: courses)
        model = MoodleUpcomingViewModel(repository: upcoming, clock: { now })
    }
''' + request + load + r'''
}
@main struct Checks {
    @MainActor static func main() async {
        let now = Date(timeIntervalSince1970: 1791172800)
        func item(_ id: Int, _ hours: Double, cutoff: Double? = nil) -> MoodleUpcomingItem {
            .init(assignmentID: id, courseID: 1, name: "作業\(id)", courseName: "合成", dueDate: now.addingTimeInterval(hours * 3600),
                  cutoffDate: cutoff.map { now.addingTimeInterval($0 * 3600) })
        }
        let courses = Courses(), upcoming = Upcoming()
        let section = Section(courses, upcoming, now: now)
        upcoming.items = [item(1, 50), item(2, -30, cutoff: -1), item(3, 5), item(4, -20, cutoff: 1), item(5, 30)]
        await section.load()
        precondition(section.model.homePreview(now: now).map(\.id) == [4, 3, 5])
        // Two hours later, without a reload, 4 has passed its cut-off while still sorted first.
        precondition(section.model.homePreview(now: now.addingTimeInterval(7200)).map(\.id) == [3, 5, 1])
        print("PASS: closed work is excluded before the three-item limit, also when it closes after loading")

        await section.load()
        precondition(courses.calls == 1 && upcoming.calls == 1 && !section.isLoading)
        section.refreshRequest += 1
        await section.load()
        precondition(courses.calls == 2 && upcoming.calls == 2)
        await section.load()
        precondition(courses.calls == 2 && upcoming.calls == 2)
        print("PASS: reappearing never refetches; a refresh request refetches exactly once")

        upcoming.fails = true
        section.refreshRequest += 1
        await section.load()
        precondition(section.model.refreshError != nil && section.model.homePreview(now: now).count == 3)
        upcoming.fails = false
        upcoming.items = [item(2, -30, cutoff: -1)]
        section.retry += 1
        await section.load()
        precondition(section.model.refreshError == nil && section.model.homePreview(now: now).isEmpty)
        print("PASS: failed refresh keeps rows, retry recovers, and only closed work counts as nothing due")

        // Leaving mid-refresh keeps the rows; the next appearance finishes the load.
        upcoming.items = [item(3, 5)]
        upcoming.holds = true
        section.refreshRequest += 1
        let left = Task { await section.load() }
        await upcoming.wait(1)
        left.cancel()
        upcoming.holds = false
        upcoming.pending[0].resume()
        await left.value
        precondition(section.model.items.map(\.id) == [2] && section.isLoading)
        await section.load()
        precondition(section.model.items.map(\.id) == [3] && !section.isLoading)
        print("PASS: a cancelled load publishes nothing and is completed on return")

        // Signing in elsewhere resets the model while no load is running.
        NotificationCenter.default.post(name: .moodleSessionDidChange, object: nil)
        precondition(section.model.items.isEmpty && section.model.state == .loading && !section.isLoading)
        await section.load()
        precondition(section.model.items.map(\.id) == [3])

        let failing = Upcoming(); failing.fails = true
        let first = Section(Courses(), failing, now: now)
        await first.load()
        guard case .failed = first.model.state, !first.isLoading else { fatalError("Expected failure") }
        failing.fails = false
        first.retry += 1
        await first.load()
        precondition(first.model.state == .empty)

        let signedOut = Courses(); signedOut.isAuthenticated = false
        let login = Section(signedOut, upcoming, now: now)
        await login.load()
        guard case .failed = login.model.state, !login.isLoading else { fatalError("Missing credentials left a spinner") }
        // The section's own sign-in also posts the reset; the same load must still finish.
        LoginRepository.shared.saved = ("synthetic", "synthetic")
        login.retry += 1
        await login.load()
        precondition(login.model.items.map(\.id) == [3] && !login.isLoading && signedOut.calls == 1)
        print("PASS: session reset clears rows and recovers; first failure, missing credentials and own sign-in never leave a spinner")

        // Home and M 園區 on the production repositories, sharing what the live app shares.
        let client = Client()
        let courseCache = MoodleRequestCache<[MoodleCourse]>(), upcomingCache = MoodleRequestCache<[MoodleUpcomingItem]>()
        func assignment(_ id: Int, course: Int = 1, hours: Double) -> MoodleAssignment {
            .init(id: id, cmid: id + 1000, course: course, name: "作業\(id)", intro: "",
                  duedate: Int(now.timeIntervalSince1970 + hours * 3600), allowsubmissionsfromdate: 0, grade: nil, timemodified: 0)
        }
        func screen(_ date: Date? = nil) -> Section {
            Section(MoodleCourseRepository(client: client, cache: courseCache),
                    MoodleUpcomingRepository(client: client, cache: upcomingCache), now: date ?? now)
        }
        // MoodleView.loadWithCredentials.
        func enter(_ moodle: Section, force: Bool = false) async {
            await moodle.courses.loadHome(upcoming: moodle.model, request: 0, force: force) { nil }
        }
        func ids(_ section: Section) -> [Int] { section.model.items.map(\.id) }
        // 12 leaves the 7-day window ten seconds after `now`.
        client.assignments = [assignment(10, hours: 5), assignment(11, course: 2, hours: 5), assignment(12, hours: -7 * 24 + 10 / 3600)]
        let home = screen(), moodle = screen()
        await home.load()
        precondition(client.counts == [1, 1, 1] && ids(home) == [12, 10])
        await enter(moodle)
        precondition(client.counts == [1, 1, 1] && ids(moodle) == ids(home), "Entering M 園區 repeated requests: \(client.counts)")
        let later = screen(now.addingTimeInterval(30))
        await later.load()
        precondition(client.counts == [1, 1, 1] && ids(later) == [10] && later.model.now == now.addingTimeInterval(30))
        // MoodleView's semester picker.
        moodle.model.invalidate(); moodle.courses.selectedSemester = "114-2"
        await enter(moodle)
        precondition(client.counts == [1, 2, 2] && ids(moodle) == [11] && ids(home) == [12, 10])
        moodle.model.invalidate(); moodle.courses.selectedSemester = "115-1"
        await enter(moodle)
        precondition(client.counts == [1, 2, 2] && ids(moodle) == [12, 10])
        print("PASS: Home then M 園區 makes one set of requests; reused results follow the current time and stay per semester")

        client.assignments.append(assignment(13, hours: 6))
        await enter(moodle, force: true)
        precondition(client.counts == [2, 3, 3] && ids(moodle) == [12, 10, 13])
        home.refreshRequest += 1
        await home.load()
        precondition(client.counts == [3, 4, 4] && ids(home) == [12, 10, 13])
        home.retry += 1
        await home.load()
        await home.model.reload()
        precondition(client.counts == [4, 6, 6])
        // Left mid-refresh: coming back still finishes it instead of reusing the older list.
        client.assignments.append(assignment(14, hours: 7))
        client.holds = true
        home.refreshRequest += 1
        let interrupted = Task { await home.load() }
        await client.wait(1)
        interrupted.cancel()
        client.release()
        await interrupted.value
        await home.load()
        precondition(client.counts == [6, 7, 7] && ids(home) == [12, 10, 13, 14])
        courseCache.lifetime = .milliseconds(10); upcomingCache.lifetime = .milliseconds(10)
        try? await Task.sleep(for: .milliseconds(20))
        await screen().load()
        precondition(client.counts == [7, 8, 8])
        courseCache.lifetime = .seconds(60); upcomingCache.lifetime = .seconds(60)
        print("PASS: pull to refresh, retry, a refresh finished on return and expiry each make a new set of requests")

        // Home is left while M 園區 waits for the same requests.
        client.changeAccount()
        client.holds = true
        let leavingHome = screen(), entering = screen()
        let homeLoad = Task { await leavingHome.load() }
        await client.wait(1)
        let moodleLoad = Task { await enter(entering) }
        for _ in 0..<50 { await Task.yield() }
        homeLoad.cancel()
        await homeLoad.value
        client.release()
        await moodleLoad.value
        precondition(client.counts == [8, 9, 9] && ids(entering) == [12, 10, 13, 14] && ids(leavingHome).isEmpty)

        client.fails = true
        await enter(entering, force: true)
        precondition(client.counts == [9, 10, 9] && ids(entering) == [12, 10, 13, 14] && entering.model.refreshError != nil)
        client.fails = false
        let recovered = screen()
        await recovered.load()
        precondition(client.counts == [10, 11, 10] && ids(recovered) == [12, 10, 13, 14])
        print("PASS: one screen leaving does not end the other's load; a failed refresh keeps rows and is not reused")

        // The account changes while the list is loading; the old answer arrives afterwards.
        client.holds = true
        let oldAccount = Task { await recovered.model.reload() }
        await client.wait(1)
        client.changeAccount()
        client.assignments = [assignment(20, hours: 5)]
        client.release()
        await oldAccount.value
        precondition(recovered.model.state == .loading)
        let newAccount = screen()
        await newAccount.load()
        precondition(client.counts == [11, 13, 11] && ids(newAccount) == [20])
        // The same while the course list is loading: a retry, never "nothing due".
        client.holds = true
        let interruptedByLogin = screen()
        interruptedByLogin.retry = 1
        client.changeAccount()
        let waiting = Task { await interruptedByLogin.load() }
        await client.wait(1)
        client.changeAccount()
        client.release()
        await waiting.value
        guard case .failed = interruptedByLogin.model.state, !interruptedByLogin.isLoading else { fatalError("Session change left \(interruptedByLogin.model.state)") }
        print("PASS: an account change drops shared results; an old answer reaches nobody and an interrupted first load offers retry")
    }
}
'''
with tempfile.TemporaryDirectory(prefix="niu-home-upcoming-") as directory:
    folder = Path(directory)
    source = folder / "Checks.swift"
    source.write_text("\n".join([checks, moodle_error, course_protocol,
                                 model, preview]))
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-D", "DEBUG", "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    *(str(BASE / path) for path in ["Models/MoodleModels.swift", "Attendance/MoodleAttendanceModels.swift",
                      "Upcoming/MoodleUpcomingModels.swift", "Upcoming/MoodleUpcomingRepository.swift",
                      "Upcoming/MoodleUpcomingViewModel.swift"]),
                    str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], env={**os.environ, "TZ": "UTC"}, check=True, timeout=30)

# HomeView's NavigationStack ignores a navigationDestination declared inside a lazy container.
assert "Lazy" not in section
assert "MoodleUpcomingNavigation(model: model, repository: submissionRepository, owner: navigationOwner)" in section
