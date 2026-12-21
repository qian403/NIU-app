import AppIntents
import Combine
import Foundation

/// Shared by the app and extension; these links contain no student credentials.
enum CampusDestination: String, Hashable {
    case classSchedule = "class-schedule"
    case academicCalendar = "academic-calendar"
    case attendance
    case library
    case mail
    case moodle
    case parking

    var url: URL { URL(string: "niuapp://\(rawValue)")! }

    /// Public links shared with the Android app (`https://niu-life.app/open/<feature>`).
    /// `/download` and unknown paths only open the app. Query items added by social apps
    /// are ignored, never read.
    init?(universalLink url: URL) {
        guard url.scheme?.lowercased() == "https", url.host?.lowercased() == "niu-life.app",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        let segments = parts.last == "" ? Array(parts.dropLast()) : Array(parts)
        guard segments.count == 2, segments[0] == "open" else { return nil }
        switch segments[1] {
        case "schedule": self = .classSchedule
        case "calendar": self = .academicCalendar
        case "attendance": self = .attendance
        case "library": self = .library
        case "mail": self = .mail
        case "moodle": self = .moodle
        case "parking": self = .parking
        default: return nil
        }
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "niuapp",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/",
              let host = url.host?.lowercased() else { return nil }
        self.init(rawValue: host)
    }
}

@MainActor
final class CampusRouter: ObservableObject {
    static let shared = CampusRouter()

    struct Request: Identifiable {
        let id = UUID()
        let destination: CampusDestination
    }

    @Published var pendingRequest: Request?

    func open(_ destination: CampusDestination) {
        pendingRequest = Request(destination: destination)
    }
}

enum CampusQuickAction: String, AppEnum {
    case attendance
    case library
    case parking

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "校園快捷功能" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [.attendance: "快速點名", .library: "圖書館 QR Code", .parking: "停車位"]
    }

    var destination: CampusDestination {
        switch self {
        case .attendance: .attendance
        case .library: .library
        case .parking: .parking
        }
    }

    var title: String {
        switch self {
        case .attendance: "快速點名"
        case .library: "圖書館 QR Code"
        case .parking: "停車位"
        }
    }

    var symbol: String {
        switch self {
        case .attendance: "qrcode.viewfinder"
        case .library: "qrcode"
        case .parking: "parkingsign.circle"
        }
    }

    var subtitle: String {
        switch self {
        case .attendance: "開啟相機掃描點名"
        case .library: "開啟圖書館通行碼"
        case .parking: "車位與申請進度"
        }
    }
}

/// Target membership must include the app so the foreground intent uses its router.
struct OpenCampusIntent: OpenIntent {
    static var title: LocalizedStringResource { "開啟校園功能" }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground }
    /// iOS 18–25 have no supportedModes; iOS 26 reads supportedModes instead.
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "功能") var target: CampusQuickAction

    init() {}
    init(_ target: CampusQuickAction) { self.target = target }

    @MainActor
    func perform() async throws -> some IntentResult {
        CampusRouter.shared.open(target.destination)
        return .result()
    }
}
