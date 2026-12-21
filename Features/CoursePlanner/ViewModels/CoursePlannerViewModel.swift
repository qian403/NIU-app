import Foundation
import Combine

/// 收到的試排分享連結先放這裡，等選課試排畫面打開後再取走；連結只含學期與課程代碼。
@MainActor
final class CoursePlannerInbox: ObservableObject {
    static let shared = CoursePlannerInbox()

    struct Delivery: Identifiable, Equatable {
        let id = UUID()
        let share: PlannerShare
    }

    @Published private(set) var pending: Delivery?

    func deliver(_ share: PlannerShare) { pending = Delivery(share: share) }

    func take() -> PlannerShare? {
        defer { pending = nil }
        return pending?.share
    }
}

@MainActor
final class CoursePlannerViewModel: ObservableObject {
    enum Tab: Hashable { case plan, search }

    enum Status: Equatable {
        case idle
        /// 還沒有任何資料，正在讀取。
        case loading
        /// 有資料，正在檢查更新。
        case refreshing
        /// 顯示的是這次下載並驗證過的資料。
        case current
        /// 更新失敗，仍顯示上次的資料。
        case stale(CoursePlannerDataError)
        /// 沒有任何資料可顯示。
        case failed(CoursePlannerDataError)
    }

    struct Undo: Identifiable, Equatable {
        let id = UUID()
        let courseID: String
        let term: String
        let name: String
        let added: Bool
        var message: String { "已\(added ? "加入" : "移出")「\(name)」" }
    }

    @Published private(set) var snapshot: CoursePlannerSnapshot?
    @Published private(set) var status: Status = .idle
    @Published private(set) var plan: [String] = []
    @Published private(set) var planned: [PlannerCourse] = []
    @Published private(set) var clashes: [CourseTime: [PlannerCourse]] = [:]
    @Published private(set) var clashingIDs: Set<String> = []
    @Published private(set) var results: [PlannerCourse] = []
    @Published private(set) var visibleCount = CoursePlannerRules.pageSize

    @Published var tab: Tab = .plan
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published var filter = CoursePlannerFilter() {
        didSet { if filter != oldValue { recomputeResults(resetPage: true) } }
    }

    @Published var detail: PlannerCourse?
    @Published var isSharing = false
    @Published var isScanning = false
    @Published var importCandidate: PlannerImportCandidate?
    @Published var message: String?
    @Published var undo: Undo?

    private let repository: CoursePlannerRepositoryProtocol
    private let store: CoursePlannerStore
    private let searchDelay: Duration
    private var loadTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var generation = 0
    private var pendingShare: PlannerShare?

    init(repository: CoursePlannerRepositoryProtocol = CoursePlannerRepository(),
         store: CoursePlannerStore? = nil,
         searchDelay: Duration = .milliseconds(200)) {
        self.repository = repository
        self.store = store ?? CoursePlannerStore()
        self.searchDelay = searchDelay
    }

    deinit {
        loadTask?.cancel()
        searchTask?.cancel()
    }

    var catalog: CourseCatalog? { snapshot?.catalog }
    var visibleResults: ArraySlice<PlannerCourse> { results.prefix(visibleCount) }
    var hasMoreResults: Bool { results.count > visibleCount }
    var isLoading: Bool { status == .loading || status == .refreshing }

    var shareURL: URL? {
        guard let catalog, !plan.isEmpty else { return nil }
        return PlannerShare(term: catalog.term, courseIDs: plan)?.url
    }

    // MARK: - 讀取

    /// 第一次進入時讀取；之後保留畫面上的資料。
    func start() {
        guard status == .idle else { return }
        load()
    }

    /// 先顯示裝置上的副本，再下載最新資料；新資料驗證成功才換掉畫面與快取。
    func load() {
        loadTask?.cancel()
        generation &+= 1
        let current = generation
        status = snapshot == nil ? .loading : .refreshing
        let repository = repository
        let needsCache = snapshot == nil
        loadTask = Task { [weak self] in
            if needsCache {
                let cached = await repository.cached()
                guard let self, current == self.generation, !Task.isCancelled else { return }
                if let cached, self.snapshot == nil {
                    self.apply(cached)
                    self.status = .refreshing
                }
            }
            do {
                let fresh = try await repository.fetchLatest()
                guard let self, current == self.generation, !Task.isCancelled else { return }
                self.apply(fresh)
                self.status = .current
            } catch {
                guard let self, current == self.generation else { return }
                if error is CancellationError || Task.isCancelled {
                    // 被新的讀取取代時由新的讀取更新狀態；單純取消則回到可再讀取的狀態。
                    self.status = self.snapshot == nil ? .idle : .stale(.network)
                    return
                }
                let reason = CoursePlannerDataError.from(error)
                self.status = self.snapshot == nil ? .failed(reason) : .stale(reason)
            }
            self?.evaluatePendingShare(final: true)
        }
    }

    func refreshAndWait() async {
        load()
        await loadTask?.value
    }

    private func apply(_ next: CoursePlannerSnapshot) {
        let termChanged = snapshot?.catalog.term != next.catalog.term
        snapshot = next
        if termChanged {
            plan = store.read(term: next.catalog.term).filter { next.catalog.byID[$0] != nil }
            undo = nil
        } else {
            plan = plan.filter { next.catalog.byID[$0] != nil }
        }
        if let detail { self.detail = next.catalog.byID[detail.id] }
        planDidChange(resetPage: termChanged)
        evaluatePendingShare(final: false)
    }

