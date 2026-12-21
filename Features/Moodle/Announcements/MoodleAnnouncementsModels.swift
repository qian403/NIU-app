import Foundation

/// One announcement in the list across every course.
struct MoodleCourseAnnouncement: Identifiable {
    let discussion: MoodleDiscussion
    let courseID: Int
    let courseName: String
    /// Whether Moodle tracks reads in the forum, so `numunread` can be trusted.
    let tracked: Bool

    /// The discussion, not its first post, so a course's two forums cannot collide.
    var id: Int { discussion.discussionID }
    /// The discussion's first post: the one Moodle marks read when it is opened.
    var postID: Int { discussion.id }
    var title: String {
        let subject = MoodleSearch.plainText(discussion.subject)
        return subject.isEmpty ? MoodleSearch.plainText(discussion.name) : subject
    }
    var author: String { MoodleSearch.plainText(discussion.userfullname) }
    var excerpt: String { MoodleSearch.plainText(discussion.message) }
    var seconds: Int { discussion.timemodified > 0 ? discussion.timemodified : discussion.created }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    /// Moodle's own unread count, only where it tracks the forum.
    var moodleUnread: Int? { tracked ? discussion.numunread : nil }
}

enum MoodleAnnouncementRules {
    /// A new student is not greeted by a whole semester of unread posts.
    static let firstUseWindow: TimeInterval = 14 * 86400

    /// Newest first; ties keep a stable order.
    static func sorted(_ items: [MoodleCourseAnnouncement]) -> [MoodleCourseAnnouncement] {
        items.sorted { $0.seconds == $1.seconds ? $0.id > $1.id : $0.seconds > $1.seconds }
    }

    /// Opened on this phone wins; otherwise Moodle's count where it tracks the forum,
    /// otherwise anything since first use.
    static func isUnread(_ item: MoodleCourseAnnouncement, read: Set<Int>, since: Int) -> Bool {
        if read.contains(item.id) { return false }
        if let unread = item.moodleUnread { return unread > 0 }
        return item.seconds > since
    }

    /// Only posts Moodle still counts as unread are worth sending.
    static func needsMoodleMark(_ item: MoodleCourseAnnouncement) -> Bool {
        (item.moodleUnread ?? 0) > 0
    }
}

/// Which announcements were opened on this phone. Holds only discussion IDs and
/// a timestamp; cleared when the Moodle session ends.
@MainActor
final class MoodleAnnouncementReadStore {
    static let readKey = "moodle.announcements.read"
    static let sinceKey = "moodle.announcements.since"
    private static let limit = 1000
    private let defaults: UserDefaults
    private var order: [Int]
    private(set) var read: Set<Int>
    let since: Int

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        if let stored = defaults.object(forKey: Self.sinceKey) as? Int {
            since = stored
        } else {
            since = Int(now.addingTimeInterval(-MoodleAnnouncementRules.firstUseWindow).timeIntervalSince1970)
            defaults.set(since, forKey: Self.sinceKey)
        }
        order = (defaults.array(forKey: Self.readKey) as? [Int]) ?? []
        read = Set(order)
    }

    func isUnread(_ item: MoodleCourseAnnouncement) -> Bool {
        MoodleAnnouncementRules.isUnread(item, read: read, since: since)
    }

    func mark(_ items: [MoodleCourseAnnouncement]) {
        for item in items where read.insert(item.id).inserted { order.append(item.id) }
        if order.count > Self.limit {
            order.removeFirst(order.count - Self.limit)
            read = Set(order)
        }
        defaults.set(order, forKey: Self.readKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: readKey)
        defaults.removeObject(forKey: sinceKey)
    }
}
