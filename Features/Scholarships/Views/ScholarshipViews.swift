import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import WebKit

/// 子畫面共用的資料來源；正式版讀校務系統，DEBUG fixture 換成離線資料。
struct ScholarshipDependencies: Sendable {
    var currentSession: @MainActor @Sendable () -> String? = { UserDefaults.standard.string(forKey: StorageKeys.authSessionID) }
    var currentAccount: @MainActor @Sendable () -> String? = { UserDefaults.standard.string(forKey: "app.user.username") }
    var recordsLoader: @Sendable (ScholarshipRecordKind) -> ScholarshipRecordsModel.Loader? = { _ in nil }
    var download: ScholarshipFileModel.Download = ScholarshipFileModel.liveDownload
    var now: @Sendable () -> Date = { Date() }
}

/// 登入身分變了（登出、換帳號）就清掉畫面上的個人資料。
private struct ScholarshipAccountKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    var scholarshipAccount: String {
        get { self[ScholarshipAccountKey.self] }
        set { self[ScholarshipAccountKey.self] = newValue }
    }
}

/// 首頁入口：把登入狀態交給底下的畫面。
struct ScholarshipsEntryView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ScholarshipListView()
            .environment(\.scholarshipAccount, appState.isAuthenticated ? (appState.currentUser?.username ?? "") : "")
    }
}

// MARK: - 列表

struct ScholarshipListView: View {
    @StateObject private var model: ScholarshipListModel
    @State private var query = ""
    @State private var filter: ScholarshipStatus?
    private let dependencies: ScholarshipDependencies

    init(model: ScholarshipListModel? = nil, dependencies: ScholarshipDependencies = .init(),
         initialQuery: String = "", initialFilter: ScholarshipStatus? = nil) {
        _model = StateObject(wrappedValue: model ?? .list(dependencies))
        _query = State(initialValue: initialQuery)
        _filter = State(initialValue: initialFilter)
        self.dependencies = dependencies
    }

    var body: some View {
        ScholarshipPageContainer(model: model, loadingTitle: "正在讀取獎助學金",
                                 failureTitle: "無法讀取獎助學金") { items in
            list(items)
        }
        .navigationTitle("獎助學金")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func list(_ items: [Scholarship]) -> some View {
        let now = dependencies.now()
        let shown = ScholarshipRules.sorted(items, now: now)
            .filter { (filter == nil || $0.status(at: now) == filter) && $0.matches(query) }
        let openCount = items.filter { $0.status(at: now) == .open }.count
        return List {
            Section {
                NavigationLink {
                    ScholarshipRecordsHubView(dependencies: dependencies)
                } label: {
                    ScholarshipIconRow(icon: "person.text.rectangle", color: .teal,
                                       title: "我的申請與補助紀錄", subtitle: "獎助學金申請、學雜費減免、就學貸款")
                }
            }
            Section {
                ScholarshipFilterBar(selection: $filter, openCount: openCount)
                    .listRowInsets(EdgeInsets(top: Theme.Spacing.xsmall, leading: 0, bottom: Theme.Spacing.xsmall, trailing: 0))
                    .listRowBackground(Color.clear)
            }
            if shown.isEmpty {
                Section {
                    ContentUnavailableView(items.isEmpty ? "目前沒有公告的獎助學金" : "找不到符合的獎助學金",
                                           systemImage: "doc.text.magnifyingglass",
                                           description: Text(items.isEmpty ? "學校公告後會列在這裡。" : "換個關鍵字或篩選試試。"))
                }
            } else {
                ForEach(ScholarshipStatus.allCases, id: \.self) { group in
                    let members = shown.filter { $0.status(at: now) == group }
                    if !members.isEmpty {
                        Section {
                            ForEach(members) { item in
                                NavigationLink {
                                    ScholarshipDetailView(scholarship: item, dependencies: dependencies)
                                } label: {
                                    ScholarshipRow(item: item, now: now)
                                }
                            }
                        } header: {
                            Text("\(group.label)（\(members.count)）")
                        }
                    }
                }
            }
            Section {} footer: {
                ScholarshipSourceFooter(updatedAt: model.updatedAt,
                                        note: "期限最後一天算整天，以校務系統公告為準。")
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋名稱、資格或身分")
        .refreshable { await model.refreshAndWait() }
    }
}

private struct ScholarshipFilterBar: View {
    @Binding var selection: ScholarshipStatus?
    let openCount: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.xsmall) {
                chip("全部", value: nil)
                chip("受理中（\(openCount)）", value: .open)
                chip("即將開始", value: .upcoming)
                chip("已截止", value: .closed)
            }
            .padding(.horizontal, Theme.Spacing.medium)
        }
    }

