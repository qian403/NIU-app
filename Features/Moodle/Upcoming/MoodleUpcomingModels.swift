import Foundation

struct MoodleCalendarActionEvents: Codable {
    let events: [MoodleCalendarActionEvent]
    let lastid: Int?
}

struct MoodleCalendarActionEvent: Codable {
    struct Course: Codable { let id: Int }
    struct Action: Codable { let actionable: Bool; let url: String? }
    let id: Int
    let name: String
    let timesort: Int
    let modulename: String?
    let instance: Int?
    let course: Course?
    let action: Action?
    let url: String?
    let eventtype: String?
    var cmid: Int? = nil

    var courseModuleID: Int? {
        if let cmid, cmid > 0 { return cmid }
        // Retain only the module ID, never the calendar URL or its other query values.
        for raw in [url, action?.url].compactMap({ $0 }) {
            guard let components = URLComponents(string: raw),
                  components.path.hasSuffix("/mod/assign/view.php"),
                  let value = components.queryItems?.first(where: { $0.name == "id" })?.value,
                  let id = Int(value), id > 0 else { continue }
            return id
        }
        return nil
    }
}

/// Keep machine-readable codes, never server messages or credential-bearing URLs.
struct MoodleUpcomingAPIError: Error, Codable {
    let exception: String?
    let errorcode: String?

    var isCalendarUnavailable: Bool {
        let codes = ["accessexception", "servicenotavailable", "invalidrecord", "nopermissions",
                     "required_capability_exception", "webservice_access_exception", "functionnotavailable"]
        return [exception, errorcode].compactMap { $0?.lowercased() }.contains { codes.contains($0) }
    }
}

enum MoodleUpcomingError: Error {
    case incompleteResponse, assignmentNotFound
}

/// Owned by the authenticated client; reset when authentication generation changes.
@MainActor
final class MoodleCalendarCapability {
    var unavailable = false
    func reset() { unavailable = false }
}

extension Notification.Name {
    static let moodleSessionDidChange = Notification.Name("NIUMoodleSessionDidChange")
    static let moodleSubmissionDidChange = Notification.Name("NIUMoodleSubmissionDidChange")
}

/// Posted synchronously on the main actor after a confirmed status response, or after an
/// accepted upload, deletion or submission even when its new status cannot be read back.
struct MoodleSubmissionChange {
    let assignment: MoodleAssignment
    /// nil when the status could not be read back.
    let submitted: Bool?
    /// True when the student changed the submission, false when a screen only read its status.
    let isUpdate: Bool
    let sessionRevision: Int
    /// Lists reacting to one change accept each other's request, but nothing requested earlier.
    let instant = ContinuousClock.now
}

struct MoodleUpcomingItem: Identifiable, Equatable {
    let assignmentID: Int
    let courseID: Int
    let name: String
    let courseName: String
    let dueDate: Date
    var courseModuleID: Int? = nil
    /// When late work stops being accepted; nil when it never does or is unknown.
    var cutoffDate: Date? = nil
    var id: Int { assignmentID }
}

/// Declaration order is display order: work that can still be handed in first,
/// closed work last as a record.
enum MoodleUpcomingGroup: String, CaseIterable {
    case late = "逾期・還能補交", today = "今天", tomorrow = "明天", thisWeek = "本週", later = "之後"
    case closed = "已截止・無法繳交"

    var accessibilityName: String {
        switch self {
        case .late: "逾期，還能補交"
        case .closed: "已截止，無法繳交"
        default: rawValue
        }
    }
}

extension MoodleAssignment {
    /// Same late/closed rule as 即將截止; nil while the deadline is ahead or unset.
    func overdueLabel(now: Date = Date()) -> String? {
        guard let due = dueDateValue else { return nil }
        switch MoodleUpcomingRules.group(due: due, now: now, cutoff: cutoffDateValue) {
        case .late: return MoodleUpcomingGroup.late.rawValue
        case .closed: return "已截止"
        default: return nil
        }
    }
}

enum MoodleUpcomingRules {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei") ?? .gmt
        calendar.locale = Locale(identifier: "zh_TW")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    static func window(now: Date) -> ClosedRange<Date> {
        now.addingTimeInterval(-7 * 86400)...now.addingTimeInterval(14 * 86400)
    }

