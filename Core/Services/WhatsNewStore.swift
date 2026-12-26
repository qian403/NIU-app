import Foundation
import Combine

/// User-facing notes for one App Store version. Add a new entry at the top of
/// `ReleaseNotes.catalog` before releasing a version that should introduce itself.
struct ReleaseNotes: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let icon: String
        let title: String
        let detail: String
        var id: String { title }
    }

    let version: String
    let items: [Item]
    var id: String { version }

    /// Newest first. Patch releases with nothing worth announcing need no entry.
    static let catalog: [ReleaseNotes] = [
        ReleaseNotes(version: "1.11.0", items: [
            Item(icon: "house.fill", title: "首頁改版",
                 detail: "常用功能固定在最上方，下面直接看到今日課程和最近待繳的作業。原有功能都還在，「小工具」裡的功能也移到首頁分類中，往下滑就找得到。"),
            Item(icon: "calendar", title: "行事曆改版",
                 detail: "打開就停在今天，滑動清單時上方的月曆會跟著移動，可以一路看完整個學年度。"),
            Item(icon: "checkmark.shield.fill", title: "交作業更安心",
                 detail: "刪除、送出或取代檔案前會先確認，也會顯示學校的繳交聲明；逾期但還能補交的作業會清楚標示。"),
            Item(icon: "wrench.and.screwdriver.fill", title: "修正與改善",
                 detail: "即將截止不再重複列出同一份作業；課表載入過久會停止並可重試；獎助學金的深色模式恢復正常。")
        ]),
        ReleaseNotes(version: "1.10.0", items: [
            Item(icon: "rosette", title: "獎助學金",
                 detail: "在首頁查看學校公告的獎助學金，依受理狀態篩選；也能看自己的獎助學金申請、學雜費減免與就學貸款紀錄。"),
            Item(icon: "calendar.badge.plus", title: "選課試排",
                 detail: "查下學期每門課的時間、教室與學分，排出不衝堂的課表，用連結或 QR Code 分享給同學。"),
            Item(icon: "parkingsign.circle.fill", title: "停車位申請",
                 detail: "在首頁查看機車、汽車車位與申請進度，申請、續約與繳費單直接開啟學校停車系統；桌面小工具也能開啟。"),
            Item(icon: "megaphone.fill", title: "所有課程公告",
                 detail: "M 園區一次看所有課程的公告，可只看未讀；公告裡的連結可以點開，打開後會同步標為已讀。"),
            Item(icon: "clock.badge.exclamationmark", title: "截止時間一看就懂",
                 detail: "待繳作業寫出星期和幾點截止，旁邊標出還剩多久；逾期的作業分成「還能補交」和「已截止」。")
        ]),
        ReleaseNotes(version: "1.9.2", items: [
            Item(icon: "doc.richtext", title: "修正在學證明",
                 detail: "配合學校系統更新，可以再次查詢註冊狀態並取得在學證明 PDF。"),
            Item(icon: "qrcode", title: "圖書館通行碼更快",
                 detail: "短時間內再次開啟或切換門禁 QR Code 與借書條碼會立即顯示，也更少需要重新登入。")
        ]),
        ReleaseNotes(version: "1.9.1", items: [
            Item(icon: "location.fill", title: "快速點名在 App 內完成",
                 detail: "掃描後直接在 App 按「確認簽到」並等候結果；被抽中現場複核時會自動顯示複核碼。"),
            Item(icon: "qrcode", title: "修正圖書館通行碼",
                 detail: "配合學校更新，門禁 QR Code 與借書條碼可以正常顯示。"),
            Item(icon: "person.badge.key.fill", title: "校務登入更穩定",
                 detail: "配合學校 SSO 調整，登入與自動續期恢復正常。")
        ]),
        ReleaseNotes(version: "1.9.0", items: [
            Item(icon: "books.vertical.fill", title: "館藏查詢",
                 detail: "在首頁找圖書館的書，直接看在館本數、樓層和索書號，也能篩選實體館藏、出版年與語言。"),
            Item(icon: "person.badge.key.fill", title: "修正校務登入",
                 detail: "配合學校 SSO 改版恢復登入；需要人機驗證時會提示你點選驗證框。")
        ]),
        ReleaseNotes(version: "1.8.0", items: [
            Item(icon: "location.fill", title: "支援新版快速點名",
                 detail: "配合學校新的點名方式，可以掃描新版點名 QR Code，也支援 GPS 定位簽到。")
        ]),
        ReleaseNotes(version: "1.7.1", items: [
            Item(icon: "qrcode", title: "修正圖書館通行碼",
                 detail: "配合學校更新流程，門禁 QR Code 與借書條碼可以正常顯示；登入過期時會自動重新登入。")
        ]),
        ReleaseNotes(version: "1.7.0", items: [
            Item(icon: "person.2.fill", title: "課表好友",
                 detail: "掃 QR Code 加好友，看誰現在有空、誰在上課，還能揪團找出大家都有空的時段。"),
            Item(icon: "calendar", title: "整週課表顯示第幾週",
                 detail: "整週課表上方會顯示目前的學年度、學期與第幾週，寒暑假和預備週也會標示。"),
            Item(icon: "shippingbox.fill", title: "包裹查詢一次查完",
                 detail: "查詢時會同時取得未領取、已領取與退件紀錄，切換狀態不用再按一次查詢。"),
            Item(icon: "person.badge.key.fill", title: "修正校務系統登入失敗",
                 detail: "修正學校更換憑證後，登入校務系統出現「登入驗證未完成」或白畫面的問題；M 園區也能正常開啟。")
        ]),
        ReleaseNotes(version: "1.6.0", items: [
            Item(icon: "shippingbox.fill", title: "捷徑查詢郵件包裹",
                 detail: "新增「查詢校園郵件包裹」捷徑，可搭配自動化在有包裹時通知你；郵件與課表捷徑在鎖定時也能執行。"),
            Item(icon: "map.fill", title: "校園地圖新增平面圖",
                 detail: "新增人文管理學院及外文系 1F–4F 樓層平面圖，斜向樓梯的階梯線也更準確。")
        ]),
        ReleaseNotes(version: "1.5.0", items: [
            Item(icon: "map.fill", title: "校園地圖全面更新",
                 detail: "新增 17 棟大樓的樓層平面圖，改用原生手勢縮放與拖曳，也不會再拖出地圖範圍。"),
            Item(icon: "fork.knife", title: "新增「午餐吃什麼」",
                 detail: "不知道吃什麼時，讓 App 幫你挑一間。"),
            Item(icon: "person.badge.key.fill", title: "校務登入自動續期",
                 detail: "登入逾時會自動續期；需要校方驗證時，完成後就會自動登入。"),
            Item(icon: "chart.bar.doc.horizontal.fill", title: "歷年成績更穩定",
                 detail: "沒有成績時顯示空狀態，網路錯誤也不會再要求重新登入。")
        ])
    ]
}

