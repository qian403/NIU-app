import Foundation
import Combine
#if DEBUG
import os
#endif

@MainActor
protocol MoodleUpcomingAPIClientProtocol {
    var sessionRevision: Int { get }
    var calendarCapability: MoodleCalendarCapability { get }
    func fetchActionEvents(from: Int, to: Int, after: Int, limit: Int) async throws -> MoodleCalendarActionEvents
    func fetchUpcomingAssignments(courseIDs: [Int]) async throws -> [MoodleAssignment]
    func fetchAssignments(courseId: Int) async throws -> [MoodleAssignment]
    func fetchSubmissionStatus(assignId: Int) async throws -> MoodleSubmissionStatus
}

extension MoodleService: MoodleUpcomingAPIClientProtocol {}

/// Lets screens showing the same list share one request and, briefly, its result. In memory only.
@MainActor
final class MoodleRequestCache<Value> {
    typealias Instant = ContinuousClock.Instant

    private final class Entry {
        let started = ContinuousClock.now
        var task: Task<Void, Never>?
        var value: Value?
        var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    }

    var lifetime: Duration
    private var entries: [[Int]: Entry] = [:]
    private var observers: Set<AnyCancellable> = []

    init(lifetime: Duration = .seconds(60)) {
        self.lifetime = lifetime
        NotificationCenter.default.publisher(for: .moodleSessionDidChange)
            .sink { [weak self] _ in self?.clear() }
            .store(in: &observers)
        // Lists that no live screen reloads must not serve what they held before the change.
        // Requests under way still answer their callers, but are no longer shared.
        NotificationCenter.default.publisher(for: .moodleSubmissionDidChange)
            .sink { [weak self] notification in
                guard (notification.object as? MoodleSubmissionChange)?.isUpdate == true else { return }
                self?.entries = [:]
            }
            .store(in: &observers)
    }

    /// Joins or reuses a request made within `lifetime` and not before `notBefore`; otherwise
    /// starts one that replaces it. Failures reach every waiter and are not kept.
    func value(revision: Int, courseIDs: [Int] = [], notBefore: Instant? = nil,
               fetch: @escaping () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let key = [revision] + courseIDs.sorted()
        let expiry = ContinuousClock.now - lifetime
        entries = entries.filter { $0.value.value == nil || $0.value.started >= expiry }
        let entry: Entry
        if let current = entries[key], current.started >= max(expiry, notBefore ?? expiry) {
            entry = current
        } else {
            entry = Entry()
            entries[key] = entry
            entry.task = Task {
                do {
                    let value = try await fetch()
                    self.finish(entry, key: key, with: .success(value))
                } catch {
                    self.finish(entry, key: key, with: .failure(error))
                }
            }
        }
        if let value = entry.value { return value }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { entry.waiters[waiter] = $0 }
        } onCancel: {
            Task { @MainActor in self.leave(entry, key: key, waiter: waiter) }
        }
    }

    private func finish(_ entry: Entry, key: [Int], with result: Result<Value, Error>) {
        switch result {
        case .success(let value): entry.value = value
        case .failure: remove(entry, key: key)
        }
        let waiters = entry.waiters.values
        entry.waiters = [:]
        waiters.forEach { $0.resume(with: result) }
    }

    /// One screen leaving only ends its own wait; the last one also ends the request.
    private func leave(_ entry: Entry, key: [Int], waiter: UUID) {
        guard let continuation = entry.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        guard entry.waiters.isEmpty else { return }
        entry.task?.cancel()
        remove(entry, key: key)
    }

    /// A replaced entry must not take its replacement with it.
    private func remove(_ entry: Entry, key: [Int]) {
        if entries[key] === entry { entries[key] = nil }
    }

    private func clear() {
        let old = entries.values
        entries = [:]
        for entry in old {
            entry.task?.cancel()
            let waiters = entry.waiters.values
            entry.waiters = [:]
            waiters.forEach { $0.resume(throwing: CancellationError()) }
        }
    }
}

@MainActor
protocol MoodleUpcomingRepositoryProtocol {
    var sessionRevision: Int { get }
    /// Results requested before `notBefore` are not reused; nil accepts any recent one.
    func fetchUpcoming(courses: [MoodleCourse], now: Date, notBefore: ContinuousClock.Instant?) async throws -> [MoodleUpcomingItem]
    func resolveAssignment(_ item: MoodleUpcomingItem) async throws -> MoodleAssignment
}

extension MoodleUpcomingRepositoryProtocol {
    func fetchUpcoming(courses: [MoodleCourse], now: Date) async throws -> [MoodleUpcomingItem] {
        try await fetchUpcoming(courses: courses, now: now, notBefore: nil)
    }
}

@MainActor
struct MoodleUpcomingRepository: MoodleUpcomingRepositoryProtocol {
    private static let sharedCache = MoodleRequestCache<[MoodleUpcomingItem]>()
    private let client: any MoodleUpcomingAPIClientProtocol
    private let cache: MoodleRequestCache<[MoodleUpcomingItem]>?
    /// Only the live service shares results app-wide; an injected client is uncached unless given a cache.
    init(client: (any MoodleUpcomingAPIClientProtocol)? = nil, cache: MoodleRequestCache<[MoodleUpcomingItem]>? = nil) {
        self.cache = cache ?? (client == nil ? Self.sharedCache : nil)
        self.client = client ?? MoodleService.shared
    }
    var sessionRevision: Int { client.sessionRevision }

