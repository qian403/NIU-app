import SwiftUI

extension CalendarEventType {
    var tint: Color {
        switch self {
        case .registration: return .blue
        case .exam: return .red
        case .holiday: return .green
        case .important: return .orange
        case .semester: return .purple
        case .activity: return .teal
        case .deadline: return .pink
        case .academic: return .indigo
        }
    }
}

extension View {
    func calendarCard() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// 同一張卡片裡的多筆事項。
struct CalendarEventGroup: View {
    let events: [CalendarEvent]
    /// 需要標示「進行中」的期間。
    var ongoingIDs: Set<String> = []
    let onSelect: (CalendarEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(events) { event in
                if event.id != events.first?.id { Divider().padding(.leading, 32) }
                CalendarEventRow(event: event, isOngoing: ongoingIDs.contains(event.id)) { onSelect(event) }
            }
        }
        .calendarCard()
    }
}

private struct CalendarEventRow: View {
    let event: CalendarEvent
    let isOngoing: Bool
    let onTap: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Capsule()
                    .fill(event.type.tint)
                    .frame(width: 4)
                    .frame(minHeight: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(dateLabel + (dynamicTypeSize.isAccessibilitySize ? "\n" : " · ") + event.type.rawValue
                         + (isOngoing ? " · 進行中" : ""))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看事件詳情與校方原文")
    }

    private var dateLabel: String {
        guard let start = event.start else { return event.dateString }
        let first = CampusCalendarDate.format(start, "M/d (EEEEE)")
        guard event.isMultiDay, let end = event.end else { return first }
        return "\(first) – \(CampusCalendarDate.format(end, "M/d (EEEEE)"))"
    }
}

/// 左側日期、右側當天的事項；沒有日期的是先前開始的期間。
struct CalendarDateSection: View, Equatable {
    let section: AcademicCalendarEventSection
    let isSelected: Bool
    let isToday: Bool
    let onSelect: (CalendarEvent) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 捲動時選取日一直變，只重畫有變的日期。
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.section.date == rhs.section.date && lhs.section.events == rhs.section.events
            && lhs.isSelected == rhs.isSelected && lhs.isToday == rhs.isToday
    }

    var body: some View {
        if let date = section.date {
            let stacked = dynamicTypeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                Group {
                    if stacked {
                        Text(CampusCalendarDate.format(date, "M月d日 EEEE")).font(.headline)
                    } else {
                        dayColumn(date)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(CampusCalendarDate.format(date, "M月d日 EEEE"))
                .accessibilityAddTraits(isSelected ? [.isHeader, .isSelected] : .isHeader)
                CalendarEventGroup(events: section.events, onSelect: onSelect)
            }
        } else {
            CalendarEventGroup(events: section.events, onSelect: onSelect)
        }
    }

    private func dayColumn(_ date: Date) -> some View {
        VStack(spacing: 2) {
            Text(CampusCalendarDate.format(date, "d"))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white : isToday ? Color.accentColor : Color.primary)
                .frame(minWidth: 36, minHeight: 36)
                .background(isSelected ? Color.accentColor : Color.clear, in: Circle())
            Text(CampusCalendarDate.format(date, "EEE"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 40)
        .padding(.top, 6)
    }
}

struct CalendarNoticeRow: View {
    let text: String
    let isLoading: Bool
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label(text, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRetry) {
                Text("重試")
                    .fontWeight(.semibold)
                    .foregroundStyle(.blue)
                    .opacity(isLoading ? 0 : 1)
                    .overlay { if isLoading { ProgressView() } }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityLabel(isLoading ? "正在更新行事曆" : "重試")
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .calendarCard()
    }
}

struct CalendarEventDetailSheet: View {
    let event: CalendarEvent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary
                    if let description = event.description, !description.isEmpty {
                        textCard("說明", text: description)
                    }
                    if let sourceText = event.sourceText, !sourceText.isEmpty {
                        textCard("校方原文", text: sourceText)
                    }
                    if let url = event.sourceURL {
                        Link(destination: url) {
                            HStack(spacing: 12) {
                                Label("校方行事曆 PDF", systemImage: "doc.text")
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.right").accessibilityHidden(true)
                            }
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.blue)
                            .padding(16)
                            .calendarCard()
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("事件詳情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
        }
        .presentationDragIndicator(.visible)
    }

    private var summary: some View {
        HStack(spacing: 12) {
            Capsule().fill(event.type.tint).frame(width: 4)
            VStack(alignment: .leading, spacing: 8) {
                Text(event.displayTitle).font(.title2.bold())
                VStack(alignment: .leading, spacing: 2) {
                    if let start = event.start {
                        Text(CampusCalendarDate.format(start, "yyyy年M月d日 EEEE"))
                        if event.isMultiDay, let end = event.end {
                            Text("至 \(CampusCalendarDate.format(end, "yyyy年M月d日 EEEE"))")
                        }
                    }
                }
                Text(event.type.rawValue).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .calendarCard()
    }

    private func textCard(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .calendarCard()
    }
}

#Preview {
    CalendarEventDetailSheet(event: CalendarEvent(
        id: "preview", title: "第二學期期末考試", description: "請依各課程公告的考試時間應試。",
        startDate: "2027-06-21", endDate: "2027-06-27", type: .exam
    ))
}