    static func group(due: Date, now: Date, cutoff: Date? = nil) -> MoodleUpcomingGroup {
        if due < now {
            if let cutoff, cutoff <= now { return .closed }
            return .late
        }
        // Midnight belongs to the day before, matching its 24:00 label.
        let day = due.addingTimeInterval(-1)
        if calendar.isDate(day, inSameDayAs: now) { return .today }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(day, inSameDayAs: tomorrow) { return .tomorrow }
        if let week = calendar.dateInterval(of: .weekOfYear, for: now), day < week.end { return .thisWeek }
        return .later
    }

    /// Moodle's calendar puts the course module ID in `instance` and titles the event
    /// "<name> is due" (zh_tw: 已經過期). Point each deadline at its real assignment ID and name,
    /// so it is not listed twice and status lookups use the right ID. Events whose assignment
    /// this user cannot see are left out: they could be neither checked nor opened.
    static func resolved(_ events: [MoodleCalendarActionEvent], assignments: [MoodleAssignment]) -> [MoodleCalendarActionEvent] {
        let byModule = Dictionary(assignments.map { ($0.cmid, $0) }, uniquingKeysWith: { first, _ in first })
        return events.compactMap { event in
            guard event.modulename == "assign", event.eventtype == "due",
                  let module = event.courseModuleID ?? event.instance else { return event }
            guard let assignment = byModule[module], assignment.course == event.course?.id else { return nil }
            return MoodleCalendarActionEvent(id: event.id, name: assignment.name, timesort: event.timesort,
                modulename: event.modulename, instance: assignment.id, course: event.course,
                action: event.action, url: event.url, eventtype: event.eventtype, cmid: assignment.cmid)
        }
    }

    static func calendarItems(_ events: [MoodleCalendarActionEvent], courses: [MoodleCourse], now: Date, confirmedPending: Set<Int> = []) throws -> [MoodleUpcomingItem] {
        let courseNames = Dictionary(courses.map { ($0.id, $0.cleanName) }, uniquingKeysWith: { first, _ in first })
        var items: [Int: MoodleUpcomingItem] = [:]
        for event in events where event.modulename == "assign" && event.eventtype == "due" {
            guard let course = event.course, let courseName = courseNames[course.id] else { continue }
            // Missing action information must not silently become an empty list.
            guard let action = event.action else { throw MoodleUpcomingError.incompleteResponse }
            guard let assignmentID = event.instance, assignmentID > 0 else { throw MoodleUpcomingError.incompleteResponse }
            guard action.actionable || confirmedPending.contains(assignmentID) else { continue }
            let due = Date(timeIntervalSince1970: TimeInterval(event.timesort))
            guard window(now: now).contains(due) else { continue }
            let item = MoodleUpcomingItem(assignmentID: assignmentID, courseID: course.id,
                name: event.name.htmlDecoded, courseName: courseName, dueDate: due,
                courseModuleID: event.courseModuleID)
            if items[assignmentID].map({ due < $0.dueDate }) ?? true { items[assignmentID] = item }
        }
        return sorted(Array(items.values), now: now)
    }

    /// Whether an assignment known to be unsubmitted should be on the list. Closed work is left
    /// out: the list may omit it, and nothing can be handed in any more.
    static func isExpected(_ assignment: MoodleAssignment, now: Date) -> Bool {
        guard let due = assignment.dueDateValue, window(now: now).contains(due) else { return false }
        return group(due: due, now: now, cutoff: assignment.cutoffDateValue) != .closed
    }

    static func group(_ item: MoodleUpcomingItem, now: Date) -> MoodleUpcomingGroup {
        group(due: item.dueDate, now: now, cutoff: item.cutoffDate)
    }

    /// Group order first, so closed work never sits between open deadlines.
    static func sorted(_ items: [MoodleUpcomingItem], now: Date) -> [MoodleUpcomingItem] {
        let order = Dictionary(uniqueKeysWithValues: MoodleUpcomingGroup.allCases.enumerated().map { ($1, $0) })
        return items.sorted {
            let lhs = order[group($0, now: now)] ?? 0, rhs = order[group($1, now: now)] ?? 0
            if lhs != rhs { return lhs < rhs }
            return $0.dueDate == $1.dueDate ? $0.id < $1.id : $0.dueDate < $1.dueDate
        }
    }