    private func chip(_ title: String, value: ScholarshipStatus?) -> some View {
        let selected = selection == value
        return Button {
            selection = value
        } label: {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, Theme.Spacing.small)
                .frame(minHeight: 44)
                .foregroundStyle(selected ? Color.white : Theme.Colors.label)
                .background(Capsule().fill(selected ? Theme.Colors.accent : Theme.Colors.tertiaryFill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("篩選獎助學金")
    }
}

struct ScholarshipRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: Scholarship
    let now: Date

    var body: some View {
        let status = item.status(at: now)
        let soon = item.closesSoon(at: now)
        VStack(alignment: .leading, spacing: Theme.Spacing.xxsmall) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.xxsmall))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Spacing.xsmall))
            layout {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(item.name.isEmpty ? Theme.Colors.secondaryLabel : Theme.Colors.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScholarshipBadge(label: status.label, color: Self.color(status, soon: soon))
            }
            let meta = [item.category, item.amount].filter { !$0.isEmpty }.joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta).font(.subheadline).foregroundStyle(Theme.Colors.secondaryLabel)
            }
            Label(ScholarshipRules.when(item, now: now), systemImage: soon ? "exclamationmark.circle" : "clock")
                .font(.footnote.weight(soon ? .semibold : .regular))
                .foregroundStyle(soon ? Theme.Colors.warning : Theme.Colors.secondaryLabel)
            if !item.identities.isEmpty {
                Label(item.identities.prefix(3).joined(separator: "、") + (item.identities.count > 3 ? "⋯" : ""),
                      systemImage: "person.2")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryLabel)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, Theme.Spacing.xxsmall)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    static func color(_ status: ScholarshipStatus, soon: Bool) -> Color {
        switch status {
        case .open: return soon ? Theme.Colors.warning : Theme.Colors.success
        case .upcoming: return Theme.Colors.info
        case .unknown, .closed: return Theme.Colors.secondaryLabel
        }
    }
}

/// 狀態文字本身就說明狀態，顏色只是輔助。
struct ScholarshipBadge: View {
    let label: String
    let color: Color

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, Theme.Spacing.xsmall)
            .padding(.vertical, Theme.Spacing.xxsmall)
            .background(Capsule().fill(color.opacity(0.14)))
            .fixedSize()
    }
}

