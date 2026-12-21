import SwiftUI

/// 選課試排：查下學期的課、排在週課表上並標出衝堂。試排只存在這台裝置，用連結或 QR Code 分享。
struct CoursePlannerView: View {
    @StateObject private var model: CoursePlannerViewModel
    @ObservedObject private var inbox = CoursePlannerInbox.shared
    @State private var isConfirmingClear = false

    init(model: CoursePlannerViewModel? = nil) {
        _model = StateObject(wrappedValue: model ?? CoursePlannerViewModel())
    }

    var body: some View {
        content
            .background(Theme.Colors.groupedBackground)
            .navigationTitle("選課試排")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task { model.start() }
            .onChange(of: inbox.pending?.id, initial: true) { _, id in
                guard id != nil, let share = inbox.take() else { return }
                model.receive(share)
            }
            .sheet(item: $model.detail) { course in
                if let catalog = model.catalog {
                    CoursePlannerDetailSheet(course: course, catalog: catalog, isPlanned: model.isPlanned(course),
                                             clashes: model.clashes(of: course)) {
                        model.toggleFromDetail(course)
                    }
                }
            }
            .sheet(isPresented: $model.isSharing) {
                if let url = model.shareURL, let catalog = model.catalog {
                    CoursePlannerShareSheet(url: url, termLabel: catalog.termLabel, count: model.plan.count)
                }
            }
            .sheet(isPresented: $model.isScanning) {
                CoursePlannerScanView(onShare: model.receiveScanned)
            }
            .alert(importTitle, isPresented: importBinding, presenting: model.importCandidate) { candidate in
                if !model.plan.isEmpty {
                    Button("加進我的試排") { model.confirmImport(candidate, mode: .merge) }
                }
                Button(model.plan.isEmpty ? "匯入" : "取代我的試排") { model.confirmImport(candidate, mode: .replace) }
                Button("取消", role: .cancel) { model.importCandidate = nil }
            } message: { candidate in
                Text(model.importSummary(candidate))
            }
            .alert("選課試排", isPresented: messageBinding, presenting: model.message) { _ in
                Button("好") { model.message = nil }
            } message: { message in
                Text(message)
            }
            .confirmationDialog("清空試排？", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { model.clearPlan() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("會移除試排裡的 \(model.plan.count) 門課。")
            }
            .safeAreaInset(edge: .bottom) {
                if let undo = model.undo {
                    CoursePlannerUndoToast(undo: undo, onUndo: model.undoLast) { model.dismissUndo(undo.id) }
                        .padding(.horizontal, Theme.Spacing.medium)
                        .padding(.bottom, Theme.Spacing.xsmall)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Theme.Animation.fast, value: model.undo)
    }

    private var importTitle: String {
        "匯入 \(model.importCandidate?.known.count ?? 0) 門課？"
    }

    private var importBinding: Binding<Bool> {
        Binding(get: { model.importCandidate != nil }, set: { if !$0 { model.importCandidate = nil } })
    }

    private var messageBinding: Binding<Bool> {
        Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.catalog != nil {
                Button {
                    model.isScanning = true
                } label: {
                    Label("掃描匯入", systemImage: "qrcode.viewfinder")
                }
                if !model.plan.isEmpty {
                    Button(action: model.beginSharing) {
                        Label("分享試排", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let catalog = model.catalog {
            loaded(catalog)
        } else if case let .failed(reason) = model.status {
            ContentUnavailableView {
                Label("暫時無法讀取課程資料", systemImage: reason == .offline ? "wifi.slash" : "exclamationmark.triangle")
            } description: {
                Text(reason.message + "\n連上網路後再試一次；第一次使用需要先下載課程資料。")
            } actions: {
                Button {
                    model.load()
                } label: {
                    Text("重試").frame(minWidth: 88, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ProgressView("正在讀取下學期課程")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loaded(_ catalog: CourseCatalog) -> some View {
        List {
            Section {
                Picker("顯示", selection: $model.tab) {
                    Text(model.plan.isEmpty ? "我的試排" : "我的試排 \(model.plan.count)").tag(CoursePlannerViewModel.Tab.plan)
                    Text("找課").tag(CoursePlannerViewModel.Tab.search)
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            .listSectionSpacing(Theme.Spacing.small)

            if case let .stale(reason) = model.status {
                Section {
                    CoursePlannerStaleBanner(reason: reason, savedAt: model.snapshot?.savedAt, retry: model.load)
                }
            }

            switch model.tab {
            case .plan:
                planSections(catalog)
            case .search:
                searchSections(catalog)
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await model.refreshAndWait() }
    }

    // MARK: 我的試排

    @ViewBuilder
    private func planSections(_ catalog: CourseCatalog) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxsmall) {
                Text(catalog.termLabel).font(.headline)
                Text(model.planned.isEmpty ? "從「找課」把想修的課加進來，會排在下面的週課表上。"
                     : CoursePlannerMath.summary(model.planned))
                    .font(.subheadline)
                    .foregroundStyle(model.clashingIDs.isEmpty ? Theme.Colors.label : Theme.Colors.error)
                CoursePlannerDataLine(catalog: catalog, status: model.status)
            }
            .padding(.vertical, Theme.Spacing.xxsmall)
            if model.planned.isEmpty {
                Button {
                    model.tab = .search
                } label: {
                    Label("去找課", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                Text("同學分享的試排，可以用右上角的掃描匯入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            CoursePlannerWeekView(catalog: catalog, plan: model.planned, onOpen: { model.detail = $0 })
                .listRowInsets(EdgeInsets(top: Theme.Spacing.xsmall, leading: Theme.Spacing.xsmall,
                                          bottom: Theme.Spacing.xsmall, trailing: Theme.Spacing.xsmall))
        } header: {
            Text("週課表")
        } footer: {
            if !model.clashingIDs.isEmpty {
                Text("紅框是衝堂的時段，點一下可以看是哪幾門課。")
            }
        }

        if !model.planned.isEmpty {
            Section {
                ForEach(model.planned) { course in
                    CoursePlannerRow(course: course, periods: catalog.periods, showsKind: false,
                                     isClashing: model.clashingIDs.contains(course.id), isPlanned: true,
                                     onOpen: { model.detail = course }, onToggle: { model.toggle(course) })
                }
            } header: {
                HStack {
                    Text("試排的課")
                    Spacer()
                    Button("清空") { isConfirmingClear = true }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .textCase(nil)
                }
            }
        }
    }

    // MARK: 找課

    @ViewBuilder
    private func searchSections(_ catalog: CourseCatalog) -> some View {
        Section {
            HStack(spacing: Theme.Spacing.xsmall) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("課名、老師、系所或班級", text: $model.query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(model.commitSearch)
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                        model.commitSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜尋")
                }
            }
            .frame(minHeight: 44)
            CoursePlannerFilterBar(filter: $model.filter)
                .listRowInsets(EdgeInsets(top: Theme.Spacing.xxsmall, leading: 0, bottom: Theme.Spacing.xxsmall, trailing: 0))
        }

        if model.results.isEmpty {
            Section {
                ContentUnavailableView("找不到符合的課", systemImage: "magnifyingglass",
                                       description: Text(model.filter.freeOnly && !model.planned.isEmpty
                                                         ? "已排除和試排衝堂的課。換個關鍵字或篩選條件試試。"
                                                         : "換個關鍵字或篩選條件試試。"))
            }
        } else {
            Section {
                ForEach(model.visibleResults) { course in
                    CoursePlannerRow(course: course, periods: catalog.periods, showsKind: true,
                                     isClashing: false, isPlanned: model.isPlanned(course),
                                     onOpen: { model.detail = course }, onToggle: { model.toggle(course) })
                        .onAppear { model.resultAppeared(course) }
                }
            } header: {
                HStack {
                    Text("\(model.results.count) 門課")
                    Spacer()
                    if model.hasMoreResults { Text("往下滑載入更多").textCase(nil) }
                }
            } footer: {
                CoursePlannerDataLine(catalog: catalog, status: model.status)
            }
        }
    }
}

// MARK: - 元件

/// 資料更新時間與狀態，固定佔一行，重新整理時不會讓上面的控制項位移。
private struct CoursePlannerDataLine: View {
    let catalog: CourseCatalog
    let status: CoursePlannerViewModel.Status

    var body: some View {
        HStack(spacing: Theme.Spacing.xxsmall) {
            if status == .refreshing || status == .loading {
                ProgressView().controlSize(.mini)
                Text("正在檢查更新…")
            } else if let date = catalog.generatedAt {
                Text("課程資料更新於 \(CoursePlannerRules.shortDateTime(date))")
            } else {
                Text("課程資料更新時間不明")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

private struct CoursePlannerStaleBanner: View {
    let reason: CoursePlannerDataError
    let savedAt: Date?
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xsmall) {
            Label {
                Text(reason.message + "顯示上次下載的課程資料"
                     + (savedAt.map { "（下載於 \(CoursePlannerRules.shortDateTime($0))）" } ?? "") + "。")
            } icon: {
                Image(systemName: reason == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Colors.warning)
            }
            .font(.subheadline)
            Button("重新下載", action: retry)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }
}

private struct CoursePlannerFilterBar: View {
    @Binding var filter: CoursePlannerFilter

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxsmall) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.xsmall) {
                    ForEach(CoursePlannerFilter.kinds, id: \.self) { kind in
                        chip(kind ?? "全部", selected: filter.kind == kind) { filter.kind = kind }
                    }
                    chip("不衝堂", selected: filter.freeOnly, systemImage: filter.freeOnly ? "checkmark" : nil) {
                        filter.freeOnly.toggle()
                    }
                    .accessibilityHint("只列出和試排時間不重疊的課")
                }
                .padding(.horizontal, Theme.Spacing.medium)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.xsmall) {
                    ForEach(1...6, id: \.self) { day in
                        chip("週\(CoursePlannerRules.days[day - 1])", selected: filter.day == day) {
                            filter.day = filter.day == day ? nil : day
                        }
                        .accessibilityLabel("星期\(CoursePlannerRules.days[day - 1])")
                    }
                }
                .padding(.horizontal, Theme.Spacing.medium)
            }
        }
    }

    private func chip(_ title: String, selected: Bool, systemImage: String? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.caption.weight(.bold)) }
                Text(title)
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .padding(.horizontal, Theme.Spacing.small)
            .frame(minHeight: 44)
            .foregroundStyle(selected ? Color.white : Theme.Colors.label)
            .background(selected ? Color.accentColor : Theme.Colors.tertiaryFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CoursePlannerRow: View {
    let course: PlannerCourse
    let periods: [CoursePeriod]
    let showsKind: Bool
    let isClashing: Bool
    let isPlanned: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void

    private var subtitle: String {
        [course.teacher, course.timeText(periods), course.creditsText ?? "", showsKind ? course.kindLabel : ""]
            .filter { !$0.isEmpty }.joined(separator: "・")
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.xsmall) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(course.name).font(.body).foregroundStyle(Theme.Colors.label)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看課程詳細")

            if isClashing {
                Label("衝堂", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Colors.error)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.Colors.error.opacity(0.12), in: Capsule())
            }
            Button(action: onToggle) {
                Image(systemName: isPlanned ? (showsKind ? "checkmark.circle.fill" : "minus.circle") : "plus.circle")
                    .font(.title2)
                    .foregroundStyle(isPlanned && showsKind ? Color.accentColor : (isPlanned ? Theme.Colors.secondaryLabel : Color.accentColor))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isPlanned ? "移出試排" : "加入試排")
            .accessibilityValue(course.name)
        }
    }
}

/// 週課表：星期在上、節次在左，衝堂用紅框與文字標示。
struct CoursePlannerWeekView: View {
    let catalog: CourseCatalog
    let plan: [PlannerCourse]
    let onOpen: (PlannerCourse) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var rowHeight: CGFloat = 52
    @ScaledMetric(relativeTo: .caption2) private var labelWidth: CGFloat = 24

    var body: some View {
        let periods = catalog.shownPeriods(for: plan)
        let days = plan.contains { $0.slots.contains { $0.day > 5 } } ? Array(1...7) : Array(1...5)
        let at = Dictionary(grouping: plan.flatMap { course in course.times.map { ($0, course) } }, by: \.0)
            .mapValues { $0.map(\.1) }
        let minColumn: CGFloat = dynamicTypeSize.isAccessibilitySize ? 84 : 0
        let grid = Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            GridRow {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(days, id: \.self) { day in
                    Text(CoursePlannerRules.days[day - 1])
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 24)
                        .frame(maxWidth: minColumn > 0 ? minColumn : .infinity)
                        .frame(width: minColumn > 0 ? minColumn : nil)
                        .accessibilityLabel("星期\(CoursePlannerRules.days[day - 1])")
                }
            }
            ForEach(periods, id: \.id) { period in
                GridRow {
                    Text(period.short)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: labelWidth)
                        .accessibilityLabel(period.label)
                    ForEach(days, id: \.self) { day in
                        cell(day: day, period: period, courses: at[CourseTime(day: day, period: period.id)] ?? [])
                            .frame(maxWidth: minColumn > 0 ? minColumn : .infinity)
                            .frame(width: minColumn > 0 ? minColumn : nil)
                            .frame(minHeight: rowHeight, maxHeight: rowHeight)
                    }
                }
            }
        }
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView(.horizontal) { grid }
        } else {
            grid
        }
    }

    @ViewBuilder
    private func cell(day: Int, period: CoursePeriod, courses: [PlannerCourse]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let course = courses.first {
            let clash = courses.count > 1
            let tint = Self.tint(for: course.name)
            Button { onOpen(course) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    if clash {
                        Label("衝堂 \(courses.count)", systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.titleOnly)
                            .font(.caption2.weight(.bold))
                    } else {
                        Text(course.name).font(.caption2.weight(.medium))
                    }
                }
                .lineLimit(3)
                .minimumScaleFactor(0.8)
                .foregroundStyle(clash ? Theme.Colors.error : tint)
                .padding(3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(clash ? Theme.Colors.error.opacity(0.14) : tint.opacity(0.16), in: shape)
                .overlay { if clash { shape.strokeBorder(Theme.Colors.error, lineWidth: 1.5) } }
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("星期\(CoursePlannerRules.days[day - 1])\(period.label)，\(courses.map(\.name).joined(separator: "、"))\(clash ? "，衝堂" : "")")
            .accessibilityHint("查看課程詳細")
        } else {
            shape.fill(Theme.Colors.quaternaryFill)
                .accessibilityHidden(true)
        }
    }

    /// 依課名固定配色；深色與淺色模式都用系統色，文字對比交給語意色。
    static func tint(for name: String) -> Color {
        let palette: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo, .green, .brown, .cyan, .mint]
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return palette[Int(hash % UInt32(palette.count))]
    }
}

private struct CoursePlannerUndoToast: View {
    let undo: CoursePlannerViewModel.Undo
    let onUndo: () -> Void
    let onTimeout: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Text(undo.message)
                .font(.subheadline)
                .foregroundStyle(Theme.Colors.label)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("復原", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.xxsmall)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "復原", onUndo)
        .task(id: undo.id) {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            onTimeout()
        }
    }
}

// MARK: - 課程詳細

private struct CoursePlannerDetailSheet: View {
    let course: PlannerCourse
    let catalog: CourseCatalog
    let isPlanned: Bool
    let clashes: [PlannerCourse]
    let onToggle: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxsmall) {
                        Text(course.name).font(.title3.weight(.semibold))
                        if !course.english.isEmpty {
                            Text(course.english).font(.subheadline).foregroundStyle(.secondary)
                        }
                        badges.padding(.top, Theme.Spacing.xxsmall)
                    }
                    if !clashes.isEmpty {
                        Label("和試排裡的\(clashes.map { "「\($0.name)」" }.joined(separator: "、"))衝堂",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Theme.Colors.error)
                    }
                }
                Section {
                    row("老師", course.teacher)
                    row("合授", course.coTeachers)
                    row("時間", course.timeText(catalog.periods))
                    row("教室", course.rooms.joined(separator: "、"))
                    row("課號", course.code)
                    row("開課系所", course.department)
                    row("開課班級", course.classes.joined(separator: "、"))
                    if let limit = course.limit {
                        row("人數", course.enrolled.map { "\($0) / \(limit) 人（資料更新時）" } ?? "上限 \(limit) 人")
                    }
                    row("備註", course.remark)
                    row("先修科目", course.prerequisite)
                }
                if !course.objective.isEmpty {
                    Section("教學目標") {
                        Text(course.objective).font(.body)
                    }
                }
                Section {
                    Button(action: onToggle) {
                        Label(isPlanned ? "移出試排" : "加入試排", systemImage: isPlanned ? "minus" : "plus")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isPlanned ? Theme.Colors.error : Color.accentColor)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    if let url = CoursePlannerSyllabus.url(for: course.id) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("查看完整課程大綱", systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("課程詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
        .presentationDetents([.large, .medium])
    }

    private var badges: some View {
        HStack(spacing: Theme.Spacing.xxsmall) {
            if !course.kindLabel.isEmpty { badge(course.kindLabel, prominent: course.kindLabel != "選修") }
            if let credits = course.creditsText { badge(credits) }
            if course.englishTaught { badge("全英語") }
            if course.distance { badge("遠距") }
        }
    }

    private func badge(_ text: String, prominent: Bool = false) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(prominent ? Color.accentColor : Theme.Colors.secondaryLabel)
            .background(prominent ? Theme.Colors.accentSoft : Theme.Colors.tertiaryFill, in: Capsule())
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            LabeledContent(label) {
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
        }
    }
}

// MARK: - 分享

private struct CoursePlannerShareSheet: View {
    let url: URL
    let termLabel: String
    let count: Int
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.medium) {
                    Text("同學用 NIU-Life 掃描，就能匯入這 \(count) 門課。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Group {
                        if let image {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .padding(Theme.Spacing.small)
                                .background(.white, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium, style: .continuous))
                                .accessibilityLabel("試排 QR Code，\(count) 門課")
                        } else {
                            Label("無法產生 QR Code，請改用傳送連結。", systemImage: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(minHeight: 200)
                        }
                    }
                    .frame(maxWidth: 260)
                    ShareLink(item: url, subject: Text("選課試排"), message: Text("我的\(termLabel)試排")) {
                        Label("傳送連結", systemImage: "square.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: 360)
                    Text("試排只包含學期與課程代碼，不含你的帳號或姓名。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(Theme.Spacing.medium)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.Colors.groupedBackground)
            .navigationTitle("分享試排")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .task(id: url) { image = ScheduleExchangeViewModel.qrImage(url.absoluteString) }
    }
}