    static func isSubmitted(_ status: MoodleSubmissionStatus) throws -> Bool {
        guard let attempt = status.lastattempt else { throw MoodleUpcomingError.incompleteResponse }
        let states = [attempt.submission?.status, attempt.teamsubmission?.status].compactMap { $0 }
        guard !states.isEmpty, states.allSatisfy({ ["new", "draft", "reopened", "submitted"].contains($0) }) else {
            throw MoodleUpcomingError.incompleteResponse
        }
        return states.contains("submitted")
    }
}

extension MoodlePresentation {
    /// The day and time it is due, such as 明天（四）23:59. Midnight reads as 24:00 of the
    /// day before, which is the day students mean.
    static func upcomingWhen(_ due: Date, now: Date, accessibility: Bool = false) -> String {
        let calendar = MoodleUpcomingRules.calendar
        var day = calendar.startOfDay(for: due)
        let midnight = day == due
        if midnight { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: day).day ?? 0
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_TW")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = accessibility ? "ah:mm" : "HH:mm"
        let time = midnight ? "24:00" : formatter.string(from: due)
        formatter.dateFormat = accessibility ? "EEEE" : "EEEEE"
        let weekday = formatter.string(from: day)
        formatter.dateFormat = accessibility ? "M月d日" : "M/d"
        let label: String
        switch days {
        case 0: label = "今天"
        case 1: label = accessibility ? "明天 \(weekday)" : "明天（\(weekday)）"
        case -1: label = accessibility ? "昨天 \(weekday)" : "昨天（\(weekday)）"
        default: label = accessibility ? "\(formatter.string(from: day)) \(weekday)" : "\(formatter.string(from: day))（\(weekday)）"
        }
        // A full-width bracket already sets the time apart.
        return label.hasSuffix("）") ? label + time : "\(label) \(time)"
    }

    /// How long is left, or how late it is: 剩 47 小時, 已逾期 5 天.
    static func upcomingCountdown(_ due: Date, now: Date) -> String {
        let span = abs(due.timeIntervalSince(now))
        let minutes = Int(span / 60), hours = Int(span / 3600)
        let amount = hours < 1 ? "\(max(minutes, 1)) 分鐘" : hours < 48 ? "\(hours) 小時" : "\(Int(span / 86400)) 天"
        return due < now ? "已逾期 \(amount)" : "剩 \(amount)"
    }

    static func upcomingDeadline(_ due: Date, now: Date, accessibility: Bool = false) -> String {
        "\(upcomingWhen(due, now: now, accessibility: accessibility))\(accessibility ? "，" : " · ")\(upcomingCountdown(due, now: now))"
    }
}

struct MoodleUpcomingAssignmentsResponse: Codable {
    struct Warning: Codable {
        let warningcode: String
        var item: String? = nil
        var itemid: Int? = nil
    }
    let courses: [MoodleAssignmentCourse]
    let warnings: [Warning]?

    /// `skippingInaccessibleCourses` accepts a missing course only when Moodle names it in a
    /// course warning (hidden or no longer enrolled); an unexplained omission stays an error.
    func assignments(courseIDs: [Int], skippingInaccessibleCourses: Bool = false) throws -> [MoodleAssignment] {
        let requested = Set(courseIDs)
        let matching = courses.filter { requested.contains($0.id) }
        let inaccessible = skippingInaccessibleCourses
            ? Set((warnings ?? []).compactMap { $0.item == "course" ? $0.itemid : nil }) : []
        let courseIDPresent = requested.subtracting(inaccessible).isSubset(of: Set(matching.map(\.id)))
        guard courseIDPresent,
              Set(matching.map(\.id)).count == matching.count,
              matching.allSatisfy({ course in course.assignments.allSatisfy { $0.course == course.id } }) else {
            throw MoodleUpcomingAssignmentResponseError(hasWarnings: warnings?.isEmpty == false,
                courseIDPresent: courseIDPresent, assignmentIDs: Set(courses.flatMap(\.assignments).map(\.id)))
        }
        // Warnings may concern unrelated permissions; validate the requested data itself.
        return matching.flatMap(\.assignments)
    }
}

struct MoodleUpcomingAssignmentResponseError: Error {
    let hasWarnings: Bool
    let courseIDPresent: Bool
    let assignmentIDs: Set<Int>
}