private struct ScholarshipIconRow: View {
    let icon: String
    let color: Color
    let title: String
    var subtitle: String?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 32

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(color)
                .frame(width: iconSize, height: iconSize)
                .background(RoundedRectangle(cornerRadius: Theme.CornerRadius.xsmall).fill(color.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(Theme.Colors.secondaryLabel)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

private struct ScholarshipSourceFooter: View {
    let updatedAt: Date?
    let note: String

    private static let timeFormat = Date.FormatStyle(
        date: .long, time: .shortened,
        locale: Locale(identifier: "zh_Hant_TW"),
        calendar: Calendar(identifier: .gregorian),
        timeZone: TimeZone(identifier: "Asia/Taipei") ?? .gmt
    )

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxsmall) {
            Text(note)
            if let updatedAt { Text("查詢時間：\(Self.timeFormat.format(updatedAt))") }
            Text("資料來源：國立宜蘭大學教務行政資訊系統，下拉可重新查詢。")
        }
        .font(.footnote)
        .foregroundStyle(Theme.Colors.secondaryLabel)
        .textCase(nil)
    }
}

// MARK: - 詳情

struct ScholarshipDetailView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scholarshipAccount) private var account
    @StateObject private var files: ScholarshipFileModel
    let scholarship: Scholarship
    private let dependencies: ScholarshipDependencies

    init(scholarship: Scholarship, dependencies: ScholarshipDependencies = .init()) {
        self.scholarship = scholarship
        self.dependencies = dependencies
        _files = StateObject(wrappedValue: ScholarshipFileModel(dependencies: dependencies))
    }

    var body: some View {
        let s = scholarship
        let now = dependencies.now()
        let status = s.status(at: now)
        List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xsmall) {
                    Text(s.title)
                        .font(.title2.bold())
                        .foregroundStyle(s.name.isEmpty ? Theme.Colors.secondaryLabel : Theme.Colors.label)
                        .accessibilityAddTraits(.isHeader)
                    ScholarshipBadge(label: status.label, color: ScholarshipRow.color(status, soon: s.closesSoon(at: now)))
                }
                .padding(.vertical, Theme.Spacing.xxsmall)
                ScholarshipField(title: "申請期限", value: s.period.isEmpty ? "未提供" : s.period)
                if status == .open || status == .upcoming {
                    ScholarshipField(title: "提醒", value: ScholarshipRules.when(s, now: now),
                                     emphasis: s.closesSoon(at: now))
                }
                if !s.category.isEmpty { ScholarshipField(title: "分類", value: s.category) }
                if !s.amount.isEmpty { ScholarshipField(title: "金額", value: s.amount, emphasis: true) }
                if !s.identities.isEmpty { ScholarshipField(title: "身分條件", value: s.identities.joined(separator: "、")) }
            }
            textSection("申請資格", s.eligibility)
            textSection("應繳資料", s.documents)
            textSection("注意事項", s.notes)
            if !s.links.isEmpty {
                Section {
                    ForEach(s.links, id: \.self) { link in
                        linkRow(link)
                    }
                } header: {
                    Text("相關辦法與檔案")
                } footer: {
                    Text("校務系統的檔案會用你的登入下載後在 App 內開啟；其他網址以瀏覽器開啟。")
                }
            }
            Section {} footer: {
                Text("申請方式依各項辦法，多數需繳交紙本到承辦單位。")
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("獎助學金")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: account) { _, _ in files.cancel() }
        .onDisappear { if files.pdf == nil { files.cancel() } }
        .sheet(item: $files.pdf) { pdf in
            ScholarshipPDFSheet(pdf: pdf)
        }
        .alert("無法開啟檔案", isPresented: Binding(get: { files.errorMessage != nil },
                                                 set: { if !$0 { files.errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(files.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func textSection(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            Section(title) {
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Theme.Spacing.xxsmall)
            }
        }
    }

    private func linkRow(_ link: Scholarship.Link) -> some View {
        let inApp = ScholarshipEndpoint.needsSchoolSignIn(link.url)
        let isDocument = inApp || link.url.pathExtension.lowercased() == "pdf"
        let isOpening = files.opening == link.url
        return Button {
            if inApp { files.open(link) } else { openURL(link.url) }
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                ScholarshipIconRow(icon: isDocument ? "doc.richtext" : "link", color: .blue,
                                   title: link.label, subtitle: inApp ? "校務系統檔案" : link.url.host)
                Spacer(minLength: 0)
                if isOpening {
                    ProgressView().accessibilityHidden(true)
                } else {
                    Image(systemName: inApp ? "chevron.right" : "arrow.up.right.square")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.tertiaryLabel)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(files.opening != nil && !isOpening)
        .accessibilityValue(isOpening ? "正在下載" : "")
        .accessibilityHint(inApp ? "下載後在 App 內開啟" : "以瀏覽器開啟")
    }
}

private struct ScholarshipField: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let value: String
    var emphasis = false

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.xxsmall))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Spacing.small))
        layout {
            Text(title)
                .foregroundStyle(Theme.Colors.secondaryLabel)
                .frame(minWidth: dynamicTypeSize.isAccessibilitySize ? nil : 72, alignment: .leading)
            Text(value)
                .fontWeight(emphasis ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 我的紀錄

struct ScholarshipRecordsHubView: View {
    let dependencies: ScholarshipDependencies

    var body: some View {
        List {
            Section {
                ForEach(ScholarshipRecordKind.allCases) { kind in
                    NavigationLink {
                        ScholarshipRecordsView(kind: kind, dependencies: dependencies)
                    } label: {
                        ScholarshipIconRow(icon: kind.systemImage, color: Self.color(kind), title: kind.title)
                    }
                }
            } footer: {
                Text("資料來自校務系統的「我的紀錄」，列出所有學年度。學校的獎助學金多數以紙本申請，這裡只供查詢。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("我的紀錄")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func color(_ kind: ScholarshipRecordKind) -> Color {
        switch kind {
        case .applications: return .teal
        case .waivers: return .green
        case .loans: return .indigo
        }
    }
}

struct ScholarshipRecordsView: View {
    @StateObject private var model: ScholarshipRecordsModel
    let kind: ScholarshipRecordKind

    init(kind: ScholarshipRecordKind, dependencies: ScholarshipDependencies = .init()) {
        self.kind = kind
        _model = StateObject(wrappedValue: .records(kind, dependencies))
    }

    var body: some View {
        ScholarshipPageContainer(model: model, loadingTitle: "正在讀取\(kind.title)紀錄",
                                 failureTitle: "無法讀取\(kind.title)紀錄") { rows in
            List {
                if rows.isEmpty {
                    Section {
                        ContentUnavailableView(kind.emptyTitle, systemImage: kind.systemImage,
                                               description: Text("已查詢所有學年度。"))
                    }
                } else {
                    ForEach(rows) { row in
                        Section { ScholarshipRecordCard(row: row, kind: kind) }
                    }
                }
                Section {} footer: {
                    ScholarshipSourceFooter(updatedAt: model.updatedAt,
                                            note: "欄位依校務系統原樣顯示，不含學號與姓名。")
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await model.refreshAndWait() }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ScholarshipRecordCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let row: ScholarshipRecordRow
    let kind: ScholarshipRecordKind

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xsmall) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.xxsmall))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Spacing.xsmall))
            layout {
                Text(row.title(kind: kind))
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let status = row.statusField {
                    ScholarshipBadge(label: status.value, color: Self.color(ScholarshipRecordRow.tone(status.value)))
                        .accessibilityLabel("\(status.label)：\(status.value)")
                }
            }
            ForEach(Array(row.details.enumerated()), id: \.offset) { _, field in
                ScholarshipField(title: field.label, value: field.value)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, Theme.Spacing.xxsmall)
    }

    private static func color(_ tone: ScholarshipRecordTone) -> Color {
        switch tone {
        case .positive: return Theme.Colors.success
        case .negative: return Theme.Colors.error
        case .pending: return Theme.Colors.warning
        }
    }
}

// MARK: - 讀取中、失敗與校方頁面

/// 讀取校務頁面時的共用外框：讀取進度、失敗重試，以及必要時顯示校方頁面
/// 讓使用者完成登入或驗證。
struct ScholarshipPageContainer<Value, Content: View>: View {
    @ObservedObject var model: ScholarshipPageModel<Value>
    @Environment(\.scholarshipAccount) private var account
    let loadingTitle: String
    let failureTitle: String
    @ViewBuilder let content: (Value) -> Content
    @State private var showSchoolPage = false
    @State private var isWaitingLong = false

    private var isShowingSchoolPage: Bool { showSchoolPage && model.webView != nil }

    var body: some View {
        ZStack {
            if let webView = model.webView {
                ScholarshipWebView(webView: webView)
                    .id(ObjectIdentifier(webView))
                    .allowsHitTesting(isShowingSchoolPage)
                    .accessibilityHidden(!isShowingSchoolPage)
            }
            main
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 校方頁面就疊在底下，沒有底色會透出白色網頁。
                .background(Theme.Colors.groupedBackground)
                .opacity(isShowingSchoolPage ? 0 : 1)
                .allowsHitTesting(!isShowingSchoolPage)
                .accessibilityHidden(isShowingSchoolPage)
        }
        .background(Theme.Colors.groupedBackground)
        .safeAreaInset(edge: .bottom) {
            if isShowingSchoolPage {
                Text("若校方要求登入或驗證，請在此完成。讀到資料後會自動返回。")
                    .font(.footnote).padding().frame(maxWidth: .infinity).background(.bar)
            }
        }
        .toolbar {
            if model.webView != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showSchoolPage ? "返回" : "校方頁面") { showSchoolPage.toggle() }
                }
            }
        }
        .task(id: model.webView.map(ObjectIdentifier.init)) {
            showSchoolPage = false
            isWaitingLong = false
            guard model.webView != nil else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard model.isLoading, model.webView != nil, model.value == nil else { return }
            isWaitingLong = true
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            if model.isLoading, model.webView != nil, model.value == nil { showSchoolPage = true }
        }
        .task { model.loadIfNeeded() }
        .onChange(of: account) { _, _ in model.reset(); model.loadIfNeeded() }
        // 推入下一頁也會觸發；只停止進行中的讀取，已讀到的資料保留。
        .onDisappear { model.stopLoading() }
    }

    @ViewBuilder private var main: some View {
        if let value = model.value {
            content(value)
                .safeAreaInset(edge: .top) {
                    if let message = model.errorMessage {
                        Label("更新失敗，目前顯示先前讀到的資料。\(message)", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.warning)
                            .padding(Theme.Spacing.small)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.bar)
                    }
                }
        } else if let message = model.errorMessage, !model.isLoading {
            failure(message)
        } else {
            ScholarshipConnectingView(title: loadingTitle, stage: model.stage, isWaitingLong: isWaitingLong) {
                showSchoolPage = true
            }
        }
    }

    private func failure(_ message: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(Theme.Colors.warning)
                    .accessibilityHidden(true)
                Text(failureTitle)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .foregroundStyle(Theme.Colors.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: model.refresh) {
                    Label("重新查詢", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Colors.accent)
            }
            .padding(Theme.Spacing.large)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct ScholarshipConnectingView: View {
    let title: String
    let stage: AcadePageLoadStage
    let isWaitingLong: Bool
    let showSchoolPage: () -> Void
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Image(systemName: "graduationcap")
                        .font(.largeTitle)
                        .foregroundStyle(Theme.Colors.accent)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("使用你在 App 的登入，向教務系統查詢。")
                        .font(.subheadline)
                        .foregroundStyle(Theme.Colors.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    ForEach(AcadePageLoadStage.allCases, id: \.self) { item in
                        stageRow(item)
                    }
                }
                .transaction { $0.animation = nil }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
                if isWaitingLong {
                    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                        Text("比平常久一些").font(.headline)
                        Text("校方可能要求登入或驗證，請查看校方頁面並完成操作。")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Colors.secondaryLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(action: showSchoolPage) {
                            Label("查看校方頁面", systemImage: "safari")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(Theme.Spacing.large)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .tint(Theme.Colors.accent)
    }

    private func stageRow(_ item: AcadePageLoadStage) -> some View {
        let done = item.rawValue < stage.rawValue
        let active = item == stage
        return HStack(spacing: Theme.Spacing.small) {
            Group {
                if active {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: iconSize * 0.75))
                        .foregroundStyle(done ? Theme.Colors.accent : Theme.Colors.secondaryLabel)
                }
            }
            .frame(width: iconSize, height: iconSize)
            Text(item.title)
                .foregroundStyle(active ? Theme.Colors.label : Theme.Colors.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title)，\(done ? "已完成" : active ? "進行中" : "等待中")")
    }
}

private struct ScholarshipWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    // 讀取與取消由 AcadePageReader 管理，移除這層外框不會停止讀取。
}

// MARK: - PDF

private struct ScholarshipPDFFile: Transferable {
    let pdf: ScholarshipPDF
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { $0.pdf.data }
            .suggestedFileName { "\($0.pdf.title.isEmpty ? "獎助學金檔案" : $0.pdf.title).pdf" }
    }
}

private struct ScholarshipPDFSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pdf: ScholarshipPDF

    var body: some View {
        NavigationStack {
            ScholarshipPDFPreview(data: pdf.data)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(pdf.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: ScholarshipPDFFile(pdf: pdf),
                                  preview: SharePreview(pdf.title, image: Image(systemName: "doc.richtext"))) {
                            Label("分享或儲存 PDF", systemImage: "square.and.arrow.up")
                        }
                    }
                }
        }
    }
}

private struct ScholarshipPDFPreview: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data)
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
    static func dismantleUIView(_ uiView: PDFView, coordinator: ()) { uiView.document = nil }
}
