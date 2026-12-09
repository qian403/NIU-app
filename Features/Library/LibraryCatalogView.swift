import SwiftUI
import Combine

@MainActor
final class LibraryCatalogViewModel: ObservableObject {
    @Published var keyword = "" {
        didSet { if keyword.isEmpty, !oldValue.isEmpty { clearResults() } }
    }
    @Published var field: LibrarySearchField = .keyword {
        didSet { if field != oldValue, query != nil { search() } }
    }
    /// The submitted search, including its filters; nil before the first search.
    @Published private(set) var query: LibrarySearchQuery?
    @Published private(set) var books: [LibraryBook] = []
    @Published private(set) var total = 0
    @Published private(set) var facets: [LibraryFacet] = []
    @Published private(set) var holdings: [Int: [LibraryHolding]] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var recents: [String]

    private static let physicalKey = "library.catalog.physicalOnly"
    private static let recentsKey = "library.catalog.recent"
    private var page = 0
    private var totalPage = 0
    private var work: Task<Void, Never>?

    init() {
        recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
    }

    var canLoadMore: Bool { page < totalPage && !isLoading && errorMessage == nil }

    func search() {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        remember(text)
        facets = []
        // Availability is what most people search for, so it stays on between searches.
        start(LibrarySearchQuery(keyword: text, field: field,
                                 physicalOnly: UserDefaults.standard.bool(forKey: Self.physicalKey)))
    }

    func search(recent text: String) {
        keyword = text
        search()
    }

    func removeRecents(at offsets: IndexSet) {
        recents.remove(atOffsets: offsets)
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    func clearRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
    }

    // MARK: Filters apply immediately

    func togglePhysicalOnly() {
        update { $0.physicalOnly.toggle() }
        UserDefaults.standard.set(query?.physicalOnly ?? false, forKey: Self.physicalKey)
    }

    func setFilter(_ index: String, to value: String?) {
        update { $0.filters[index] = value }
    }

    func setStartYear(_ year: Int?) {
        update { $0.startYear = year }
    }

    func clearFilters() {
        update {
            $0.filters = [:]
            $0.startYear = nil
            $0.physicalOnly = false
        }
        UserDefaults.standard.set(false, forKey: Self.physicalKey)
    }

    func loadMore() {
        guard canLoadMore else { return }
        load(page: page + 1)
    }

    func retry() {
        errorMessage = nil
        load(page: page + 1)
    }

    private func update(_ change: (inout LibrarySearchQuery) -> Void) {
        guard var next = query else { return }
        change(&next)
        guard next != query else { return }
        start(next)
    }

    private func remember(_ text: String) {
        recents.removeAll { $0 == text }
        recents.insert(text, at: 0)
        recents = Array(recents.prefix(8))
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    private func clearResults() {
        work?.cancel()
        query = nil
        books = []
        facets = []
        total = 0
        isLoading = false
        errorMessage = nil
    }

    private func start(_ next: LibrarySearchQuery) {
        query = next
        books = []
        total = 0
        page = 0
        totalPage = 0
        load(page: 1)
    }

    private func load(page next: Int) {
        guard let request = query else { return }
        work?.cancel()
        isLoading = true
        errorMessage = nil
        work = Task {
            do {
                let result = try await LibraryCatalogService.shared.search(request, page: next)
                guard !Task.isCancelled, request == query else { return }
                let added = result.books.filter { book in !books.contains { $0.id == book.id } }
                books += added
                total = result.total
                page = result.pageNo
                totalPage = result.totalPage
                if next == 1 { facets = result.facets }
                isLoading = false
                await loadHoldings(for: added)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "無法連線至館藏查詢系統"
                isLoading = false
            }
        }
    }

    /// One request per result page; a failure only leaves the rows without availability.
    private func loadHoldings(for books: [LibraryBook]) async {
        let ids = books.filter { !$0.isEBookOnly && holdings[$0.id] == nil }.map(\.id)
        guard !ids.isEmpty,
              let found = try? await LibraryCatalogService.shared.holdings(of: ids),
              !Task.isCancelled else { return }
        holdings.merge(found) { _, new in new }
    }
}

struct LibraryCatalogView: View {
    @StateObject private var model = LibraryCatalogViewModel()

