import SwiftUI

/// 首頁的「最近待繳」。
struct HomeUpcomingSection: View {
    /// 每次下拉更新時遞增，觸發強制重新載入。
    let refreshRequest: Int
    private let submissionRepository: (any MoodleSubmissionRepositoryProtocol)?
    private let fixedNow: Date?
    @StateObject private var courses: MoodleViewModel
    @StateObject private var model: MoodleUpcomingViewModel
    @State private var retry = 0
    @State private var isLoading = true
    @State private var navigationOwner = UUID()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    #if DEBUG
    private static let fixture = HomeUIFixture.scenario.map { scenario in
        MoodleUIFixtureUpcomingClient(repository: MoodleUIFixtureRepository(),
                                      empty: scenario == "empty", failNext: scenario == "error")
    }
    #endif

    init(refreshRequest: Int) {
        self.refreshRequest = refreshRequest
        #if DEBUG
        if let fixture = Self.fixture {
            let now = MoodleUIFixtureUpcomingClient.referenceDate
            submissionRepository = fixture.repository
            fixedNow = now
            _courses = StateObject(wrappedValue: MoodleViewModel(repository: fixture.repository))
            _model = StateObject(wrappedValue: MoodleUpcomingViewModel(
                repository: MoodleUpcomingRepository(client: fixture), clock: { now }))
            return
        }
        #endif
        submissionRepository = nil
        fixedNow = nil
        _courses = StateObject(wrappedValue: MoodleViewModel())
        _model = StateObject(wrappedValue: MoodleUpcomingViewModel())
    }

    var body: some View {
        // 首頁會停留很久又不重抓，倒數與截止狀態要跟著目前時間走，不能用 model.now。
        TimelineView(.everyMinute) { context in
            let now = fixedNow ?? context.date
            let items = model.homePreview(now: now)
            VStack(alignment: .leading, spacing: 12) {
                header(showsAll: !items.isEmpty)
                VStack(spacing: 0) { content(items, now: now) }
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .task(id: request) { await load() }
        .modifier(MoodleUpcomingNavigation(model: model, repository: submissionRepository, owner: navigationOwner))
    }

    private var request: Int { refreshRequest + retry }

    private func load() async {
        isLoading = true
        // 其他畫面重新登入 M 園區會把 model 重設回 .loading；再次出現時連課程一起重抓。
        await courses.loadHome(upcoming: model, request: request, reloadsCourses: model.state == .loading) {
            guard let saved = LoginRepository.shared.getSavedCredentials() else { return nil }
            return (saved.username, saved.password)
        }
        // 被取代的舊工作不能結束新工作的載入狀態。
        if !Task.isCancelled { isLoading = false }
    }

    private func header(showsAll: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("最近待繳")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if showsAll {
                NavigationLink {
                    MoodleUpcomingListView(model: model, submissionRepository: submissionRepository)
                } label: {
                    Text("查看全部")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看全部待繳作業")
                // 保留 44pt 點擊區，但不撐高標題列。
                .padding(.vertical, -12)
            }
        }
    }

    @ViewBuilder
    private func content(_ items: [MoodleUpcomingItem], now: Date) -> some View {
        switch model.state {
        case .loading, .failed:
            // 沒有載入工作卻停在 .loading，代表登入狀態被重設，給重試而不是一直轉圈。
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .accessibilityLabel("正在載入待繳作業")
            } else {
                failure("待繳作業載入失敗")
            }
        case .empty:
            emptyMessage
        case .loaded:
            if model.refreshError != nil {
                failure("更新失敗，顯示上次資料")
                Divider().padding(.leading, 16)
            }
            if items.isEmpty { emptyMessage }
            ForEach(items) { item in
                row(item, now: now)
                if item.id != items.last?.id { Divider().padding(.leading, 16) }
            }
        }
    }

    private var emptyMessage: some View {
        Text("近兩週沒有待繳作業")
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 64)
    }

    private func failure(_ message: String) -> some View {
        HStack(spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { retry += 1 } label: {
                Text("重試")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 64)
    }

    private func row(_ item: MoodleUpcomingItem, now: Date) -> some View {
        let stacked = dynamicTypeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        let subtitle = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        let late = item.dueDate < now
        let countdown = MoodlePresentation.upcomingCountdown(item.dueDate, now: now)
        let color: Color = late ? .red : item.dueDate.timeIntervalSince(now) < 86400 ? .orange : .secondary
        let opening = model.openingID == item.id
        let spokenDue = MoodlePresentation.upcomingWhen(item.dueDate, now: now, accessibility: true)
        return Button { model.open(item, owner: navigationOwner) } label: {
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.body.weight(.semibold)).lineLimit(2)
                    subtitle {
                        Text(item.courseName).lineLimit(stacked ? 2 : 1)
                        if !stacked { Text("·") }
                        Text(MoodlePresentation.upcomingWhen(item.dueDate, now: now)).fixedSize().layoutPriority(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(opening ? "開啟中…" : late ? "還能補交" : countdown)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(opening ? .secondary : color)
                    .fixedSize()
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(item.name)，\(item.courseName)，截止：\(spokenDue)，\(countdown)\(late ? "，還能補交" : "")")
        .accessibilityValue(opening ? "開啟中" : "")
    }
}

extension MoodleUpcomingViewModel {
    /// 先濾掉已截止再取前幾份：載入後才過補交期限的作業，會排在還能交的前面。
    func homePreview(now: Date, limit: Int = 3) -> [MoodleUpcomingItem] {
        Array(items.filter { MoodleUpcomingRules.group($0, now: now) != .closed }.prefix(limit))
    }
}
