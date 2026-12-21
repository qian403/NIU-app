import Foundation
import Combine

@MainActor
final class MoodleAllAnnouncementsViewModel: ObservableObject {
    enum State: Equatable { case loading, loaded, empty, failed(String) }
    @Published private(set) var state: State = .loading
    @Published private(set) var items: [MoodleCourseAnnouncement] = []
    @Published private(set) var refreshError: String?
    @Published private(set) var failedCourseCount = 0
    /// Bumped when the read set changes so rows redraw.
    @Published private(set) var readRevision = 0
    private let repository: any MoodleAllAnnouncementsRepositoryProtocol
    private let makeStore: @MainActor () -> MoodleAnnouncementReadStore
    private var store: MoodleAnnouncementReadStore?
    private var courses: [MoodleCourse] = []
    private var loadedCourseIDs: [Int]?
    private var generation = UUID()
    private var loadTask: Task<Void, Never>?
    private var markTasks: [Int: Task<Void, Never>] = [:]
    private var sentToMoodle = Set<Int>()
    private var sessionObserver: AnyCancellable?

    init(repository: (any MoodleAllAnnouncementsRepositoryProtocol)? = nil,
         makeStore: (@MainActor () -> MoodleAnnouncementReadStore)? = nil) {
        self.repository = repository ?? MoodleAllAnnouncementsRepository()
        self.makeStore = makeStore ?? { MoodleAnnouncementReadStore() }
        sessionObserver = NotificationCenter.default.publisher(for: .moodleSessionDidChange)
            .sink { [weak self] _ in self?.reset() }
    }

    deinit {
        loadTask?.cancel()
        markTasks.values.forEach { $0.cancel() }
    }

    var unreadCount: Int { items.filter(isUnread).count }
    func isUnread(_ item: MoodleCourseAnnouncement) -> Bool { store?.isUnread(item) ?? false }

    /// Courses that have at least one announcement, in the order they were given.
    var coursesWithPosts: [(id: Int, name: String)] {
        let ids = Set(items.map(\.courseID))
        return courses.filter { ids.contains($0.id) }.map { ($0.id, $0.cleanName) }
    }

    func invalidate(clearState: Bool = true) {
        generation = UUID()
        loadTask?.cancel()
        loadTask = nil
        loadedCourseIDs = nil
        refreshError = nil
        if clearState {
            state = .loading
            items = []
            failedCourseCount = 0
        }
    }

    /// A different account must not see the previous one's reads or posts.
    func reset() {
        invalidate()
        markTasks.values.forEach { $0.cancel() }
        markTasks = [:]
        sentToMoodle = []
        courses = []
        store = nil
    }

    func loadIfNeeded(courses: [MoodleCourse]) async {
        guard !Task.isCancelled else { return }
        let ids = courses.map(\.id).sorted()
        if loadedCourseIDs == ids { return }
        if self.courses.map(\.id).sorted() == ids, let loadTask {
            await loadTask.value
            guard !Task.isCancelled, loadedCourseIDs != ids else { return }
        }
        await load(courses: courses)
    }

    func reload() async { await load(courses: courses) }

    func load(courses: [MoodleCourse]) async {
        guard !Task.isCancelled else { return }
        let task = startLoad(courses: courses)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func startLoad(courses: [MoodleCourse]) -> Task<Void, Never> {
        let sameCourses = self.courses.map(\.id).sorted() == courses.map(\.id).sorted()
        invalidate(clearState: !sameCourses)
        self.courses = courses
        if store == nil { store = makeStore() }
        let request = generation
        let revision = repository.sessionRevision
        let repository = repository
        let task = Task { [weak self] in
            defer { if let self, self.generation == request { self.loadTask = nil } }
            do {
                let digest = try await repository.fetchAnnouncements(courses: courses)
                try Task.checkCancellation()
                guard let self, self.generation == request, revision == repository.sessionRevision else { return }
                self.loadedCourseIDs = courses.map(\.id).sorted()
                self.items = digest.items
                self.failedCourseCount = digest.failedCourseIDs.count
                self.state = digest.items.isEmpty ? .empty : .loaded
            } catch {
                guard let self, self.generation == request, revision == repository.sessionRevision,
                      !Task.isCancelled, !(error is CancellationError) else { return }
                let message = "公告載入失敗，請檢查網路後重試。"
                self.loadedCourseIDs = courses.map(\.id).sorted()
                if case .loaded = self.state {
                    self.refreshError = message
                } else {
                    self.state = .failed(message)
                }
            }
        }
        loadTask = task
        return task
    }

    /// Called when the announcement is actually on screen. The phone records it
    /// first; telling M 園區 is best effort and never blocks reading.
    func markOpened(_ item: MoodleCourseAnnouncement) {
        guard let store else { return }
        if store.isUnread(item) {
            store.mark([item])
            readRevision &+= 1
        }
        guard MoodleAnnouncementRules.needsMoodleMark(item), sentToMoodle.insert(item.id).inserted else { return }
        let revision = repository.sessionRevision
        let repository = repository
        markTasks[item.id] = Task { [weak self] in
            defer { self?.markTasks[item.id] = nil }
            guard revision == repository.sessionRevision, !Task.isCancelled else { return }
            try? await repository.markRead(item)
        }
    }

    /// Local only: marking every post read on the school site is not something
    /// the user did by opening them.
    func markAllRead() {
        guard let store else { return }
        store.mark(items)
        readRevision &+= 1
    }
}