    private func checkSession(_ revision: Int) throws {
        try Task.checkCancellation()
        guard revision == sessionRevision else { throw CancellationError() }
    }

    func fetchUpcoming(courses: [MoodleCourse], now: Date, notBefore: ContinuousClock.Instant?) async throws -> [MoodleUpcomingItem] {
        guard let cache, !courses.isEmpty else { return try await requestUpcoming(courses: courses, now: now) }
        let revision = sessionRevision
        let items = try await cache.value(revision: revision, courseIDs: courses.map(\.id), notBefore: notBefore) {
            try await requestUpcoming(courses: courses, now: now)
        }
        try checkSession(revision)
        // The shared result was filtered and ordered for a slightly earlier time.
        let window = MoodleUpcomingRules.window(now: now)
        return MoodleUpcomingRules.sorted(items.filter { window.contains($0.dueDate) }, now: now)
    }

    private func requestUpcoming(courses: [MoodleCourse], now: Date) async throws -> [MoodleUpcomingItem] {
        let revision = sessionRevision
        try checkSession(revision)
        guard !courses.isEmpty else { return [] }
        if !client.calendarCapability.unavailable {
            do {
                let window = MoodleUpcomingRules.window(now: now)
                var events: [MoodleCalendarActionEvent] = []
                var after = 0
                var cursors: Set<Int> = [0]
                // Moodle supports at most 50 events per page. Never silently truncate.
                for _ in 0..<100 {
                    let page = try await client.fetchActionEvents(from: Int(window.lowerBound.timeIntervalSince1970),
                        to: Int(window.upperBound.timeIntervalSince1970), after: after, limit: 50)
                    try checkSession(revision)
                    events += page.events
                    if page.events.isEmpty {
                        let assignments = try await client.fetchUpcomingAssignments(courseIDs: courses.map(\.id))
                        try checkSession(revision)
                        events = MoodleUpcomingRules.resolved(events, assignments: assignments)
                        // actionable means "can edit", not "not submitted": unopened or closed
                        // assignments can be false. Confirm those with the submission API.
                        let courseIDs = Set(courses.map(\.id))
                        let nonActionable = Set(events.compactMap { event -> Int? in
                            guard event.modulename == "assign", event.eventtype == "due",
                                  event.action?.actionable == false,
                                  event.course.map({ courseIDs.contains($0.id) }) == true,
                                  window.contains(Date(timeIntervalSince1970: TimeInterval(event.timesort))) else { return nil }
                            return event.instance
                        })
                        // A closed or unopened assignment can lack this user's attempt (a group the
                        // student is not in, a course they help teach). Leave that one out, as Android
                        // does, rather than failing the whole list; transport and API errors still fail.
                        let pending = try await pendingIDs(Array(nonActionable), skippingUnknown: true, revision: revision)
                        // Calendar events carry no cut-off; take each one from its assignment.
                        let cutoffs = Dictionary(assignments.map { ($0.id, $0.cutoffDateValue) }, uniquingKeysWith: { first, _ in first })
                        let listed = try MoodleUpcomingRules.calendarItems(events, courses: courses, now: now, confirmedPending: pending)
                            .map { item in
                                var item = item
                                item.cutoffDate = cutoffs[item.assignmentID] ?? nil
                                return item
                            }
                        // The timeline drops a deadline once activity completion is not incomplete
                        // (for example "complete on view"), even when nothing was submitted.
                        // Recover omitted assignments and let the submission API decide.
                        let calendarIDs = Set(events.compactMap { event -> Int? in
                            event.modulename == "assign" && event.eventtype == "due" ? event.instance : nil
                        })
                        let omitted = try await assignmentItems(assignments, courses: courses, now: now, excluding: calendarIDs,
                                                                skippingUnknownStatus: true, revision: revision)
                        return MoodleUpcomingRules.sorted(listed + omitted, now: now)
                    }
                    guard let next = page.lastid, cursors.insert(next).inserted else {
                        throw MoodleUpcomingError.incompleteResponse
                    }
                    after = next
                }
                throw MoodleUpcomingError.incompleteResponse
            } catch let error as MoodleUpcomingAPIError where error.isCalendarUnavailable {
                try checkSession(revision)
                client.calendarCapability.unavailable = true
            }
        }
        let assignments = try await client.fetchUpcomingAssignments(courseIDs: courses.map(\.id))
        try checkSession(revision)
        return try await assignmentItems(assignments, courses: courses, now: now, revision: revision)
    }

