import SwiftUI

/// 一個要在校方停車網頁開啟的頁面。
struct ParkingWebPage: Identifiable, Hashable {
    let path: String
    let title: String
    var id: String { path }
}

/// 停車位申請：機車、汽車車位、申請期間、費率與須知在 App 內讀；
/// 申請、續約、車籍變更、退租與繳費單交給登入後的校方網頁。
struct ParkingView: View {
    @StateObject private var model: ParkingViewModel
    @State private var webPage: ParkingWebPage?
    private let now: () -> Date

    init(model: (() -> ParkingViewModel)? = nil, now: @escaping () -> Date = Date.init) {
        _model = StateObject(wrappedValue: model?() ?? ParkingViewModel())
        self.now = now
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.large) {
                if let overview = model.overview {
                    Picker("車種", selection: Binding(get: { model.shownKind }, set: { model.selectedKind = $0 })) {
                        ForEach(ParkingKind.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)

                    if let message = model.errorMessage {
                        ParkingBanner(message: message + "，以下是先前讀到的資料。", tone: .warning)
                    }
                    ParkingDashboardView(dashboard: overview.dashboard(model.shownKind), now: now(), open: { webPage = $0 })
                        .id(model.shownKind)
                } else if model.isLoading {
                    ProgressView("正在讀取停車系統")
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else if let message = model.errorMessage {
                    ParkingErrorView(message: message, fromSchool: model.errorIsFromSchool, retry: model.reload)
                }
            }
            .padding(Theme.Spacing.large)
        }
        .background(Theme.Colors.groupedBackground)
        .refreshable { await model.reloadAndWait() }
        .navigationTitle("停車位申請")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if model.isLoading, model.overview != nil {
                ToolbarItem(placement: .topBarTrailing) { ProgressView().accessibilityLabel("正在更新") }
            }
        }
        .navigationDestination(item: $webPage) { page in
            ParkingWebScreen(page: page, entry: { try await model.webEntry(path: page.path) })
        }
        .onChange(of: webPage) { old, new in
            // 在網頁做的事回來就看得到。
            if old != nil, new == nil { model.reload() }
        }
        .onAppear { model.loadIfNeeded() }
    }
}

private struct ParkingErrorView: View {
    let message: String
    let fromSchool: Bool
    let retry: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.medium) {
            Image(systemName: fromSchool ? "parkingsign.circle" : "wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(fromSchool ? "可以到學校停車系統網頁確認，或洽總務處事務組。" : "檢查網路連線後再試一次。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("重試", action: retry)
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xlarge)
    }
}

