import Foundation

// MARK: - Token Response
struct MoodleTokenResponse: Codable {
    let token: String
    let privatetoken: String?
}

struct MoodleTokenError: Codable {
    let error: String?
    let errorcode: String?
}

struct MoodleAutologinResponse: Codable {
    let key: String
    let autologinurl: String?
    let warnings: [MoodleWarning]?
}

struct MoodleWarning: Codable {
    let warningcode: String?
    let message: String?
}

// MARK: - Site Info
struct MoodleSiteInfo: Codable {
    let sitename: String
    let username: String
    let firstname: String
    let lastname: String
    let fullname: String
    let userid: Int
    let usercontextid: Int?
    let siteurl: String
    let userpictureurl: String?
}

// MARK: - Course
struct MoodleCourse: Codable, Identifiable {
    let id: Int
    let shortname: String
    let fullname: String
    let displayname: String
    let enrolledusercount: Int
    let idnumber: String
    let visible: Int
    let summary: String
    let format: String
    let courseimage: String?
    let showgrades: Bool
    let progress: Double?
    let completed: Bool?
    let startdate: Int
    let enddate: Int
    let lastaccess: Int?
    let isfavourite: Bool
    let hidden: Bool
    
    /// Extract semester code from idnumber, e.g. "1141" from "1141_B4CS030018A"
    var semesterCode: String {
        let parts = idnumber.split(separator: "_")
        return parts.first.map(String.init) ?? ""
    }
    
    /// Human-readable semester label, e.g. "114-1"
    var semesterLabel: String {
        let code = semesterCode
        guard code.count == 4 else { return code }
        let year = String(code.prefix(3))
        let term = String(code.suffix(1))
        return "\(year)-\(term)"
    }
    