    // MARK: - 試排

    @discardableResult
    func toggle(_ course: PlannerCourse) -> Bool {
        guard let catalog, catalog.byID[course.id] != nil else { return false }
        let added: Bool
        if let index = plan.firstIndex(of: course.id) {
            plan.remove(at: index)
            added = false
        } else {
            plan.append(course.id)
            added = true
        }
        save()
        planDidChange(resetPage: false)
        return added
    }

    /// 詳細畫面按下加入／移出：關閉詳細並提供復原。
    func toggleFromDetail(_ course: PlannerCourse) {
        guard let catalog else { return }
        let added = toggle(course)
        detail = nil
        undo = Undo(courseID: course.id, term: catalog.term, name: course.name, added: added)
    }

    func undoLast() {
        guard let undo, let catalog, catalog.term == undo.term, let course = catalog.byID[undo.courseID] else {
            self.undo = nil
            return
        }
        self.undo = nil
        if plan.contains(course.id) == undo.added { toggle(course) }
    }

    func dismissUndo(_ id: Undo.ID) {
        if undo?.id == id { undo = nil }
    }

    func clearPlan() {
        plan = []
        undo = nil
        save()
        planDidChange(resetPage: false)
    }

    func isPlanned(_ course: PlannerCourse) -> Bool { plan.contains(course.id) }

    func clashes(of course: PlannerCourse) -> [PlannerCourse] {
        CoursePlannerMath.clashes(of: course, in: planned)
    }

    private func save() {
        guard let catalog else { return }
        store.write(plan, term: catalog.term)
    }

    private func planDidChange(resetPage: Bool) {
        let byID = catalog?.byID ?? [:]
        planned = plan.compactMap { byID[$0] }
        clashes = CoursePlannerMath.clashes(planned)
        clashingIDs = Set(clashes.values.flatMap { $0.map(\.id) })
        recomputeResults(resetPage: resetPage)
    }

    // MARK: - 找課

    private func scheduleSearch() {
        searchTask?.cancel()
        let delay = searchDelay
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.recomputeResults(resetPage: true)
        }
    }

    /// 立刻套用目前的關鍵字（例如按下搜尋鍵）。
    func commitSearch() {
        searchTask?.cancel()
        recomputeResults(resetPage: true)
    }

    private func recomputeResults(resetPage: Bool) {
        guard let catalog else {
            results = []
            return
        }
        results = catalog.search(query, filter: filter, busy: Set(planned.flatMap(\.times)))
        if resetPage { visibleCount = CoursePlannerRules.pageSize }
    }

    /// 列到接近目前最後一門時再多列 100 門；一次只加一頁。
    func resultAppeared(_ course: PlannerCourse) {
        guard hasMoreResults,
              let index = results.prefix(visibleCount).lastIndex(where: { $0.id == course.id }),
              index >= visibleCount - 10 else { return }
        visibleCount = min(results.count, visibleCount + CoursePlannerRules.pageSize)
    }

    // MARK: - 分享與匯入

    func beginSharing() {
        guard !plan.isEmpty else { return }
        guard shareURL != nil else {
            message = "試排超過 \(PlannerShare.maxCourses) 門課，無法放進一個分享連結。"
            return
        }
        isSharing = true
    }

    func receiveScanned(_ share: PlannerShare) {
        isScanning = false
        receive(share)
    }

    func receive(_ share: PlannerShare) {
        pendingShare = share
        evaluatePendingShare(final: status != .loading && status != .refreshing)
    }

    /// 分享的學期和畫面上的資料不同時，等這次下載結束再判斷，免得拿舊副本誤判。
    private func evaluatePendingShare(final: Bool) {
        guard let share = pendingShare else { return }
        guard let catalog else {
            if final {
                pendingShare = nil
                message = "課程資料還沒讀到，無法匯入這份試排。"
            }
            return
        }
        let check = PlannerImportCheck.check(share, against: catalog)
        if case .otherTerm = check, !final { return }
        pendingShare = nil
        switch check {
        case let .ready(candidate):
            tab = .plan
            detail = nil
            importCandidate = candidate
        default:
            message = check.message
        }
    }

    func confirmImport(_ candidate: PlannerImportCandidate, mode: PlannerImportMode) {
        importCandidate = nil
        guard let catalog, catalog.term == candidate.term else {
            message = "課程資料已經換了學期，沒有匯入。"
            return
        }
        let known = candidate.known.filter { catalog.byID[$0] != nil }
        plan = mode.apply(current: plan, incoming: known)
        undo = nil
        save()
        tab = .plan
        planDidChange(resetPage: false)
    }

    func importSummary(_ candidate: PlannerImportCandidate) -> String {
        let names = candidate.known.prefix(6).compactMap { catalog?.byID[$0]?.name }.map { "・\($0)" }
        var lines = names
        if candidate.known.count > 6 { lines.append("…還有 \(candidate.known.count - 6) 門") }
        if candidate.missing > 0 { lines.append("\n有 \(candidate.missing) 門課已經不在課程資料裡。") }
        return lines.joined(separator: "\n")
    }
}