struct ParkingDashboardView: View {
    let dashboard: ParkingDashboard
    let now: Date
    let open: (ParkingWebPage) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let d = dashboard
        let label = d.kind.label
        VStack(alignment: .leading, spacing: Theme.Spacing.large) {
            ParkingCard {
                if typeSize.isAccessibilitySize {
                    Text("\(label)停車位").font(.headline)
                    ParkingBadge(text: d.status, color: d.statusTone.color)
                } else {
                    HStack(spacing: Theme.Spacing.small) {
                        Image(systemName: d.kind.symbol)
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.accentColor.opacity(0.12)))
                            .accessibilityHidden(true)
                        Text("\(label)停車位").font(.headline)
                        Spacer(minLength: Theme.Spacing.xsmall)
                        ParkingBadge(text: d.status, color: d.statusTone.color)
                    }
                }
                ForEach(d.windows, id: \.self) { ParkingKeyValue(label: $0.label, value: $0.value) }
                if d.limit > 0 {
                    ParkingKeyValue(label: "已申請", value: "\(d.used) / \(d.limit) 個車位")
                }
                if !d.notice.isEmpty {
                    Text(d.notice).font(.footnote).foregroundStyle(.secondary)
                }
                if !d.canApplyNew, !d.reason.isEmpty {
                    ParkingBanner(message: d.reason, tone: .neutral)
                }
                if d.canApplyNew {
                    Button {
                        open(ParkingWebPage(path: d.kind.throughRules(d.kind.application), title: "申請\(label)停車位"))
                    } label: {
                        Label("申請\(label)停車位", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("在學校停車系統填寫，需上傳駕照與行照照片。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
            }

            ParkingSection(title: "我的\(label)車位") {
                if d.vehicles.isEmpty {
                    ParkingCard {
                        Text("目前沒有\(label)車位或審核中的申請。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(d.vehicles, id: \.self) { ParkingVehicleCard(vehicle: $0, now: now, open: open) }
                }
            }

            if !d.history.isEmpty {
                ParkingSection(title: "申請紀錄") {
                    ParkingCard {
                        ForEach(Array(d.history.enumerated()), id: \.offset) { index, record in
                            if index > 0 { Divider() }
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.title.isEmpty ? "申請" : record.title).font(.subheadline)
                                    if !record.period.isEmpty {
                                        Text(record.period).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                                Spacer(minLength: Theme.Spacing.xsmall)
                                Text(record.result).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }

            if !d.rates.isEmpty {
                ParkingSection(title: "停車清潔費") {
                    ParkingCard {
                        ForEach(d.rates, id: \.self) {
                            ParkingKeyValue(label: $0.label, value: "\(ParkingText.money($0.amount)) 元")
                        }
                    }
                }
            }

            if !d.memo.isEmpty {
                ParkingSection(title: "申請須知") {
                    ParkingCard {
                        Text(d.memo)
                            .font(.subheadline)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Button {
                open(ParkingWebPage(path: d.kind.home, title: "\(label)承租"))
            } label: {
                HStack(spacing: Theme.Spacing.small) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("在停車系統網頁管理").font(.body)
                        Text("修改或取消申請、查看完整紀錄").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Theme.Spacing.xsmall)
                    Image(systemName: "arrow.up.forward.square")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(Theme.Spacing.medium)
                .background(RoundedRectangle(cornerRadius: Theme.CornerRadius.large, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct ParkingVehicleCard: View {
    let vehicle: ParkingVehicle
    let now: Date
    let open: (ParkingWebPage) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let v = vehicle
        let left = v.daysLeft(now: now)
        ParkingCard {
            let header = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.xsmall))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            header {
                Text(v.plate.isEmpty ? "（未填車牌）" : v.plate)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                if !typeSize.isAccessibilitySize { Spacer(minLength: Theme.Spacing.xsmall) }
                if !v.statusLabel.isEmpty { ParkingBadge(text: v.statusLabel, color: v.tone.color) }
            }
            let detail = [v.color, v.rentKind, v.rentType].filter { !$0.isEmpty }.joined(separator: " · ")
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            if !v.period.isEmpty {
                ParkingKeyValue(label: "期間", value: left.isEmpty ? v.period : "\(v.period)\n\(left)")
            }
            if let amount = v.amount {
                ParkingKeyValue(label: "金額", value: (["\(ParkingText.money(amount)) 元"] + (v.payment.isEmpty ? [] : [v.payment]))
                    .joined(separator: " · "))
            }
            if !v.paidAt.isEmpty { ParkingKeyValue(label: "繳費日", value: v.paidAt) }
            ForEach(v.changes, id: \.self) { ParkingKeyValue(label: $0.label, value: $0.value) }
            if !v.rejection.isEmpty { ParkingBanner(message: "退件原因：\(v.rejection)", tone: .error) }

            let actions = v.usableActions
            if !actions.isEmpty {
                ParkingActionFlow {
                    ForEach(actions, id: \.path) { action in
                        Button {
                            open(ParkingWebPage(path: action.path, title: "\(v.kind.label)\(action.label)"))
                        } label: {
                            Label(action.label, systemImage: action.symbol).frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            ForEach(v.disabledReasons, id: \.self) { item in
                Text("\(item.label)：\(item.value)").font(.footnote).foregroundStyle(.secondary)
            }
            if let title = v.modifyTitle {
                Button(title) { open(ParkingWebPage(path: v.kind.home, title: "\(v.kind.label)承租")) }
                    .frame(minHeight: 44)
            }
        }
    }
}

/// 按鈕放不下時換行。
private struct ParkingActionFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .init(width: min(size.width, bounds.width), height: size.height))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty, needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? min(size.width, width) : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Small pieces

private struct ParkingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.medium)
            .background(RoundedRectangle(cornerRadius: Theme.CornerRadius.large, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground)))
    }
}

private struct ParkingSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

private struct ParkingKeyValue: View {
    let label: String
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Spacing.small))
        layout {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !typeSize.isAccessibilitySize { Spacer(minLength: Theme.Spacing.xsmall) }
            Text(value)
                .font(.subheadline)
                .monospacedDigit()
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ParkingBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(color.opacity(0.14)))
            .fixedSize()
    }
}

struct ParkingBanner: View {
    enum Tone { case neutral, warning, error }
    let message: String
    let tone: Tone

    var body: some View {
        Label {
            Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: tone == .neutral ? "info.circle" : "exclamationmark.triangle")
        }
        .foregroundStyle(tone == .error ? Color(.systemRed) : tone == .warning ? Color(.systemOrange) : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.small)
        .background(RoundedRectangle(cornerRadius: Theme.CornerRadius.small, style: .continuous)
            .fill(Color(.tertiarySystemFill)))
    }
}

private extension ParkingDashboard.StatusTone {
    var color: Color {
        switch self {
        case .open: Color(.systemGreen)
        case .upcoming: Color(.systemBlue)
        case .closed: Color(.secondaryLabel)
        }
    }
}

private extension ParkingVehicle.Tone {
    var color: Color {
        switch self {
        case .success: Color(.systemGreen)
        case .warning: Color(.systemOrange)
        case .accent: Color(.systemBlue)
        case .error: Color(.systemRed)
        case .neutral: Color(.secondaryLabel)
        }
    }
}

#if DEBUG
/// `-NIUParkingUIFixture [real|space]`（加 `-NIUParkingUIFixtureCar` 先顯示汽車）：離線資料，不連學校系統、不讀 Keychain。
struct ParkingUIFixtureRoot: View {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-NIUParkingUIFixture") }

    private var scenario: String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-NIUParkingUIFixture"), arguments.indices.contains(index + 1) else {
            return "real"
        }
        return arguments[index + 1]
    }

    var body: some View {
        NavigationStack {
            ParkingView(model: {
                let model = ParkingViewModel(
                    service: ParkingFixtureService(raw: scenario == "space" ? ParkingFixtures.withSpaces : ParkingFixtures.real()),
                    currentSession: { "fixture-session" }, currentAccount: { "fixture" })
                if ProcessInfo.processInfo.arguments.contains("-NIUParkingUIFixtureCar") { model.selectedKind = .car }
                return model
            }, now: { ParkingFixtures.referenceDate })
        }
    }
}

@MainActor
private final class ParkingFixtureService: ParkingServing {
    let raw: [String: Any]
    init(raw: [String: Any]) { self.raw = raw }
    func overview(account: String) async throws -> ParkingOverview { ParkingOverview(raw: raw) }
    func webEntry(account: String, path: String) async throws -> URL { throw ParkingError.sessionExpired }
}
#endif