    /// Clean display name without semester prefix
    var cleanName: String {
        // displayname is like "資訊安全導論(1141_B4CS030018A)"
        // Extract just the course name
        if let parenRange = displayname.range(of: "(") {
            return String(displayname[..<parenRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return displayname
    }
    
    /// Extract teacher name from summary
    var teacherName: String? {
        // summary contains "開課教師： 蘇維宗 助理教授 (suwt@niu.edu.tw);"
        guard let range = summary.range(of: "開課教師：") ?? summary.range(of: "開課教師:") else { return nil }
        let after = summary[range.upperBound...]
        let cleaned = after.trimmingCharacters(in: .whitespaces)
        if let semicolonIdx = cleaned.firstIndex(of: ";") {
            let teacherPart = String(cleaned[..<semicolonIdx]).trimmingCharacters(in: .whitespaces)
            // Remove email part: "蘇維宗 助理教授 (suwt@niu.edu.tw)"
            if let emailStart = teacherPart.range(of: "(") {
                return String(teacherPart[..<emailStart.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            return teacherPart
        }
        return nil
    }
    
    /// Extract credits from summary
    var credits: String? {
        guard let range = summary.range(of: "學分數：") ?? summary.range(of: "學分數:") else { return nil }
        let after = summary[range.upperBound...]
        if let semicolonIdx = after.firstIndex(of: ";") {
            return String(after[..<semicolonIdx]).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
    
    var startDate: Date {
        Date(timeIntervalSince1970: TimeInterval(startdate))
    }
    
    var endDate: Date {
        Date(timeIntervalSince1970: TimeInterval(enddate))
    }
    
    var lastAccessDate: Date? {
        guard let ts = lastaccess else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ts))
    }
}


// MARK: - Course Content (Sections)
struct MoodleCourseSection: Codable, Identifiable {
    let id: Int
    let name: String
    let visible: Int?
    let summary: String
    let modules: [MoodleModule]
}

struct MoodleModule: Codable, Identifiable {
    let id: Int
    let name: String
    let instance: Int?
    let modname: String  // "forum", "assign", "resource", "url", "page", "folder", etc.
    let modplural: String?
    let url: String?
    let visible: Int?
    let uservisible: Bool?
    let availabilityinfo: String?
    let description: String?
    let contents: [MoodleContent]?
    
    var iconName: String {
        switch modname {
        case "forum": return "bubble.left.and.bubble.right"
        case "assign": return "doc.text"
        case "resource": return "doc.fill"
        case "url": return "link"
        case "page": return "doc.richtext"
        case "folder": return "folder"
        case "quiz": return "questionmark.circle"
        case "label": return "tag"
        case "feedback": return "star.bubble"
        case "questionnaire", "survey": return "list.clipboard"
        case "choice": return "checklist"
        case "attendance": return "person.text.rectangle"
        case "irs": return "hand.raised"
        case "bigbluebuttonbn": return "video"
        case "h5pactivity": return "play.rectangle"
        default: return "square"
        }
    }
}

struct MoodleContent: Codable {
    let type: String?       // "file", "url"
    let filename: String?
    let filepath: String?
    let filesize: Int?
    let fileurl: String?
    let timecreated: Int?
    let timemodified: Int?
    let mimetype: String?
}

// MARK: - Page
struct MoodlePagesResponse: Codable {
    let pages: [MoodlePage]
}

struct MoodlePage: Codable, Identifiable {
    let id: Int
    let coursemodule: Int?
    let name: String
    let intro: String?
    let content: String?

    var plainContent: String {
        (content ?? intro ?? "")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Attendance
struct MoodleAttendanceUserSessionsResponse: Decodable {
    let sessions: [MoodleAttendanceSession]
    let statuses: [MoodleAttendanceStatus]

    private enum CodingKeys: String, CodingKey {
        case sessions
        case statuses
        case statusses
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try container.decodeIfPresent([MoodleAttendanceSession].self, forKey: .sessions) ?? []
        if let parsed = try container.decodeIfPresent([MoodleAttendanceStatus].self, forKey: .statuses) {
            statuses = parsed
        } else if let legacyParsed = try container.decodeIfPresent([MoodleAttendanceStatus].self, forKey: .statusses) {
            statuses = legacyParsed
        } else {
            statuses = []
        }
    }
}

struct MoodleAttendanceSession: Codable, Identifiable {
    let id: Int
    let sessdate: Int
    let description: String?
    let statusid: Int?
    let remarks: String?
}

struct MoodleAttendanceStatus: Codable {
    let id: Int
    let acronym: String?
    let description: String?
    let grade: Double?
}

struct MoodleAttendanceHTMLResult {
    let records: [MoodleAttendanceHTMLRecord]
    let total: Int
    let presentCount: Int
    let absentCount: Int
    let percentageText: String?
}

struct MoodleAttendanceHTMLRecord: Identifiable {
    let id: Int
    let date: Date
    let timeText: String
    let description: String?
    let statusLabel: String
    let scoreText: String?
    let remarks: String?
    let isPresent: Bool
}

// MARK: - Forum
struct MoodleForum: Codable, Identifiable {
    let id: Int
    let course: Int
    let name: String
    let type: String       // "news", "general", etc.
    let intro: String
    /// Whether Moodle counts unread posts for this user in this forum.
    var istracked: Bool? = nil
}

struct MoodleDiscussion: Codable, Identifiable {
    let id: Int
    let name: String
    let subject: String
    let message: String
    let timemodified: Int
    let userfullname: String
    let created: Int
    let numreplies: Int?
    let pinned: Bool?
    /// `id` is the discussion's first post; this is the discussion itself.
    var discussion: Int? = nil
    /// Moodle's unread count; meaningful only when the forum is tracked.
    var numunread: Int? = nil

    var discussionID: Int { discussion ?? id }
    
    var timeModifiedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(timemodified))
    }
    
    var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(created))
    }
    
    /// Strip HTML tags for preview
    var plainMessage: String {
        message.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MoodleDiscussionsResponse: Codable {
    struct Warning: Codable {
        let item: String?
        let itemid: Int?
        let warningcode: String?
    }

    let discussions: [MoodleDiscussion]
    let warnings: [Warning]?

    init(discussions: [MoodleDiscussion], warnings: [Warning]? = nil) {
        self.discussions = discussions
        self.warnings = warnings
    }

    /// Moodle paginates before filtering discussions the user cannot view.
    /// Unknown warnings cannot prove that a page is complete.
    var consumedPageCount: Int? {
        let warnings = warnings ?? []
        guard warnings.allSatisfy({ $0.item == "post" && $0.itemid != nil && $0.warningcode == "1" }) else { return nil }
        return discussions.count + Set(warnings.compactMap(\.itemid)).count
    }

    var pageFingerprint: String {
        (discussions.map { "visible:\($0.id)" } + (warnings ?? []).compactMap { $0.itemid.map { "hidden:\($0)" } })
            .sorted().joined(separator: ",")
    }
}

struct MoodlePost: Codable, Identifiable {
    let id: Int
    let subject: String
    let message: String
    let author: MoodlePostAuthor?
    let timecreated: Int
    
    var createdDate: Date {
        Date(timeIntervalSince1970: TimeInterval(timecreated))
    }
    
    var plainMessage: String {
        message.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MoodlePostAuthor: Codable {
    let id: Int?
    let fullname: String?
}

struct MoodlePostsResponse: Codable {
    let posts: [MoodlePost]
}

// MARK: - Assignments
enum MoodleAssignmentSortOrder: String, CaseIterable {
    case dueSoonestFirst
    case dueLatestFirst

    static let storageKey = "moodle.assignments.sortOrder"
    static let defaultOrder: Self = .dueSoonestFirst

    var title: String {
        switch self {
        case .dueSoonestFirst: "截止日：近的在上"
        case .dueLatestFirst: "截止日：遠的在上"
        }
    }

    /// 依截止日期早晚排序（包含已截止作業），無截止日一律置底。
    func sorted(_ assignments: [MoodleAssignment]) -> [MoodleAssignment] {
        assignments.sorted { lhs, rhs in
            if lhs.duedate == rhs.duedate { return lhs.id < rhs.id }
            if lhs.duedate == 0 { return false }
            if rhs.duedate == 0 { return true }
            switch self {
            case .dueSoonestFirst: return lhs.duedate < rhs.duedate
            case .dueLatestFirst: return lhs.duedate > rhs.duedate
            }
        }
    }
}

struct MoodleAssignmentsResponse: Codable {
    let courses: [MoodleAssignmentCourse]
}

struct MoodleAssignmentCourse: Codable {
    let id: Int
    let assignments: [MoodleAssignment]
}

struct MoodleAssignment: Codable, Identifiable {
    let id: Int
    let cmid: Int
    let course: Int
    let name: String
    let intro: String
    let duedate: Int
    let allowsubmissionsfromdate: Int
    let grade: Double?
    let timemodified: Int
    /// When late submissions stop being accepted; 0 when they never do.
    var cutoffdate: Int = 0
    /// Moodle rejects the final submission unless the student accepts the statement.
    var requiresubmissionstatement: Int = 0
    var submissionstatement: String? = nil
    
    var dueDateValue: Date? {
        duedate == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(duedate))
    }

    var cutoffDateValue: Date? {
        cutoffdate > 0 ? Date(timeIntervalSince1970: TimeInterval(cutoffdate)) : nil
    }
    
    var isOverdue: Bool {
        guard let due = dueDateValue else { return false }
        return Date() > due
    }
}

extension MoodleAssignment {
    // Moodle omits intro while show_intro() is false (for example before opening).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        cmid = try values.decode(Int.self, forKey: .cmid)
        course = try values.decode(Int.self, forKey: .course)
        name = try values.decode(String.self, forKey: .name)
        intro = try values.decodeIfPresent(String.self, forKey: .intro) ?? ""
        duedate = try values.decode(Int.self, forKey: .duedate)
        allowsubmissionsfromdate = try values.decode(Int.self, forKey: .allowsubmissionsfromdate)
        grade = try values.decodeIfPresent(Double.self, forKey: .grade)
        timemodified = try values.decode(Int.self, forKey: .timemodified)
        cutoffdate = try values.decodeIfPresent(Int.self, forKey: .cutoffdate) ?? 0
        requiresubmissionstatement = try values.decodeIfPresent(Int.self, forKey: .requiresubmissionstatement) ?? 0
        submissionstatement = try values.decodeIfPresent(String.self, forKey: .submissionstatement)
    }
}

struct MoodleSubmissionStatus: Codable {
    let lastattempt: MoodleLastAttempt?
}

struct MoodleLastAttempt: Codable {
    var teamsubmission: MoodleSubmission? = nil
    let submission: MoodleSubmission?
    let graded: Bool?

    /// Group work keeps its files on the team submission; the same file is listed once.
    var submittedFiles: [MoodleSubmissionFile] {
        var seen: Set<String> = []
        return [submission, teamsubmission].compactMap { $0 }.flatMap(\.submittedFiles)
            .filter { seen.insert($0.id).inserted }
    }
}

struct MoodleSubmission: Codable {
    let id: Int?
    let status: String?  // "new", "submitted", "draft"
    let timemodified: Int?
    let plugins: [MoodleSubmissionPlugin]?

    var submittedFiles: [MoodleSubmissionFile] {
        guard let plugins else { return [] }
        return plugins
            .flatMap { $0.fileareas ?? [] }
            .flatMap { $0.files ?? [] }
    }
}

struct MoodleSubmissionPlugin: Codable {
    let type: String?
    let name: String?
    let fileareas: [MoodleSubmissionFileArea]?
}

struct MoodleSubmissionFileArea: Codable {
    let area: String?
    let files: [MoodleSubmissionFile]?
}

struct MoodleSubmissionFile: Codable, Identifiable {
    let filename: String
    let fileurl: String?
    let filesize: Int?
    let timemodified: Int?

    var id: String { "\(filename)-\(fileurl ?? "")" }
}

struct MoodleUploadedFile: Codable {
    let itemid: Int
    let filename: String?
}

struct MoodleDraftItemResponse: Codable {
    let itemid: Int
}

// MARK: - Grades
struct MoodleGradesTableResponse: Codable {
    let tables: [MoodleGradeTable]
}

struct MoodleGradeTable: Codable {
    let courseid: Int
}

struct MoodleGradeItemsResponse: Codable {
    let usergrades: [MoodleUserGrade]
}

struct MoodleUserGrade: Codable {
    let courseid: Int
    let gradeitems: [MoodleGradeItem]
}

struct MoodleGradeItem: Codable, Identifiable {
    let id: Int
    let itemname: String?
    let itemtype: String?       // "course", "mod", "manual", "category"
    let itemmodule: String?     // "assign", "quiz", "forum", etc.
    let graderaw: Double?
    let gradeformatted: String?
    let grademin: Double?
    let grademax: Double?
    let percentageformatted: String?
    let feedback: String?
    let weightformatted: String?
    let contributiontocoursetotal: String?
    let rangeformatted: String?
    
    var isCategory: Bool {
        itemtype == "course" || itemtype == "category"
    }
    
    var cleanFeedback: String? {
        guard let fb = feedback, !fb.isEmpty else { return nil }
        return fb.htmlDecoded
    }
}

// MARK: - Notifications
struct MoodlePopupNotification: Identifiable {
    let id: Int
    let subject: String
    let message: String
    let timeCreated: Date?
    let timeCreatedPretty: String?
    let contextURL: String?
    let component: String?
    let isRead: Bool

    var title: String {
        let text = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "M 園區通知" : text
    }

    var plainMessage: String {
        let text = message
            .htmlDecoded
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "（無內容）" : text
    }

    var timeText: String {
        guard let timeCreated else { return "" }
        return MoodlePresentation.relativeTime(timeCreated)
    }
}

// MARK: - Shared Moodle Presentation

/// Explicit Traditional Chinese output, independent of SwiftUI/environment locale.
/// Reuse formatters on the main actor and follow device time-zone changes.
@MainActor
enum MoodlePresentation {
    private static var formatterTimeZone = TimeZone.current
    private static var dateFormatters: [String: DateFormatter] = [:]

    private static func date(_ date: Date, pattern: String) -> String {
        let timeZone = TimeZone.current
        if formatterTimeZone != timeZone {
            dateFormatters.removeAll()
            formatterTimeZone = timeZone
        }
        let formatter: DateFormatter
        if let cached = dateFormatters[pattern] {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_TW")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            dateFormatters[pattern] = formatter
        }
        return formatter.string(from: date)
    }

    static func dateTime(_ value: Date) -> String { date(value, pattern: "yyyy年M月d日 ah:mm") }
    static func time(_ value: Date) -> String { date(value, pattern: "ah:mm") }
    static func fullDate(_ value: Date) -> String { date(value, pattern: "yyyy年M月d日 EEEE") }
    static func month(_ value: Date) -> String { date(value, pattern: "yyyy年M月") }
    static func weekday(_ value: Date) -> String { date(value, pattern: "EEE") }
    static func numericDate(_ value: Date) -> String { date(value, pattern: "yyyy/MM/dd") }
    static func isoDate(_ value: Date) -> String { date(value, pattern: "yyyy-MM-dd") }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_TW")
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter
    }()

    enum RelativeTimeContext {
        case publication
        case deadline
    }

    static func relativeTime(
        _ date: Date, now: Date = Date(), context: RelativeTimeContext = .publication
    ) -> String {
        let interval = date.timeIntervalSince(now)
        // Tolerate clock skew; only genuine future events should use future wording.
        if abs(interval) <= 60 || (interval > 0 && context == .publication) {
            return "剛剛"
        }
        return relativeFormatter.localizedString(for: date, relativeTo: now)
    }

    /// Trim only insignificant zeros; preserve Moodle's decimal precision and scales.
    static func grade(_ value: String) -> String {
        let text = value.htmlDecoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^-?[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { return text }
        return text.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    static func assignmentGrade(_ item: MoodleGradeItem?) -> String? {
        if let formatted = item?.gradeformatted {
            let text = grade(formatted)
            if !["", "-", "–", "—"].contains(text) { return text }
        }
        guard let raw = item?.graderaw, raw.isFinite else { return nil }
        let score = grade(String(raw))
        if let maximum = item?.grademax, maximum.isFinite, maximum > 0 {
            return "\(score) / \(grade(String(maximum)))"
        }
        return score
    }

    static func gradingStatus(graded: Bool?, grade: String?) -> String? {
        guard grade == nil else { return nil }
        switch graded {
        case true: return "已評分"
        case false: return "尚未評分"
        case nil: return nil
        }
    }
}

// MARK: - HTML Decode Helper
extension String {
    var htmlDecoded: String {
        var result = self
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&ndash;", "–"),
            ("&mdash;", "—"),
            ("&nbsp;", " "),
            ("&#160;", " "),
        ]
        for (entity, char) in entities {
            result = result.replacingOccurrences(of: entity, with: char)
        }
        // Strip remaining HTML tags
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
