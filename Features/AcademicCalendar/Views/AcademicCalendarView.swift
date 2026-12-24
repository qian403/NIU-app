import SwiftUI

private enum CalendarDisplayMode: String {
    case month
    case events

    var title: String { self == .month ? "月曆" : "清單" }
}

struct AcademicCalendarView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("academicCalendar.displayMode") private var displayMode = CalendarDisplayMode.month
    @StateObject private var viewModel: AcademicCalendarViewModel
    @State private var presentedEvent: CalendarEvent?
    @State private var searchText = ""
    @State private var selectedFilter: CalendarEventType?
    @State private var selectedDay: DaySelection?
    /// 同一天再點一次，或按「今天」時，也要能重新捲動清單。
    @State private var scrollRequest = 0
    @State private var derived = CalendarDerivedData()
    /// 重新載入會先清掉狀態訊息；等結果確定才更新提示，清單不會忽上忽下。
    @State private var notice: String?

    /// 綁定月份，換月後的第一個畫面就不會沿用上個月選的日子。
    private struct DaySelection: Equatable {
        let monthID: String
        let day: Int
    }

    /// 標題列加月曆卡的高度；扣掉後清單不足 220 pt 就改成一起捲動。
    private static let pinnedHeight: CGFloat = 400
    private static let minimumListHeight: CGFloat = 220
    /// 五週與六週的月份共用同一個高度，換月時下方清單不會移動。
    private static let weeksHeight: CGFloat = 270

    init(store: AcademicCalendarStore = .shared) {
        _viewModel = StateObject(wrappedValue: AcademicCalendarViewModel(store: store))
    }

    private var academicYear: Int { Int(viewModel.currentSemester)! }
    private var monthNumber: Int { viewModel.selectedMonth ?? 8 }
    private var monthID: String { "\(academicYear)-\(monthNumber)" }
    private var semester: AcademicCalendarSemester { AcademicCalendarSemester(academicYear: academicYear, month: monthNumber) }
    private var grid: CalendarMonthGrid { derived.grid(academicYear: academicYear, month: monthNumber) }
    private var index: AcademicCalendarIndex { derived.index(viewModel.allEvents, filter: selectedFilter) }
    private var selection: Date {
        grid.month.selectedDate(day: selectedDay.flatMap { $0.monthID == monthID ? $0.day : nil })
    }
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasData: Bool { viewModel.currentCalendar != nil }

    var body: some View {
        Group {
            if query.isEmpty { calendarContent } else { searchContent }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("行事曆")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("今天", action: returnToToday)
                    .accessibilityHint("清除搜尋與分類篩選，回到今天")
                modeButton
                filterMenu
            }
        }
        .searchable(text: $searchText, placement: Self.searchPlacement, prompt: "搜尋此學年度的事件")
        .modifier(CompactSearch())
        .task(id: viewModel.currentSemester) { await viewModel.reload() }
        .task {
            viewModel.handleDateChange()
            while !Task.isCancelled {
                let delay = max(1, CampusCalendarDate.tomorrow(after: Date()).timeIntervalSinceNow)
                do { try await Task.sleep(for: .seconds(delay)) } catch { break }
                guard !Task.isCancelled else { break }
                if !viewModel.handleDateChange() { await viewModel.reload() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { if !viewModel.handleDateChange() { await viewModel.reload() } }
            }
        }
        .onChange(of: monthID) { _, id in
            // 清單帶動換月時，日期已經一起選好。
            if selectedDay?.monthID != id { selectedDay = nil }
        }
        .onChange(of: [viewModel.isLoading ? "loading" : nil, viewModel.statusMessage], initial: true) { _, _ in
            if !viewModel.isLoading { notice = viewModel.statusMessage }
        }
        .onChange(of: viewModel.currentSemester) { _, _ in notice = nil }
        .sheet(item: $presentedEvent) { event in
            CalendarEventDetailSheet(event: event)
        }
        #if DEBUG
        .task { await applyFixtureArguments() }
        #endif
    }

    /// iOS 18 的搜尋列會隨清單捲動收合並推動標題列，所以固定顯示；iOS 26 起由系統放在底部。
    private static var searchPlacement: SearchFieldPlacement {
        if #available(iOS 26.0, *) { return .automatic }
        return .navigationBarDrawer(displayMode: .always)
    }

    // MARK: - Toolbar

    private var modeButton: some View {
        Button {
            displayMode = displayMode == .month ? .events : .month
        } label: {
            Image(systemName: displayMode == .month ? "list.bullet" : "calendar")
                .frame(width: 24)
        }
        .accessibilityLabel("顯示方式")
        .accessibilityValue(displayMode.title)
        .accessibilityHint("切換為\(displayMode == .month ? "清單" : "月曆")")
    }

    private var filterMenu: some View {
        Menu {
            Picker("事件分類", selection: $selectedFilter) {
                Text("全部類別").tag(Optional<CalendarEventType>.none)
                ForEach(CalendarEventType.allCases, id: \.self) { type in
                    Label(type.rawValue, systemImage: type.icon).tag(Optional(type))
                }
            }
        } label: {
            Image(systemName: selectedFilter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .frame(width: 24)
        }
        .tint(selectedFilter == nil ? nil : .blue)
        .accessibilityLabel("篩選分類")
        .accessibilityValue(selectedFilter?.rawValue ?? "全部類別")
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(CampusCalendarDate.format(grid.month.start, "M月"))
                        .font(.largeTitle.bold())
                    Text(CampusCalendarDate.format(grid.month.start, "yyyy"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(CampusCalendarDate.format(grid.month.start, "yyyy年M月"))
                .accessibilityAddTraits(.isHeader)
                yearMenu("\(viewModel.currentSemester) 學年度 \(semester.title)")
            }
            Spacer(minLength: 0)
            monthArrow("chevron.left", label: "上個月", offset: -1)
            monthArrow("chevron.right", label: "下個月", offset: 1)
        }
        .padding(.top, 4)
        .padding(.bottom, 12)
        .modifier(CalendarPageWidth())
    }

    private func yearMenu(_ title: String) -> some View {
        Menu {
            Picker("學年度", selection: Binding(
                get: { academicYear }, set: { viewModel.switchSemester(to: String($0)) }
            )) {
                ForEach(Array(Set(viewModel.availableYears + [academicYear])).sorted(by: >), id: \.self) { year in
                    Text("\(String(year)) 學年度").tag(year)
                }
            }
            Divider()
            // 清單開在今天，不必先捲回最上方才能更新。
            Button("更新行事曆", systemImage: "arrow.clockwise", action: reload)
        } label: {
            HStack(spacing: 4) {
                Text(title).multilineTextAlignment(.leading)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 保留 44 pt 點擊區，但不撐高標題列。
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -10)
        .accessibilityLabel("切換學年度，目前\(title)")
    }

    private func monthArrow(_ symbol: String, label: String, offset: Int) -> some View {
        Button { changeMonth(by: offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Calendar and list

    private var calendarContent: some View {
        GeometryReader { geometry in
            let isPinned = !dynamicTypeSize.isAccessibilitySize
                && geometry.size.height >= Self.pinnedHeight + Self.minimumListHeight
            VStack(spacing: 0) {
                header
                if displayMode == .events {
                    scrollingList { monthAgenda }.id(monthID)
                } else if isPinned {
                    monthCard.modifier(CalendarPageWidth())
                    selectedDayStrip
                    yearList
                } else {
                    // 高度不足時清單只列當月，點日期看月曆正下方的當日事項，不必捲過整個學期。
                    scrollingList(showsCalendar: true) { monthAgenda }
                }
            }
        }
        .ignoresSafeArea(.keyboard)
    }

    private var monthCard: some View {
        let selectedKey = CampusCalendarDate.dayKey(selection)
        let todayKey = CampusCalendarDate.dayKey(Date())
        let index = index
        let weeks = grid.weeks
        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { day in
                    Text(day).frame(maxWidth: .infinity)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(weeks.indices, id: \.self) { week in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            if let day = weeks[week][column] {
                                CalendarDayCell(
                                    day: day, info: hasData ? index.day(day.key) : nil,
                                    continuesBefore: index.periodContinues(from: day.previousKey, to: day.key),
                                    continuesAfter: index.periodContinues(from: day.key, to: day.nextKey),
                                    isSelected: day.key == selectedKey, isToday: day.key == todayKey
                                ) { select(day: day.number) }
                            } else {
                                Color.clear.accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(height: Self.weeksHeight)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(8)
        .calendarCard()
    }

    /// 固定高度的一行，換日期或載入資料時不會推動下方清單。
    private var selectedDayStrip: some View {
        let key = CampusCalendarDate.dayKey(selection)
        let events = index.events(on: key)
        // 清單依開始日排列；較早開始的期間（含當天截止的）要在這裡看得到名稱，截止的排前面。
        let earlier = events.filter { $0.startDate != key }
        let periods = earlier.filter { $0.endDate == key } + earlier.filter { $0.endDate != key }
        return HStack(spacing: 12) {
            Text(CampusCalendarDate.format(selection, "M月d日 EEEE"))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            if let first = periods.first {
                periodMenu(periods, first: first, key: key)
            } else {
                Text(!hasData ? "" : events.isEmpty ? noEventsText : "\(events.count) 個事項")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 44)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .modifier(CalendarPageWidth())
    }

    /// 只露出最要緊的一個期間，其餘收進選單。
    private func periodMenu(_ periods: [CalendarEvent], first: CalendarEvent, key: String) -> some View {
        func status(_ event: CalendarEvent) -> String { event.endDate == key ? "最後一天" : "進行中" }
        let label = HStack(spacing: 6) {
            Capsule().fill(first.type.tint).frame(width: 3, height: 14)
            Text(first.displayTitle).lineLimit(1)
            if first.endDate == key { Text("最後一天").fixedSize() }
            if periods.count > 1 { Text("+\(periods.count - 1)").monospacedDigit().fixedSize() }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
        .contentShape(Rectangle())
        return Group {
            if periods.count == 1 {
                Button { presentedEvent = first } label: { label }
            } else {
                Menu {
                    ForEach(periods) { event in
                        Button { presentedEvent = event } label: {
                            Text(event.displayTitle)
                            Text(status(event))
                        }
                    }
                } label: { label }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(periods.map { "\($0.displayTitle)，\(status($0))" }.joined(separator: "；"))
    }

    @ViewBuilder
    private var yearList: some View {
        let agenda = derived.agenda(index, academicYear: academicYear, filter: selectedFilter)
        if hasData && !agenda.items.isEmpty {
            CalendarYearList(
                agenda: agenda,
                focus: CalendarListFocus(date: selection, request: scrollRequest),
                notice: notice, isLoading: viewModel.isLoading, onRetry: reload,
                onSelect: { presentedEvent = $0 }, onFollow: follow
            ) { syncFooter }
            .id(agenda.id)
            .refreshable { await viewModel.reload(force: true) }
        } else {
            scrollingList { emptyCard("這學年") }
        }
    }

    private var selectedDaySection: some View {
        let key = CampusCalendarDate.dayKey(selection)
        let ongoing = index.ongoing(on: key)
        let ongoingIDs = Set(ongoing.map(\.id))
        let events = index.events(on: key).filter { !ongoingIDs.contains($0.id) } + ongoing
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(CampusCalendarDate.format(selection, "M月d日 EEEE"))
            if events.isEmpty {
                messageCard(noEventsText)
            } else {
                CalendarEventGroup(events: events, ongoingIDs: ongoingIDs) { presentedEvent = $0 }
            }
        }
    }

    @ViewBuilder
    private var monthAgenda: some View {
        let sections = derived.monthSections(index, grid: grid, filter: selectedFilter)
        if sections.isEmpty {
            emptyCard("這個月")
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if displayMode == .month {
                    sectionTitle(CampusCalendarDate.format(grid.month.start, "yyyy年M月"))
                }
                ForEach(sections) { section in
                    if section.date == nil { sectionTitle("跨月期間") }
                    CalendarDateSection(section: section, isSelected: false,
                                        isToday: section.date.map { CampusCalendarDate.calendar.isDateInToday($0) } ?? false) { presentedEvent = $0 }
                }
            }
        }
    }

    /// 會整頁捲動的清單：提示、內容與資料來源都在捲動範圍內。
    private func scrollingList<Content: View>(showsCalendar: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if showsCalendar {
                    monthCard
                    if hasData { selectedDaySection }
                }
                if hasData {
                    if let notice { CalendarNoticeRow(text: notice, isLoading: viewModel.isLoading, onRetry: reload) }
                    content()
                    syncFooter
                } else {
                    unavailableContent
                }
            }
            .padding(.bottom, 24)
            .modifier(CalendarPageWidth())
        }
        .refreshable { await viewModel.reload(force: true) }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Search

    private var searchContent: some View {
        let results = index.events.filter {
            $0.title.localizedStandardContains(query) || $0.displayTitle.localizedStandardContains(query) ||
            ($0.description?.localizedStandardContains(query) ?? false) ||
            ($0.sourceText?.localizedStandardContains(query) ?? false)
        }
        return scrollingList {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("\(viewModel.currentSemester) 學年度 · \(results.count) 個結果")
                if results.isEmpty {
                    emptyCard("這學年")
                } else {
                    CalendarEventGroup(events: results) { presentedEvent = $0 }
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: - States

    private var noEventsText: String { "沒有\(selectedFilter?.rawValue ?? "校曆")事項" }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.title3.bold()).accessibilityAddTraits(.isHeader)
    }

    private func messageCard(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 64)
            .calendarCard()
    }

    private func emptyCard(_ scope: String) -> some View {
        VStack(spacing: 4) {
            Text(query.isEmpty ? scope + noEventsText : "找不到符合的\(selectedFilter?.rawValue ?? "")事件")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if selectedFilter != nil {
                Button { selectedFilter = nil } label: {
                    Text("顯示全部類別")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 64)
        .calendarCard()
    }

    @ViewBuilder
    private var unavailableContent: some View {
        if viewModel.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 64)
                .accessibilityLabel("載入行事曆中")
        } else {
            VStack(spacing: 4) {
                Label(viewModel.isNotPublished ? "此學年度尚未公布" : "暫時無法取得行事曆",
                      systemImage: viewModel.isNotPublished ? "calendar" : "wifi.exclamationmark")
                    .font(.headline)
                if !viewModel.isNotPublished, let message = viewModel.statusMessage {
                    Text(message).font(.subheadline).foregroundStyle(.secondary)
                }
                Button(action: reload) {
                    Text("重試")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .multilineTextAlignment(.center)
            .padding(16)
            .frame(maxWidth: .infinity)
            .calendarCard()
        }
    }

    private var syncFooter: some View {
        Text("\(viewModel.sourceLabel) · 下拉更新")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private func reload() {
        Task { await viewModel.reload(force: true) }
    }

    private func select(day: Int) {
        selectedDay = DaySelection(monthID: monthID, day: day)
        scrollRequest += 1
    }

    /// 使用者捲動清單時，月曆跟到清單最上方的日期；不回頭要求清單捲動。
    private func follow(_ date: Date) {
        let month = CampusCalendarDate.calendar.component(.month, from: date)
        if month != viewModel.selectedMonth { viewModel.selectMonth(month) }
        selectedDay = DaySelection(monthID: "\(academicYear)-\(month)", day: CampusCalendarDate.calendar.component(.day, from: date))
    }

    private func changeMonth(by offset: Int) {
        guard let date = CampusCalendarDate.calendar.date(byAdding: .month, value: offset, to: grid.month.start) else { return }
        viewModel.switchSemester(to: String(CampusCalendarDate.academicYear(at: date)))
        viewModel.selectMonth(CampusCalendarDate.calendar.component(.month, from: date))
        selectedDay = nil
        scrollRequest += 1
    }

    private func returnToToday() {
        let now = Date()
        searchText = ""
        selectedFilter = nil
        viewModel.handleDateChange(now: now)
        viewModel.switchSemester(to: String(CampusCalendarDate.academicYear(at: now)))
        viewModel.selectMonth(CampusCalendarDate.calendar.component(.month, from: now))
        // 當月沒有指定日期時就是今天，跨過午夜也會跟著換日。
        selectedDay = nil
        scrollRequest += 1
    }
}

// MARK: - Derived data

private struct CalendarGridDay {
    let key: String
    let previousKey: String
    let nextKey: String
    let number: Int
    let date: Date
}

private struct CalendarMonthGrid {
    let month: AcademicCalendarMonth
    let weeks: [[CalendarGridDay?]]

    init(academicYear: Int, month number: Int) {
        month = AcademicCalendarMonth(academicYear: academicYear, month: number)
        let calendar = CampusCalendarDate.calendar
        let cells = month.cells.map { date in
            date.map {
                CalendarGridDay(
                    key: CampusCalendarDate.dayKey($0),
                    previousKey: CampusCalendarDate.dayKey(calendar.date(byAdding: .day, value: -1, to: $0)!),
                    nextKey: CampusCalendarDate.dayKey(CampusCalendarDate.tomorrow(after: $0)),
                    number: calendar.component(.day, from: $0), date: $0)
            }
        }
        weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }
}

private struct CalendarAgenda {
    struct Item: Identifiable {
        let id: String
        var title: String?
        var section: AcademicCalendarEventSection?
    }

    /// 學年度或分類不同就是另一份清單，直接從新的位置開始，不從舊位置捲過去。
    let id: String
    let items: [Item]
    private let groups: [AcademicCalendarMonthSection]

    init(id: String, groups: [AcademicCalendarMonthSection]) {
        self.id = id
        self.groups = groups
        items = groups.flatMap { group in
            [Item(id: group.id, title: group.month.map { CampusCalendarDate.format($0.start, "yyyy年M月") } ?? "跨學年期間")]
                + group.sections.map { Item(id: $0.id, section: $0) }
        }
    }

    /// 清單最上方項目代表的日期；標題代表其後第一筆有日期的事項。
    func date(for id: String) -> Date? {
        guard let position = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items[position...].lazy.compactMap { $0.section?.date }.first
    }

    /// 當天或下一筆事項；該月第一筆連同月份標題一起顯示。
    func target(for date: Date) -> String? {
        guard let id = AcademicCalendarSemester.scrollTarget(for: date, in: groups) else { return items.first?.id }
        guard let position = items.firstIndex(where: { $0.id == id }), position > 0,
              items[position - 1].title != nil else { return id }
        return items[position - 1].id
    }
}

/// 只在資料、分類、學年度或月份改變時重算；點日期只改變選取狀態。
private final class CalendarDerivedData {
    private struct IndexKey: Equatable { let events: [CalendarEvent]; let filter: CalendarEventType? }
    private struct AgendaKey: Equatable { let index: AcademicCalendarIndex; let academicYear: Int; let filter: CalendarEventType? }
    private struct SectionsKey: Equatable { let index: AcademicCalendarIndex; let start: Date; let filter: CalendarEventType? }
    private var gridCache: (key: [Int], value: CalendarMonthGrid)?
    private var indexCache: (key: IndexKey, value: AcademicCalendarIndex)?
    private var agendaCache: (key: AgendaKey, value: CalendarAgenda)?
    private var sectionsCache: (key: SectionsKey, value: [AcademicCalendarEventSection])?

    func grid(academicYear: Int, month: Int) -> CalendarMonthGrid {
        Self.cached(&gridCache, [academicYear, month]) { CalendarMonthGrid(academicYear: academicYear, month: month) }
    }

    func index(_ events: [CalendarEvent], filter: CalendarEventType?) -> AcademicCalendarIndex {
        Self.cached(&indexCache, IndexKey(events: events, filter: filter)) {
            AcademicCalendarIndex(events: filter == nil ? events : events.filter { $0.type == filter })
        }
    }

    func agenda(_ index: AcademicCalendarIndex, academicYear: Int, filter: CalendarEventType?) -> CalendarAgenda {
        Self.cached(&agendaCache, AgendaKey(index: index, academicYear: academicYear, filter: filter)) {
            // 整個學年度接成一份，才能一路捲過學期交界；下學期的跨學期期間已列在上學期的開始日。
            let first = AcademicCalendarSemester(academicYear: academicYear, month: 8).monthSections(index.events)
            let second = AcademicCalendarSemester(academicYear: academicYear, month: 2).monthSections(index.events)
            return CalendarAgenda(id: "\(academicYear)-\(filter?.rawValue ?? "")", groups: first + second.filter { $0.month != nil })
        }
    }

    func monthSections(_ index: AcademicCalendarIndex, grid: CalendarMonthGrid, filter: CalendarEventType?) -> [AcademicCalendarEventSection] {
        Self.cached(&sectionsCache, SectionsKey(index: index, start: grid.month.start, filter: filter)) {
            grid.month.eventSections(index.events)
        }
    }

    private static func cached<Key: Equatable, Value>(_ cache: inout (key: Key, value: Value)?, _ key: Key, make: () -> Value) -> Value {
        if let cache, cache.key == key { return cache.value }
        let value = make()
        cache = (key, value)
        return value
    }
}

// MARK: - Subviews

private struct CalendarPageWidth: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
    }
}

/// 彩色圓點是當日事項或期間的起訖日，灰色橫線是進行中的期間。
private struct CalendarDayCell: View {
    let day: CalendarGridDay
    /// nil 表示資料尚未取得。
    let info: AcademicCalendarIndex.Day?
    let continuesBefore: Bool
    let continuesAfter: Bool
    let isSelected: Bool
    let isToday: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 2) {
                Text(String(day.number))
                    .font(.body.weight(isSelected || isToday ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white : isToday ? Color.accentColor : Color.primary)
                    .frame(width: 32, height: 32)
                    .background(isSelected ? Color.accentColor : Color.clear, in: Circle())
                markers
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(CampusCalendarDate.format(day.date, "M月d日 EEEE"))\(isToday ? "，今天" : "")")
        .accessibilityValue(info.map { "\($0.boundaryTypes.count) 個當日事項，\($0.ongoingCount) 個期間進行中" } ?? "事件資料尚未取得")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("顯示這天的事項")
    }

    private var markers: some View {
        let types = (info?.boundaryTypes ?? []).prefix(3)
        return ZStack {
            HStack(spacing: 0) {
                Rectangle().fill(continuesBefore ? Color(.systemGray4) : .clear)
                Rectangle().fill(continuesAfter ? Color(.systemGray4) : .clear)
            }
            .frame(height: 2)
            if !types.isEmpty {
                HStack(spacing: 3) {
                    ForEach(types.indices, id: \.self) { index in
                        Circle().fill(types[index].tint).frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 3)
                .background(Color(.secondarySystemGroupedBackground))
            }
        }
        .frame(height: 6)
    }
}

/// iOS 26 起搜尋收成右下角的一個按鈕，不蓋住事項文字。
private struct CompactSearch: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .searchToolbarBehavior(.minimize)
                .toolbar {
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
        } else {
            content
        }
    }
}

/// 各項目在清單內容中的位置；捲動時只查詢，不觸發畫面更新。
private final class CalendarListTracker {
    var offsets: [String: CGFloat] = [:]
    var isUserScrolling = false
    var lastScroll = Date()

    func topItem(_ items: [CalendarAgenda.Item], in geometry: ScrollGeometry) -> String? {
        let offset = geometry.contentOffset.y + geometry.contentInsets.top
        let height = geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
        let remaining = max(0, geometry.contentSize.height - height - offset)
        // 最後一頁的項目到不了頂端，判斷位置逐漸移到底部，才跟得到最後一筆。
        let line = offset + 24 + max(0, height - remaining)
        return items.last { offsets[$0.id].map { $0 <= line } ?? false }?.id
    }
}

private struct CalendarListFocus: Equatable {
    let date: Date
    let request: Int
}

private struct CalendarYearList<Footer: View>: View {
    let agenda: CalendarAgenda
    let focus: CalendarListFocus
    let notice: String?
    let isLoading: Bool
    let onRetry: () -> Void
    let onSelect: (CalendarEvent) -> Void
    let onFollow: (Date) -> Void
    @ViewBuilder let footer: () -> Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 提示放在開啟時的位置，一打開就看得到，之後不跟著選取的日期移動。
    @State private var noticeAnchor: String?
    @State private var isMovedByUser = false
    @State private var lastRequest = Date.distantPast
    @State private var tracker = CalendarListTracker()

    var body: some View {
        let selectedKey = CampusCalendarDate.dayKey(focus.date)
        let todayKey = CampusCalendarDate.dayKey(Date())
        ScrollViewReader { proxy in
            ScrollView {
                // 一學年約九十筆；LazyVStack 以估計高度捲動，實測會停在錯的日期，所以完整排版。
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(agenda.items) { item in
                        VStack(alignment: .leading, spacing: 16) {
                            if let notice, item.id == noticeAnchor {
                                CalendarNoticeRow(text: notice, isLoading: isLoading, onRetry: onRetry)
                            }
                            if let title = item.title {
                                Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            }
                            if let section = item.section {
                                CalendarDateSection(section: section, isSelected: section.id == selectedKey,
                                                    isToday: section.id == todayKey, onSelect: onSelect)
                                    .equatable()
                            }
                        }
                        .id(item.id)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("calendarList")).minY } action: {
                            tracker.offsets[item.id] = $0
                        }
                    }
                    footer()
                }
                .coordinateSpace(.named("calendarList"))
                .padding(.bottom, 24)
                .modifier(CalendarPageWidth())
            }
            .onScrollGeometryChange(for: String?.self) { tracker.topItem(agenda.items, in: $0) } action: { _, id in
                // 點狀態列回到最上方不會回報捲動階段，所以另外認；自己要求的捲動則不跟隨。
                let returnedToTop = id == agenda.items.first?.id && Date().timeIntervalSince(tracker.lastScroll) > 1
                guard tracker.isUserScrolling || returnedToTop, let date = id.flatMap(agenda.date) else { return }
                onFollow(date)
            }
            .onScrollPhaseChange { _, phase in
                tracker.isUserScrolling = phase == .interacting || phase == .decelerating
                if phase == .interacting {
                    isMovedByUser = true
                    lastRequest = .distantPast
                } else if phase == .idle && Date().timeIntervalSince(lastRequest) < 1 {
                    // 動畫進行中的 scrollTo 會被吃掉；連續點按後停下時，再對齊一次最後選的日期。
                    withAnimation(reduceMotion ? nil : .smooth) { scroll(proxy) }
                }
            }
            .onAppear {
                // 從搜尋或詳情返回時保留原位置。
                guard noticeAnchor == nil else { return }
                noticeAnchor = agenda.target(for: focus.date)
                scroll(proxy)
            }
            .onChange(of: focus.request) { _, _ in
                lastRequest = Date()
                withAnimation(reduceMotion ? nil : .smooth) { scroll(proxy) }
            }
            // 更新後的資料可能增減事項；使用者還沒捲動過才重新對齊。
            .onChange(of: agenda.items.map(\.id)) { _, ids in
                if !isMovedByUser || noticeAnchor.map(ids.contains) != true { noticeAnchor = agenda.target(for: focus.date) }
                if !isMovedByUser { scroll(proxy) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let target = agenda.target(for: focus.date) else { return }
        tracker.lastScroll = Date()
        proxy.scrollTo(target, anchor: .top)
    }
}

#Preview {
    NavigationStack { AcademicCalendarView() }
}

#if DEBUG
/// 啟動參數：`-NIUCalendarUIFixture`，只讀 App 內附的校曆，不連網也不寫入共用快取。
/// 可再加上（資料載入後依序套用，走的是與點按相同的動作）：
/// `-NIUCalendarOnline YES` 模擬更新成功、`-NIUCalendarYear 113`、`-NIUCalendarMonthsForward 1`、`-NIUCalendarMonthsBack 4`、`-NIUCalendarDay 28`（前面可加 `-NIUCalendarTaps 1,9` 快速連點）、
/// `-NIUCalendarFilter exam`、`-NIUCalendarSearch 期中`、`-NIUCalendarEvent <事件 ID>`、`-NIUCalendarToday YES`、`-NIUCalendarLandscape YES`。
/// 顯示方式可用 `-academicCalendar.displayMode events`。
struct AcademicCalendarUIFixtureRoot: View {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("-NIUCalendarUIFixture") }
    private static let store = AcademicCalendarStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("calendar-fixture-\(UUID().uuidString)"),
        fetch: { url in
            guard UserDefaults.standard.bool(forKey: "NIUCalendarOnline"),
                  let bundled = Bundle.main.resourceURL?.appendingPathComponent("AcademicCalendar") else {
                throw URLError(.notConnectedToInternet)
            }
            let path = url.absoluteString.replacingOccurrences(of: AcademicCalendarStore.baseURL.absoluteString, with: "")
            return try Data(contentsOf: bundled.appendingPathComponent(path))
        })

    /// 與首頁相同，從上一頁推入，才看得到返回鍵與工具列的實際配置。
    @State private var path = [0]

    var body: some View {
        NavigationStack(path: $path) {
            Color(.systemGroupedBackground)
                .navigationDestination(for: Int.self) { _ in AcademicCalendarView(store: Self.store) }
        }
    }
}

private extension AcademicCalendarView {
    func applyFixtureArguments() async {
        guard AcademicCalendarUIFixtureRoot.requested else { return }
        let defaults = UserDefaults.standard
        func pause() async { try? await Task.sleep(for: .seconds(1)) }
        if defaults.bool(forKey: "NIUCalendarLandscape") {
            (UIApplication.shared.connectedScenes.first as? UIWindowScene)?
                .requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        await pause()
        if let year = defaults.string(forKey: "NIUCalendarYear") {
            viewModel.switchSemester(to: year)
            await pause()
        }
        let offset = defaults.integer(forKey: "NIUCalendarMonthsForward") - defaults.integer(forKey: "NIUCalendarMonthsBack")
        for _ in 0..<abs(offset) {
            changeMonth(by: offset.signum())
            try? await Task.sleep(for: .milliseconds(150))
        }
        if let filter = defaults.string(forKey: "NIUCalendarFilter") {
            selectedFilter = CalendarEventType.allCases.first { "\($0)" == filter }
        }
        let day = defaults.integer(forKey: "NIUCalendarDay")
        if day > 0 {
            await pause()
            // 先快速點過其他日期，確認清單停在最後選的那天。
            for other in (defaults.string(forKey: "NIUCalendarTaps") ?? "").split(separator: ",").compactMap({ Int($0) }) {
                select(day: other)
                try? await Task.sleep(for: .milliseconds(150))
            }
            select(day: day)
        }
        if let text = defaults.string(forKey: "NIUCalendarSearch") { searchText = text }
        if let id = defaults.string(forKey: "NIUCalendarEvent") {
            presentedEvent = viewModel.allEvents.first { $0.id == id }
        }
        if defaults.bool(forKey: "NIUCalendarToday") {
            await pause()
            returnToToday()
        }
    }
}
#endif