    /// `mod_assign_get_assignments` applies group/user overrides to `duedate`.
    private func assignmentItems(_ assignments: [MoodleAssignment], courses: [MoodleCourse], now: Date,
                                 excluding excluded: Set<Int> = [], skippingUnknownStatus: Bool = false,
                                 revision: Int) async throws -> [MoodleUpcomingItem] {
        let names = Dictionary(courses.map { ($0.id, $0.cleanName) }, uniquingKeysWith: { first, _ in first })
        let candidates = assignments.filter {
            !excluded.contains($0.id) && names[$0.course] != nil
                && $0.dueDateValue.map { MoodleUpcomingRules.window(now: now).contains($0) } == true
        }
        let pending = try await pendingIDs(candidates.map(\.id), skippingUnknown: skippingUnknownStatus, revision: revision)
        let items = candidates.compactMap { assignment -> MoodleUpcomingItem? in
            guard pending.contains(assignment.id), let due = assignment.dueDateValue else { return nil }
            return MoodleUpcomingItem(assignmentID: assignment.id, courseID: assignment.course,
                name: assignment.name.htmlDecoded, courseName: names[assignment.course] ?? "", dueDate: due,
                courseModuleID: assignment.cmid, cutoffDate: assignment.cutoffDateValue)
        }
        try checkSession(revision)
        return MoodleUpcomingRules.sorted(items, now: now)
    }

    /// `skippingUnknown` leaves out an item whose status lacks the user's attempt (for example a
    /// non-participant) instead of failing the list; transport and API errors still propagate.
    private func pendingIDs(_ ids: [Int], skippingUnknown: Bool = false, revision: Int) async throws -> Set<Int> {
        var pending: Set<Int> = []
        // Structured batches bound status requests to four and propagate every error.
        for offset in stride(from: 0, to: ids.count, by: 4) {
            try checkSession(revision)
            let batch = ids[offset..<min(offset + 4, ids.count)]
            let result = try await withThrowingTaskGroup(of: Int?.self) { group in
                for id in batch {
                    group.addTask { @MainActor [client] in
                        try Task.checkCancellation()
                        guard revision == client.sessionRevision else { throw CancellationError() }
                        let status: MoodleSubmissionStatus
                        do {
                            status = try await client.fetchSubmissionStatus(assignId: id)
                        } catch MoodleUpcomingError.assignmentNotFound {
                            // Deleted or hidden since it was listed: nothing left to hand in.
                            return nil
                        }
                        try Task.checkCancellation()
                        guard revision == client.sessionRevision else { throw CancellationError() }
                        do {
                            return try MoodleUpcomingRules.isSubmitted(status) ? nil : id
                        } catch MoodleUpcomingError.incompleteResponse where skippingUnknown {
                            return nil
                        }
                    }
                }
                var result: Set<Int> = []
                for try await id in group { if let id { result.insert(id) } }
                return result
            }
            pending.formUnion(result)
        }
        try checkSession(revision)
        return pending
    }

    func resolveAssignment(_ item: MoodleUpcomingItem) async throws -> MoodleAssignment {
        let revision = sessionRevision
        var courseIDPresent = false
        var assignmentIDPresent = false
        do {
            try checkSession(revision)
            let assignments = try await client.fetchAssignments(courseId: item.courseID)
            try checkSession(revision)
            // The single-course client validates the course container, including an empty course.
            courseIDPresent = true
            assignmentIDPresent = assignments.contains { $0.id == item.assignmentID }
            let candidates = assignments.filter { $0.course == item.courseID }
            if let assignment = candidates.first(where: { $0.id == item.assignmentID }) { return assignment }
            if let cmid = item.courseModuleID,
               let assignment = candidates.first(where: { $0.cmid == cmid }) { return assignment }
            throw MoodleUpcomingError.assignmentNotFound
        } catch {
            try checkSession(revision)
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            #if DEBUG
            if let response = error as? MoodleUpcomingAssignmentResponseError {
                courseIDPresent = response.courseIDPresent
                assignmentIDPresent = response.assignmentIDs.contains(item.assignmentID)
            }
            let category = Self.failureCategory(error)
            Self.logger.error("open failed: \(category, privacy: .public) assignmentIDPresent=\(assignmentIDPresent, privacy: .public) courseIDPresent=\(courseIDPresent, privacy: .public)")
            #endif
            throw error
        }
    }

    #if DEBUG
    private static let logger = Logger(subsystem: "dev.chienniuapp", category: "MoodleUpcoming")
    #endif

    /// A machine-readable code, never a server message or URL, so a failure can be reported.
    static func failureCategory(_ error: Error) -> String {
        if let response = error as? MoodleUpcomingAssignmentResponseError {
            if !response.courseIDPresent { return response.hasWarnings ? "missingCourse(warnings)" : "missingCourse" }
            return response.hasWarnings ? "incompleteResponse(warnings)" : "incompleteResponse"
        }
        if let error = error as? MoodleUpcomingError {
            switch error {
            case .assignmentNotFound: return "assignmentNotFound"
            case .incompleteResponse: return "incompleteResponse"
            }
        }
        if error is URLError { return "network" }
        if error is DecodingError { return "decodeFailed" }
        if let error = error as? MoodleError {
            switch error {
            case .notAuthenticated, .invalidToken, .authFailed: return "authentication"
            case .decodeFailed: return "decodeFailed"
            case .apiError: return "apiError"
            case .serverError: return "network"
            default: return "other"
            }
        }
        return "other"
    }
}
