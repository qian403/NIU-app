#!/usr/bin/env python3
"""Run production announcement rules, read store, repository, ViewModel and link parsing offline.
Covers newest-first merging, unread state (phone vs. Moodle tracking), http(s)-only links,
partial course failures and stale responses. No network, no real Keychain or account.
Usage: python3 scripts/check-moodle-announcements.py
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "Features/Moodle"
ANN = BASE / "Announcements"
repositories = (BASE / "Repositories/MoodleRepositories.swift").read_text()
forum_protocol = re.search(r"@MainActor\nprotocol MoodleForumAPIClientProtocol \{.*?\n\}", repositories, re.S)[0]
linked = (ANN / "MoodleLinkedText.swift").read_text()
parser = linked[:linked.index("/// Selectable message text")]

CHECKS = forum_protocol + r'''
import Combine
extension Notification.Name { static let moodleSessionDidChange = Notification.Name("fixture.session") }

@MainActor final class MoodleService: MoodleForumAPIClientProtocol {
    static var shared: MoodleService { fatalError("Live service must never be created") }
    var sessionRevision: Int { 0 }
    func fetchForumDiscussions(forumId: Int, page: Int) async throws -> MoodleDiscussionsResponse { fatalError() }
    func fetchForumsByCourse(courseId: Int) async throws -> [MoodleForum] { fatalError() }
    func fetchForumDiscussions(forumId: Int) async throws -> MoodleDiscussionsResponse { fatalError() }
    func markPostsRead(discussionId: Int, postIds: [Int]) async throws { fatalError() }
}

func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

func discussion(_ id: Int, time: Int, unread: Int? = nil, message: String = "內容") -> MoodleDiscussion {
    var d = MoodleDiscussion(id: id * 10, name: "公告 \(id)", subject: "公告 \(id)", message: message,
        timemodified: time, userfullname: "教師", created: time, numreplies: 0, pinned: false)
    d.discussion = id
    d.numunread = unread
    return d
}
func course(_ id: Int) -> MoodleCourse {
    MoodleCourse(id: id, shortname: "課\(id)", fullname: "課\(id)", displayname: "課\(id)", enrolledusercount: 1,
        idnumber: "1151_\(id)", visible: 1, summary: "", format: "topics", courseimage: nil, showgrades: true,
        progress: nil, completed: false, startdate: 0, enddate: 0, lastaccess: 0, isfavourite: false, hidden: false)
}
func item(_ id: Int, time: Int, tracked: Bool = false, unread: Int? = nil) -> MoodleCourseAnnouncement {
    MoodleCourseAnnouncement(discussion: discussion(id, time: time, unread: unread), courseID: 1,
                             courseName: "資料結構", tracked: tracked)
}

@MainActor final class Client: MoodleForumReadStateAPIClientProtocol {
    var sessionRevision = 0
    var forums: [Int: [MoodleForum]] = [:]
    var discussions: [Int: [MoodleDiscussion]] = [:]
    var failingCourses: Set<Int> = []
    var slowCourses: Set<Int> = []
    var marks: [(Int, [Int])] = []
    func fetchForumsByCourse(courseId: Int) async throws -> [MoodleForum] {
        if slowCourses.contains(courseId) { try await Task.sleep(for: .milliseconds(150)) }
        if failingCourses.contains(courseId) { throw URLError(.timedOut) }
        return forums[courseId] ?? []
    }
    func fetchForumDiscussions(forumId: Int) async throws -> MoodleDiscussionsResponse {
        MoodleDiscussionsResponse(discussions: discussions[forumId] ?? [])
    }
    func fetchForumDiscussions(forumId: Int, page: Int) async throws -> MoodleDiscussionsResponse {
        try await fetchForumDiscussions(forumId: forumId)
    }
    func markPostsRead(discussionId: Int, postIds: [Int]) async throws { marks.append((discussionId, postIds)) }
}

func forum(_ id: Int, course: Int, type: String = "news", name: String = "最新消息", tracked: Bool? = nil) -> MoodleForum {
    var f = MoodleForum(id: id, course: course, name: name, type: type, intro: "")
    f.istracked = tracked
    return f
}

@MainActor func settle(_ condition: @MainActor () -> Bool, _ message: String) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    expect(false, message)
}

func links(_ html: String) -> [String] {
    MoodleLinkedText.runs(html).compactMap { run in run.url.map { "\(run.text)=>\($0.absoluteString)" } }
}
func text(_ html: String) -> String { MoodleLinkedText.runs(html).map(\.text).joined() }

@main
struct Checks {
    static func main() async {
        // Sorting
        let sorted = MoodleAnnouncementRules.sorted([item(1, time: 100), item(3, time: 300), item(2, time: 300), item(4, time: 50)])
        expect(sorted.map(\.id) == [3, 2, 1, 4], "newest first, ties by id: \(sorted.map(\.id))")
        let a = item(7, time: 1)
        expect(a.id == 7 && a.postID == 70, "id is the discussion, postID its first post")
        print("PASS: announcements across courses sort newest first")

        // Read state
        let suite = "niu-announcements-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let store = MoodleAnnouncementReadStore(defaults: defaults, now: now)
        let nowS = Int(now.timeIntervalSince1970)
        let old = item(1, time: nowS - 30 * 86400), fresh = item(2, time: nowS - 86400)
        expect(!store.isUnread(old) && store.isUnread(fresh), "first use: only the last 14 days start unread")
        let readOnWeb = item(3, time: nowS, tracked: true, unread: 0)
        let oldButUnread = item(4, time: nowS - 30 * 86400, tracked: true, unread: 2)
        let untrackedCount = item(5, time: nowS - 30 * 86400, tracked: false, unread: 3)
        expect(!store.isUnread(readOnWeb) && store.isUnread(oldButUnread), "Moodle's count decides where tracked")
        expect(!store.isUnread(untrackedCount), "numunread is ignored when the forum is not tracked")
        expect(MoodleAnnouncementRules.needsMoodleMark(oldButUnread) && !MoodleAnnouncementRules.needsMoodleMark(readOnWeb)
               && !MoodleAnnouncementRules.needsMoodleMark(fresh), "only Moodle-unread posts are sent")
        store.mark([fresh, oldButUnread])
        expect(!store.isUnread(fresh) && !store.isUnread(oldButUnread), "opening marks read")
        let later = MoodleAnnouncementReadStore(defaults: defaults, now: now.addingTimeInterval(86400 * 60))
        expect(later.since == store.since && !later.isUnread(fresh), "reads and first-use time persist")
        MoodleAnnouncementReadStore.clear(defaults: defaults)
        expect(defaults.object(forKey: MoodleAnnouncementReadStore.readKey) == nil
               && defaults.object(forKey: MoodleAnnouncementReadStore.sinceKey) == nil, "logout clears reads")
        let bounded = MoodleAnnouncementReadStore(defaults: defaults, now: now)
        bounded.mark((1...1200).map { item($0, time: 0) })
        expect(bounded.read.count == 1000 && bounded.read.contains(1200) && !bounded.read.contains(1), "read list is bounded")
        print("PASS: unread state follows phone reads, Moodle tracking and the 14-day first-use window")

        // Links
        expect(links("<p>自評問卷，填寫網址： https://forms.gle/abc123</p><p>文本請見<a href=\"https://www.dropbox.com/s/x.pdf\">這裡</a>。</p>")
               == ["https://forms.gle/abc123=>https://forms.gle/abc123", "這裡=>https://www.dropbox.com/s/x.pdf"], "anchors and bare links")
        expect(text("<p>自評問卷，填寫網址： https://forms.gle/abc123</p><p>文本請見<a href=\"https://www.dropbox.com/s/x.pdf\">這裡</a>。</p>")
               == "自評問卷，填寫網址： https://forms.gle/abc123\n\n文本請見這裡。", "block structure kept")
        expect(links("請到 https://euni.niu.edu.tw/mod/forum。謝謝") == ["https://euni.niu.edu.tw/mod/forum=>https://euni.niu.edu.tw/mod/forum"], "stops at Chinese punctuation")
        expect(links("See https://example.com/a.") == ["https://example.com/a=>https://example.com/a"], "trailing period trimmed")
        let unsafe = "<a href=\"javascript:alert(1)\">x</a> <a href='mailto:a@b.c'>信</a> <a href=\"//evil.example/a\">相對</a> <a href=\"data:text/html,1\">資料</a> javascript:alert(2) <a href=\"https:///nohost\">空</a>"
        expect(links(unsafe).isEmpty, "only http(s) with a host is linked: \(links(unsafe))")
        expect(text(unsafe).contains("x") && text(unsafe).contains("信"), "unsafe anchors keep their label as text")
        expect(links("<a href=\"https://example.com/?a=1&amp;b=2\"><b>表單</b> 連結</a>") == ["表單 連結=>https://example.com/?a=1&b=2"], "entities in href, markup in label")
        expect(links("<A HREF='HTTPS://Example.com/x'>大寫</A>") == ["大寫=>HTTPS://Example.com/x"], "case-insensitive tags and scheme")
        expect(links("<a href=\"https://example.com/\"></a>") == ["https://example.com/=>https://example.com/"], "empty label shows the address")
        expect(links("\u{E000}0\u{E001} 偽造") .isEmpty && !text("\u{E000}0\u{E001}").contains("\u{E000}"), "markers in source cannot forge links")
        expect(text("<script>https://evil.example</script>安全").contains("安全") && links("<script>https://evil.example</script>").isEmpty, "script content dropped")
        print("PASS: links keep anchors, detect bare addresses and only open http/https")

        // Repository
        let client = Client()
        client.forums = [1: [forum(11, course: 1, tracked: true), forum(12, course: 1, type: "general", name: "討論區")],
                         2: [forum(21, course: 2, type: "general", name: "課程公告")], 3: [forum(31, course: 3)]]
        client.discussions = [11: [discussion(1, time: 100, unread: 1), discussion(2, time: 400, unread: 0)],
                              12: [discussion(9, time: 999)], 21: [discussion(3, time: 300)],
                              31: [discussion(4, time: 200, message: "API 錯誤")]]
        client.failingCourses = [3]
        let repository = MoodleAllAnnouncementsRepository(client: client)
        do {
            let digest = try await repository.fetchAnnouncements(courses: [course(1), course(2), course(3)])
            expect(digest.items.map(\.id) == [2, 3, 1], "merged newest first, general forum skipped: \(digest.items.map(\.id))")
            expect(digest.failedCourseIDs == [3], "a failing course is reported, not fatal")
            expect(digest.items.first { $0.id == 1 }?.moodleUnread == 1 && digest.items.first { $0.id == 3 }?.moodleUnread == nil,
                   "tracking comes from the forum")
            try await repository.markRead(digest.items.first { $0.id == 1 }!)
            try await repository.markRead(digest.items.first { $0.id == 2 }!)
            try await repository.markRead(digest.items.first { $0.id == 3 }!)
            expect(client.marks.count == 1 && client.marks[0].0 == 1 && client.marks[0].1 == [10], "marks discussion 1, post 10 only")
        } catch { expect(false, "unexpected \(error)") }
        client.failingCourses = [1, 2, 3]
        do { _ = try await repository.fetchAnnouncements(courses: [course(1), course(2)]); expect(false, "all failing must throw") }
        catch { expect(error is MoodleAllAnnouncementsError, "all failing is an error, not empty") }
        client.failingCourses = []
        client.slowCourses = [1]
        let pending = Task { try await repository.fetchAnnouncements(courses: [course(1)]) }
        try? await Task.sleep(for: .milliseconds(20))
        client.sessionRevision += 1
        do { _ = try await pending.value; expect(false, "session change must discard") }
        catch { expect(error is CancellationError, "session change discards the response") }
        print("PASS: repository merges courses, survives one failing course and fences sessions")

        // ViewModel
        client.slowCourses = [1]
        client.marks = []
        let vmSuite = "niu-announcements-vm-\(UUID().uuidString)"
        let vmDefaults = UserDefaults(suiteName: vmSuite)!
        defer { vmDefaults.removePersistentDomain(forName: vmSuite) }
        let model = MoodleAllAnnouncementsViewModel(repository: repository,
            makeStore: { MoodleAnnouncementReadStore(defaults: vmDefaults, now: Date(timeIntervalSince1970: 0)) })
        let slow = Task { await model.load(courses: [course(1)]) }
        try? await Task.sleep(for: .milliseconds(20))
        await model.load(courses: [course(2)])
        await slow.value
        try? await Task.sleep(for: .milliseconds(200))
        expect(model.items.map(\.courseID) == [2], "an older course set cannot overwrite the newer one: \(model.items.map(\.courseID))")
        client.slowCourses = []
        await model.load(courses: [course(1)])
        let tracked = model.items.first { $0.id == 1 }!
        expect(model.isUnread(tracked) && model.unreadCount == 1, "unread count: \(model.unreadCount)")
        model.markOpened(tracked)
        model.markOpened(tracked)
        expect(!model.isUnread(tracked), "opened announcement is read immediately")
        await settle({ client.marks.count == 1 }, "opening sends one Moodle mark")
        try? await Task.sleep(for: .milliseconds(30))
        expect(client.marks.count == 1, "opening twice does not resend")
        model.markAllRead()
        expect(model.unreadCount == 0 && client.marks.count == 1, "mark all is local only")
        client.slowCourses = [1]
        let stale = Task { await model.reload() }
        try? await Task.sleep(for: .milliseconds(20))
        NotificationCenter.default.post(name: .moodleSessionDidChange, object: nil)
        await stale.value
        try? await Task.sleep(for: .milliseconds(200))
        expect(model.items.isEmpty && model.state == .loading, "session change clears posts and drops in-flight responses")
        print("PASS: ViewModel drops stale responses, marks only opened posts and resets on session change")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="niu-moodle-announcements-") as directory:
    folder = Path(directory)
    checks = folder / "Checks.swift"
    checks.write_text("import Foundation\n" + CHECKS)
    parser_file = folder / "Parser.swift"
    parser_file.write_text(parser)
    binary = folder / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
        "-default-isolation", "MainActor", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
        "-module-cache-path", str(folder / "ModuleCache"),
        str(BASE / "Models/MoodleModels.swift"), str(BASE / "Models/MoodleSearch.swift"),
        str(ANN / "MoodleAnnouncementsModels.swift"), str(ANN / "MoodleAllAnnouncementsRepository.swift"),
        str(ANN / "MoodleAllAnnouncementsViewModel.swift"), str(parser_file), str(checks), "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], env={**os.environ, "TZ": "UTC"}, check=True, timeout=30)

# Source-level guarantees that the compiled checks cannot see.
service = (BASE / "Services/MoodleService.swift").read_text()
mark = service[service.index("func markPostsRead("):].split("\n    }\n", 1)[0]
assert 'callAPIRawPOST(function: "mod_forum_mark_posts_read"' in mark
assert '"discussionid"' in mark and 'postids[\\(index)]' in mark, "Moodle 5.1 requires discussionid with postids"
assert "mod_forum_set_forum_tracking" not in service, "Loading must not change the user's tracking preference"
logout = service[service.index("func logout()"):].split("\n    }\n", 1)[0]
assert "MoodleAnnouncementReadStore.clear()" in logout, "Logout clears announcement reads"
for path in ANN.glob("*.swift"):
    assert "print(" not in path.read_text(), f"{path.name} must not log (URLs may carry keys)"
handling = linked[linked.index("private struct MoodleLinkHandling"):]
assert "MoodleLinkedText.linkableURL(url.absoluteString)" in handling and ".discarded" in handling
assert '"euni.niu.edu.tw"' in handling and ".systemAction(url)" in handling
views = (ANN / "MoodleAllAnnouncementsViews.swift").read_text()
assert ".onAppear { model.markOpened(item) }" in views, "Mark read only once the announcement is on screen"
assert "minHeight: 44" in views and '.accessibilityLabel("所有課程公告")' in views
forum_view = (BASE / "Views/MoodleForumView.swift").read_text()
assert "MoodleLinkedTextView(html: discussion.message)" in forum_view and ".moodleLinkHandling()" in forum_view
assert "fetchPosts(discussionId: discussion.discussionID)" in forum_view
home = (BASE / "Views/MoodleView.swift").read_text()
assert home.index("MoodleUpcomingSection(") < home.index("MoodleAnnouncementsEntry(") < home.index("switch viewModel.contentState")
assert "announcements.invalidate()" in home
fixture = (BASE / "Fixtures/MoodleUIFixture.swift").read_text()
assert '"announcements"' in fixture and '"announcement"' in fixture and "niu.fixture.moodle.announcements" in fixture
print("PASS: read sync uses discussionid, no tracking changes, logout clears reads, no logging, home placement")