    var body: some View {
        List {
            if model.query == nil {
                recentSection
            } else {
                resultSection
            }
            if let message = model.errorMessage {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button("重試", action: model.retry)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let query = model.query {
                LibraryFilterBar(model: model, query: query)
            }
        }
        .overlay { emptyState }
        .searchable(text: $model.keyword, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: model.field == .keyword ? "書名、作者、ISBN" : model.field.label)
        .searchScopes($model.field, activation: .onSearchPresentation) {
            ForEach(LibrarySearchField.allCases) { Text($0.label).tag($0) }
        }
        .onSubmit(of: .search, model.search)
        .navigationDestination(for: LibraryBook.self) { book in
            LibraryBookDetailView(book: book, prefetched: model.holdings[book.id])
        }
        .navigationTitle("館藏查詢")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    @ViewBuilder
    private var recentSection: some View {
        if !model.recents.isEmpty {
            Section {
                ForEach(model.recents, id: \.self) { text in
                    Button { model.search(recent: text) } label: {
                        Label(text, systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(.primary)
                    }
                }
                .onDelete(perform: model.removeRecents)
            } header: {
                HStack {
                    Text("最近搜尋")
                    Spacer()
                    Button("清除", action: model.clearRecents)
                        .font(.footnote)
                        .textCase(nil)
                }
            }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        if !model.books.isEmpty {
            Section {
                ForEach(model.books) { book in
                    NavigationLink(value: book) {
                        LibraryBookRow(book: book, holdings: model.holdings[book.id])
                    }
                    .onAppear { if book == model.books.last { model.loadMore() } }
                }
                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } header: {
                Text("共 \(model.total) 筆")
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.isLoading, model.books.isEmpty {
            ProgressView()
        } else if let query = model.query, model.books.isEmpty, model.errorMessage == nil {
            if query.activeFilterCount > 0 {
                ContentUnavailableView {
                    Label("沒有符合篩選的館藏", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("清除篩選", action: model.clearFilters)
                }
            } else {
                ContentUnavailableView.search(text: query.keyword)
            }
        }
    }
}

// MARK: - Filter bar

private struct LibraryFilterBar: View {
    @ObservedObject var model: LibraryCatalogViewModel
    let query: LibrarySearchQuery

    private static let thisYear = Calendar.current.component(.year, from: Date())

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if query.activeFilterCount > 0 {
                    Button(action: model.clearFilters) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .background(Color(uiColor: .secondarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除篩選")
                }
                Button(action: model.togglePhysicalOnly) {
                    FilterChip(title: "實體館藏", isOn: query.physicalOnly, showsMenu: false)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(query.physicalOnly ? .isSelected : [])

                Menu {
                    Picker("出版年", selection: Binding(get: { query.startYear },
                                                       set: { model.setStartYear($0) })) {
                        Text("不限").tag(Int?.none)
                        ForEach([1, 3, 5, 10], id: \.self) { span in
                            Text("近 \(span) 年").tag(Int?.some(Self.thisYear - span + 1))
                        }
                    }
                } label: {
                    FilterChip(title: query.startYear.map { "\(String($0)) 後" } ?? "出版年",
                               isOn: query.startYear != nil, showsMenu: true)
                }

                ForEach(model.facets) { facet in
                    let chosen = query.filters[facet.index]
                    Menu {
                        Picker(facet.title, selection: Binding(get: { chosen },
                                                               set: { model.setFilter(facet.index, to: $0) })) {
                            Text("不限").tag(String?.none)
                            ForEach(facet.options.prefix(20)) { option in
                                Text("\(option.label)（\(option.count)）").tag(String?.some(option.value))
                            }
                        }
                    } label: {
                        FilterChip(title: facet.options.first { $0.value == chosen }?.label ?? facet.title,
                                   isOn: chosen != nil, showsMenu: true)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .disabled(model.isLoading && model.books.isEmpty)
    }
}

private struct FilterChip: View {
    let title: String
    let isOn: Bool
    let showsMenu: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            if showsMenu {
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
        }
        .font(.subheadline.weight(isOn ? .semibold : .regular))
        .foregroundStyle(isOn ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(isOn ? Color.accentColor : Color(uiColor: .secondarySystemFill), in: Capsule())
        .contentShape(Capsule())
    }
}

// MARK: - Rows

/// The shelf the reader should walk to: an on-shelf copy first, otherwise any copy.
private func primaryHolding(_ holdings: [LibraryHolding]) -> LibraryHolding? {
    holdings.first(where: \.isOnShelf) ?? holdings.first
}

private struct LibraryBookRow: View {
    let book: LibraryBook
    let holdings: [LibraryHolding]?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(book.title)
                .font(.headline)
                .lineLimit(3)
            Text([book.author, book.year].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            availability.padding(.top, 2)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var availability: some View {
        if book.isEBookOnly {
            Label("電子書", systemImage: "ipad")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.blue)
        } else if let holdings {
            if let holding = primaryHolding(holdings) {
                let onShelf = holdings.filter(\.isOnShelf).count
                VStack(alignment: .leading, spacing: 2) {
                    Label(onShelf > 0 ? "在館 \(onShelf) 本" + (holdings.count > onShelf ? "/共 \(holdings.count) 本" : "")
                                      : holding.status,
                          systemImage: onShelf > 0 ? "checkmark.circle.fill" : "clock.fill")
                        .foregroundStyle(onShelf > 0 ? .green : .orange)
                    Text([holding.room.isEmpty ? holding.library : holding.room, holding.callNumber]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.footnote.weight(.medium))
            }
        } else {
            Text("在館 1 本 · 4樓中文圖書區").font(.footnote).redacted(reason: .placeholder)
        }
    }
}

// MARK: - Detail

private struct LibraryBookDetailView: View {
    let book: LibraryBook
    @State private var holdings: [LibraryHolding]?
    @State private var failed = false

    init(book: LibraryBook, prefetched: [LibraryHolding]?) {
        self.book = book
        _holdings = State(initialValue: prefetched)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(book.title).font(.title3.bold())
                    if !book.author.isEmpty { Text(book.author).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
                .textSelection(.enabled)
            }

            if !book.isEBookOnly {
                Section("館藏") {
                    if let holdings {
                        if holdings.isEmpty {
                            Text("沒有實體館藏").foregroundStyle(.secondary)
                        }
                        ForEach(holdings) { LibraryHoldingRow(holding: $0) }
                    } else if failed {
                        Button("重新載入館藏") { Task { await load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }

            Section {
                if !book.publisher.isEmpty { LabeledContent("出版者", value: book.publisher) }
                if !book.year.isEmpty { LabeledContent("出版年", value: book.year) }
                if !book.classNumber.isEmpty { LabeledContent("分類號", value: book.classNumber) }
                Link(destination: book.webURL) {
                    Label(book.isEBookOnly ? "開啟電子書頁面" : "在館藏查詢系統開啟", systemImage: "safari")
                }
            }
        }
        .navigationTitle("書目資料")
        .navigationBarTitleDisplayMode(.inline)
        .task { if holdings == nil, !book.isEBookOnly { await load() } }
    }

    private func load() async {
        failed = false
        do {
            holdings = try await LibraryCatalogService.shared.holdings(of: [book.id])[book.id] ?? []
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct LibraryHoldingRow: View {
    let holding: LibraryHolding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(holding.room.isEmpty ? holding.library : holding.room)
                    .font(.headline)
                Spacer()
                Text(holding.status)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(holding.isOnShelf ? .green : .orange)
            }
            if !holding.callNumber.isEmpty {
                Text(holding.callNumber)
                    .font(.title3.monospaced().weight(.semibold))
                    .textSelection(.enabled)
            }
            Text([holding.room.isEmpty ? "" : holding.library,
                  holding.dueDate.isEmpty ? "" : "到期 \(holding.dueDate)"]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
