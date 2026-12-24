import SwiftUI
import Combine

@MainActor
final class MoodleViewModel: ObservableObject {
    
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case error(String)
    }
    
    @Published var loadState: LoadState = .idle
    @Published var coursesBySemester: [(semester: String, courses: [MoodleCourse])] = []
    @Published var selectedSemester: String?
    
    @Published private(set) var isRefreshing = false
    private var requestID = UUID()
    private var homeRequestID = UUID()
    private var completedHomeRequest: Int?
    private var lastHomeRequest: Int?
    /// When the last refresh or retry was asked for; shared results from before it are not reused.
    private var refreshedAt: ContinuousClock.Instant?

    enum ContentState: Equatable {
        case loading, empty, courses
        case error(String)
    }

    var contentState: ContentState {
        if !currentSemesterCourses.isEmpty { return .courses }
        // A loaded empty semester remains visible while other semesters are cached.
        if !coursesBySemester.isEmpty { return .empty }
        switch loadState {
        case .idle, .loading: return .loading
        case .loaded: return .empty
        case .error(let message): return .error(message)
        }
    }

    static func selection(_ current: String?, in semesters: [String]) -> String? {
        let normalized = current?.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.flatMap { semesters.contains($0) ? $0 : nil } ?? semesters.first
    }

    private let repository: any MoodleCourseRepositoryProtocol

    init(repository: (any MoodleCourseRepositoryProtocol)? = nil, initialSemester: String? = nil) {
        selectedSemester = initialSemester
        self.repository = repository ?? MoodleCourseRepository()
    }
    
    var currentSemesterCourses: [MoodleCourse] {
        guard let selected = selectedSemester else {
            return coursesBySemester.first?.courses ?? []
        }
        return coursesBySemester.first(where: { $0.semester == selected })?.courses ?? []
    }
    
    var allSemesters: [String] {
        coursesBySemester
            .map(\.semester)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var selectedSemesterDisplay: String? {
        let value = selectedSemester?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    var isAuthenticated: Bool { repository.isAuthenticated }
    
    /// One course load per view lifetime/retry; semester changes only replace upcoming data.
    /// `force` and a new `request` bypass shared results; `reloadsCourses` only loads the courses again.
    func loadHome(upcoming: MoodleUpcomingViewModel, request: Int, force: Bool = false, reloadsCourses: Bool = false,
                  credentials: () -> (username: String, password: String)?) async {
        let owner = UUID()
        homeRequestID = owner
        // Kept across a cancelled load, so coming back still finishes the refresh.
        if force || request != lastHomeRequest ?? request { refreshedAt = .now }
        lastHomeRequest = request
        if force || reloadsCourses || completedHomeRequest != request {
            upcoming.invalidate(clearState: false)
            let login: (username: String, password: String)
            if isAuthenticated {
                login = ("", "")
            } else if let saved = credentials() {
                login = saved
            } else {
                let message = "找不到登入資料，請登出後重新登入"
                loadState = .error(message)
                upcoming.fail(message)
                completedHomeRequest = request
                return
            }
            await loadCourses(username: login.username, password: login.password, notBefore: refreshedAt)
            guard homeRequestID == owner, !Task.isCancelled else { return }
            completedHomeRequest = request
        }
        guard homeRequestID == owner, !Task.isCancelled else { return }
        guard isAuthenticated else {
            upcoming.fail("尚未登入 M 園區，請重新登入後重試。")
            return
        }
        if case .error = loadState, coursesBySemester.isEmpty {
            upcoming.fail("課程載入失敗，請重試。")
            return
        }
        await upcoming.loadIfNeeded(courses: currentSemesterCourses, notBefore: refreshedAt)
    }

    func loadCourses(username: String, password: String, notBefore: ContinuousClock.Instant? = nil) async {
        let request = UUID()
        requestID = request
        let previousState = loadState
        isRefreshing = true
        if coursesBySemester.isEmpty { loadState = .loading }
        defer { if requestID == request { isRefreshing = false } }

        do {
            // Authenticate if needed
            if !repository.isAuthenticated {
                try await repository.authenticate(username: username, password: password)
            }
            
            try Task.checkCancellation()
            guard requestID == request else { return }
            let courses = try await repository.fetchCourses(notBefore: notBefore)
            try Task.checkCancellation()
            guard requestID == request else { return }
            
            // Group by semester, sort semesters descending (newest first)
            // Include all courses (not just visible ones) so all semesters show up
            let grouped = Dictionary(grouping: courses) { course in
                Self.normalizedSemesterLabel(for: course)
            }
            var sorted = grouped.sorted { $0.key > $1.key }
                .map { (semester: $0.key.trimmingCharacters(in: .whitespacesAndNewlines), courses: $0.value.sorted { ($0.lastaccess ?? 0) > ($1.lastaccess ?? 0) }) }
                .filter { !$0.semester.isEmpty }

            if sorted.isEmpty, !courses.isEmpty {
                let fallback = Self.inferSemester(from: courses[0].startDate)
                sorted = [(semester: fallback, courses: courses.sorted { ($0.lastaccess ?? 0) > ($1.lastaccess ?? 0) })]
            }
            
            for raw in repository.availableSemesters {
                let semester = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !semester.isEmpty, !sorted.contains(where: { $0.semester == semester }) {
                    sorted.append((semester: semester, courses: []))
                }
            }
            sorted.sort { $0.semester > $1.semester }
            coursesBySemester = sorted
            selectedSemester = Self.selection(selectedSemester, in: sorted.map(\.semester))
            loadState = .loaded
            
        } catch {
            guard requestID == request else { return }
            // A session change ends the request while this screen still waits: without any courses
            // to fall back on, offer a retry instead of a spinner or an empty list.
            if Task.isCancelled || (error is CancellationError && !coursesBySemester.isEmpty) {
                loadState = previousState == .loading ? .idle : previousState
                return
            }
            loadState = .error("課程載入失敗，請稍後重試。")
            // NSError.userInfo can contain credential-bearing URLs. Log only
            // the error category and numeric code, never the complete error.
            let diagnostic = error as NSError
            print("[Moodle] Load courses error: domain=\(diagnostic.domain) code=\(diagnostic.code)")
        }
    }
    
    func refresh(username: String, password: String) async {
        await loadCourses(username: username, password: password, notBefore: .now)
    }

    private static func inferSemester(from date: Date) -> String {
        let code = MoodleScheduleCourseLookupViewModel.currentSemesterCode(now: date)
        return "\(code.dropLast())-\(code.suffix(1))"
    }

    private static func normalizedSemesterLabel(for course: MoodleCourse) -> String {
        let raw = course.semesterLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? inferSemester(from: course.startDate) : raw
    }
}

// MARK: - Schedule → Moodle course lookup

/// Resolves a course name from the class schedule to the matching Moodle course.
@MainActor
final class MoodleScheduleCourseLookupViewModel: ObservableObject {

    enum State {
        case loading
        case matched(MoodleCourse)
        case multiple([MoodleCourse])
        case notFound
        case error(String)
    }

    @Published private(set) var state: State = .loading

    let courseName: String
    private let repository: any MoodleCourseRepositoryProtocol

    init(courseName: String, repository: (any MoodleCourseRepositoryProtocol)? = nil) {
        self.courseName = courseName
        self.repository = repository ?? MoodleCourseRepository()
    }

    func load() async {
        state = .loading
        do {
            if !repository.isAuthenticated {
                guard let creds = LoginRepository.shared.getSavedCredentials() else {
                    state = .error("找不到登入資料，請登出後重新登入")
                    return
                }
                try await repository.authenticate(username: creds.username, password: creds.password)
            }
            let courses = try await repository.fetchCourses()
            try Task.checkCancellation()

            let matches = Self.matchingCourses(for: courseName, in: courses)
            switch matches.count {
            case 0: state = .notFound
            case 1: state = .matched(matches[0])
            default: state = .multiple(matches)
            }
        } catch is CancellationError {
            // The view went away; nothing to show.
        } catch {
            if Task.isCancelled { return }
            state = .error(error.localizedDescription)
            let diagnostic = error as NSError
            print("[Moodle] Schedule course lookup error: domain=\(diagnostic.domain) code=\(diagnostic.code)")
        }
    }

    /// Courses whose name matches `name`, limited to a single semester:
    /// the current semester when it has matches, otherwise the newest one.
    static func matchingCourses(
        for name: String,
        in courses: [MoodleCourse],
        now: Date = Date()
    ) -> [MoodleCourse] {
        let target = normalizedName(name)
        guard !target.isEmpty else { return [] }

        var matches = courses.filter { normalizedName($0.cleanName) == target }
        if matches.isEmpty {
            matches = courses.filter { course in
                let candidate = normalizedName(course.cleanName)
                guard min(candidate.count, target.count) >= 2 else { return false }
                return candidate.contains(target) || target.contains(candidate)
            }
        }
        guard !matches.isEmpty else { return [] }

        let current = currentSemesterCode(now: now)
        if matches.contains(where: { $0.semesterCode == current }) {
            return matches.filter { $0.semesterCode == current }
        }
        let newest = matches.map(\.semesterCode).max() ?? ""
        return matches.filter { $0.semesterCode == newest }
    }

    /// Semester code like "1141", switching academic year on August 1 (Asia/Taipei).
    static func currentSemesterCode(now: Date) -> String {
        let cal = ScheduleClock.calendar
        let year = cal.component(.year, from: now)
        let month = cal.component(.month, from: now)
        let academicYear = (month >= 8 ? year : year - 1) - 1911
        let term = (month >= 8 || month == 1) ? 1 : 2
        return "\(academicYear)\(term)"
    }

    static func normalizedName(_ name: String) -> String {
        let halfWidth = name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name
        let ignored = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        return String(String.UnicodeScalarView(
            halfWidth.lowercased().unicodeScalars.filter { !ignored.contains($0) }
        ))
    }
}
