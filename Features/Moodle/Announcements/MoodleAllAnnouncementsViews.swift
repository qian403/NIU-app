import SwiftUI

/// The row on M 園區 that leads to every course's announcements.
struct MoodleAnnouncementsEntry: View {
    @ObservedObject var model: MoodleAllAnnouncementsViewModel
    let postsRepository: (any MoodleDiscussionPostsRepositoryProtocol)?

    var body: some View {
        let unread = model.unreadCount
        NavigationLink {
            MoodleAllAnnouncementsView(model: model, postsRepository: postsRepository)
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                Image(systemName: "megaphone")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("所有課程公告").font(.headline).foregroundStyle(.primary)
                    Text(status(unread: unread))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Spacing.small)
                if unread > 0 {
                    Text("\(unread)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.accentColor, in: Capsule())
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(Theme.Spacing.medium)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("所有課程公告")
        .accessibilityValue(status(unread: unread))
    }

    private func status(unread: Int) -> String {
        switch model.state {
        case .loading: "正在讀取各課程公告…"
        case .failed: "載入失敗，點進去重試"
        case .empty: "還沒有公告"
        case .loaded: unread > 0 ? "\(unread) 則未讀" : "沒有未讀公告"
        }
    }
}

/// Every course's announcements in one list, newest first.
struct MoodleAllAnnouncementsView: View {
    @ObservedObject var model: MoodleAllAnnouncementsViewModel
    let postsRepository: (any MoodleDiscussionPostsRepositoryProtocol)?
    @State private var unreadOnly = false
    @State private var courseID: Int?
    @State private var retry = 0

    var body: some View {
        let unread = model.unreadCount
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.medium) {
                Picker("顯示", selection: $unreadOnly) {
                    Text("全部").tag(false)
                    Text("未讀（\(unread)）").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                coursePicker
                if let message = model.refreshError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if model.failedCourseCount > 0, case .loaded = model.state {
                    Label("有 \(model.failedCourseCount) 門課的公告沒有讀到，下拉可重試",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                content
            }
            .padding(Theme.Spacing.medium)
        }
        .background(Theme.Colors.groupedBackground.ignoresSafeArea())
        .navigationTitle("所有課程公告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if unread > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("全部標為已讀") { model.markAllRead() }
                        .accessibilityHint("只記在這支手機，不會改到 M 園區")
                }
            }
        }
        .refreshable { await model.reload() }
        .task(id: retry) { if retry > 0 { await model.reload() } }
        .onChange(of: model.coursesWithPosts.map(\.id)) { _, ids in
            if let courseID, !ids.contains(courseID) { self.courseID = nil }
        }
    }

    @ViewBuilder
    private var coursePicker: some View {
        let courses = model.coursesWithPosts
        if courses.count > 1 {
            Menu {
                Picker("課程", selection: $courseID) {
                    Text("所有課程").tag(Int?.none)
                    ForEach(courses, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
            } label: {
                HStack(spacing: Theme.Spacing.xsmall) {
                    Text(courses.first { $0.id == courseID }?.name ?? "所有課程").lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("課程")
            .accessibilityValue(courses.first { $0.id == courseID }?.name ?? "所有課程")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView("正在讀取各課程公告…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.xxlarge)
        case .failed(let message):
            ContentUnavailableView {
                Label("公告載入失敗", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重試") { retry += 1 }.frame(minWidth: 44, minHeight: 44)
            }
        case .empty:
            ContentUnavailableView("還沒有公告", systemImage: "megaphone",
                                   description: Text("老師發布的消息會出現在這裡。"))
        case .loaded:
            let shown = model.items.filter {
                (courseID == nil || $0.courseID == courseID) && (!unreadOnly || model.isUnread($0))
            }
            if shown.isEmpty {
                ContentUnavailableView(unreadOnly ? "沒有未讀公告" : "這門課還沒有公告",
                                       systemImage: unreadOnly ? "checkmark.circle" : "megaphone",
                                       description: Text(unreadOnly ? "新的公告會標成未讀。" : "老師發布的消息會出現在這裡。"))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.leading, Theme.Spacing.medium) }
                        NavigationLink {
                            MoodleForumView(discussion: item.discussion, repository: postsRepository)
                                .onAppear { model.markOpened(item) }
                        } label: {
                            MoodleAnnouncementRow(item: item, unread: model.isUnread(item))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: Theme.CornerRadius.large))
            }
        }
    }
}

struct MoodleAnnouncementRow: View {
    let item: MoodleCourseAnnouncement
    let unread: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let large = dynamicTypeSize.isAccessibilitySize
        HStack(alignment: .top, spacing: Theme.Spacing.small) {
            Circle()
                .fill(unread ? Color.accentColor : .clear)
                .frame(width: 8, height: 8)
                .padding(.top, 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if unread && large { unreadBadge }
                Text(item.title)
                    .font(.headline.weight(unread ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(large ? 4 : 2)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(large ? 4 : 2)
                if !item.excerpt.isEmpty {
                    Text(item.excerpt)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if unread && !large { unreadBadge }
        }
        .padding(Theme.Spacing.medium)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(([unread ? "未讀" : nil, item.title, subtitle] as [String?]).compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("開啟公告")
    }

    private var unreadBadge: some View {
        Text("未讀")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .fixedSize()
    }

    private var subtitle: String {
        var parts = [item.courseName]
        if item.seconds > 0 { parts.append(MoodlePresentation.relativeTime(item.date)) }
        if !item.author.isEmpty { parts.append(item.author) }
        return parts.joined(separator: " · ")
    }
}