/// Decides whether to introduce the installed version once after an update.
/// Fresh installs are not prompted; only notes newer than the last seen version are shown.
@MainActor
final class WhatsNewStore: ObservableObject {
    static let shared = WhatsNewStore()
    static let lastSeenVersionKey = "app.whatsNew.lastSeenVersion"
    /// Keys written by versions released before this feature. Any of them means the app
    /// was used before, so a missing last-seen version is an update rather than a fresh install.
    static let legacyUsageKeys = [
        StorageKeys.loginTime,
        StorageKeys.authSessionID,
        AppUpdateChecker.lastCheckKey,
        AppUpdateChecker.failureDateKey
    ]

    /// Notes for every unseen version up to the installed one, newest first.
    @Published private(set) var pendingNotes: [ReleaseNotes] = []
    let currentVersion: String
    let catalog: [ReleaseNotes]
    private let defaults: UserDefaults

    private convenience init() {
        self.init(
            defaults: .standard,
            currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            catalog: ReleaseNotes.catalog
        )
    }

    /// Evaluates immediately so the decision reads launch-time state, before other
    /// launch work (such as the daily update check) writes to the same defaults.
    init(defaults: UserDefaults, currentVersion: String, catalog: [ReleaseNotes]) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.catalog = catalog
        pendingNotes = Self.unseenNotes(defaults: defaults, currentVersion: currentVersion, catalog: catalog)
        // Fresh installs and versions without notes are recorded right away, so a later
        // update compares against this version instead of an older one.
        if pendingNotes.isEmpty { recordCurrentVersion() }
    }

    /// Notes for the installed version, for re-reading from Settings.
    var currentNotes: ReleaseNotes? {
        catalog.first { $0.version == currentVersion }
    }

    func markSeen() {
        pendingNotes = []
        recordCurrentVersion()
    }

    private func recordCurrentVersion() {
        let lastSeen = defaults.string(forKey: Self.lastSeenVersionKey)
        // Never move a valid record backwards, e.g. after installing an older TestFlight build.
        guard lastSeen.map({
            AppUpdateChecker.isNewer(currentVersion, than: $0) || !AppUpdateChecker.isNewer($0, than: "0")
        }) ?? true,
              AppUpdateChecker.isNewer(currentVersion, than: "0") else { return }
        defaults.set(currentVersion, forKey: Self.lastSeenVersionKey)
    }

    private static func unseenNotes(defaults: UserDefaults, currentVersion: String,
                                    catalog: [ReleaseNotes]) -> [ReleaseNotes] {
        guard AppUpdateChecker.isNewer(currentVersion, than: "0") else { return [] }
        let lastSeen: String
        if let stored = defaults.string(forKey: lastSeenVersionKey) {
            lastSeen = stored
        } else if legacyUsageKeys.contains(where: { defaults.object(forKey: $0) != nil }) {
            // Updated from a version that predates this record: introduce the installed version only.
            return catalog.filter { $0.version == currentVersion }
        } else {
            // Fresh install: nothing to introduce.
            return []
        }
        guard AppUpdateChecker.isNewer(currentVersion, than: lastSeen) else { return [] }
        return catalog
            .filter {
                AppUpdateChecker.isNewer($0.version, than: lastSeen)
                    && !AppUpdateChecker.isNewer($0.version, than: currentVersion)
            }
            .sorted { AppUpdateChecker.isNewer($0.version, than: $1.version) }
    }
}
