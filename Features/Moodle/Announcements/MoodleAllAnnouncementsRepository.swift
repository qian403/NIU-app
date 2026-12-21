import Foundation

@MainActor
protocol MoodleForumReadStateAPIClientProtocol: MoodleForumAPIClientProtocol {
    /// Marks posts of one discussion read on M 園區, as opening them on the website does.
    func markPostsRead(discussionId: Int, postIds: [Int]) async throws
}

extension MoodleService: MoodleForumReadStateAPIClientProtocol {}

struct MoodleAnnouncementsDigest {
    let items: [MoodleCourseAnnouncement]
    /// Courses whose announcements could not be read; the rest still show.
    let failedCourseIDs: [Int]
}

@MainActor
protocol MoodleAllAnnouncementsRepositoryProtocol {
    var sessionRevision: Int { get }
    func fetchAnnouncements(courses: [MoodleCourse]) async throws -> MoodleAnnouncementsDigest
    func markRead(_ item: MoodleCourseAnnouncement) async throws
}

enum MoodleAllAnnouncementsError: Error { case allCoursesFailed }

@MainActor
struct MoodleAllAnnouncementsRepository: MoodleAllAnnouncementsRepositoryProtocol {
    private let client: any MoodleForumReadStateAPIClientProtocol
    private static let concurrency = 4

    init(client: (any MoodleForumReadStateAPIClientProtocol)? = nil) {
        self.client = client ?? MoodleService.shared
    }

    var sessionRevision: Int { client.sessionRevision }

    func fetchAnnouncements(courses: [MoodleCourse]) async throws -> MoodleAnnouncementsDigest {
        let revision = client.sessionRevision
        var items: [MoodleCourseAnnouncement] = []
        var failed: [Int] = []
        for offset in stride(from: 0, to: courses.count, by: Self.concurrency) {
            try Task.checkCancellation()
            let batch = courses[offset..<min(offset + Self.concurrency, courses.count)]
            try await withThrowingTaskGroup(of: (Int, [MoodleCourseAnnouncement]?).self) { group in
                for course in batch {
                    group.addTask { [self] in try await announcements(of: course) }
                }
                for try await (id, list) in group {
                    if let list { items.append(contentsOf: list) } else { failed.append(id) }
                }
            }
        }
        try Task.checkCancellation()
        guard revision == client.sessionRevision else { throw CancellationError() }
        if !courses.isEmpty, failed.count == courses.count { throw MoodleAllAnnouncementsError.allCoursesFailed }
        return MoodleAnnouncementsDigest(items: MoodleAnnouncementRules.sorted(items), failedCourseIDs: failed.sorted())
    }

    /// A failed course is reported, not thrown, so the other courses still show.
    private func announcements(of course: MoodleCourse) async throws -> (Int, [MoodleCourseAnnouncement]?) {
        do {
            let forums = try await client.fetchForumsByCourse(courseId: course.id)
                .filter { $0.type == "news" || $0.name.contains("公告") }
            var result: [MoodleCourseAnnouncement] = []
            for forum in forums {
                try Task.checkCancellation()
                let response = try await client.fetchForumDiscussions(forumId: forum.id)
                result += response.discussions
                    .filter { !$0.plainMessage.contains("API 錯誤") }
                    .map { MoodleCourseAnnouncement(discussion: $0, courseID: course.id,
                                                    courseName: course.cleanName, tracked: forum.istracked == true) }
            }
            return (course.id, result)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { throw error }
            return (course.id, nil)
        }
    }

    func markRead(_ item: MoodleCourseAnnouncement) async throws {
        guard MoodleAnnouncementRules.needsMoodleMark(item) else { return }
        try await client.markPostsRead(discussionId: item.id, postIds: [item.postID])
    }
}
