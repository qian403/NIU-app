import Foundation
import Combine
import WebKit

/// 讀一個 acade 頁面並解析成 `Value`。資料只放在記憶體，不寫入磁碟，
/// 登出或換帳號時清掉；過期的回應不會覆蓋新的狀態。
@MainActor
final class ScholarshipPageModel<Value>: ObservableObject {
    typealias Loader = @MainActor @Sendable (_ account: String) async throws -> String

    @Published private(set) var value: Value?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var webView: WKWebView?
    @Published private(set) var stage = AcadePageLoadStage.connecting

    let target: URL
    private let prepare: String?
    private let extract: String
    private let decode: (String) throws -> Value
    private let currentSession: @MainActor @Sendable () -> String?
    private let currentAccount: @MainActor @Sendable () -> String?
    private let loader: Loader?
    private let makeReader: @MainActor () -> AcadePageReader

    private var task: Task<Void, Never>?
    private var reader: AcadePageReader?
    private var generation = UUID()
    private var sessionID: String?
    private var account = ""

    init(target: URL, prepare: String?, extract: String, decode: @escaping (String) throws -> Value,
         currentSession: @escaping @MainActor @Sendable () -> String? = { UserDefaults.standard.string(forKey: StorageKeys.authSessionID) },
         currentAccount: @escaping @MainActor @Sendable () -> String? = { UserDefaults.standard.string(forKey: "app.user.username") },
         loader: Loader? = nil,
         makeReader: @escaping @MainActor () -> AcadePageReader = { AcadePageReader() }) {
        self.target = target
        self.prepare = prepare
        self.extract = extract
        self.decode = decode
        self.currentSession = currentSession
        self.currentAccount = currentAccount
        self.loader = loader
        self.makeReader = makeReader
    }

    func loadIfNeeded() {
        if value == nil && !isLoading { refresh() }
    }

    /// 重新讀取時保留已讀到的資料，直到新資料解析成功。
    func refresh() {
        stopLoading()
        guard let session = currentSession(), let owner = currentAccount(), !owner.isEmpty else {
            value = nil
            errorMessage = "請先登入後再查詢"
            return
        }
        if sessionID != session || account.lowercased() != owner.lowercased() {
            value = nil
            updatedAt = nil
        }
        sessionID = session
        account = owner
        isLoading = true
        errorMessage = nil
        let operation = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let json = try await self.fetch()
                guard self.isCurrent(operation) else { return }
                let decoded = try self.decode(json)
                self.value = decoded
                self.updatedAt = Date()
            } catch {
                if self.isCurrent(operation), !(error is CancellationError) {
                    self.errorMessage = ScholarshipMessages.message(for: error)
                }
            }
            if self.isCurrent(operation) { self.isLoading = false; self.task = nil }
        }
    }

    func refreshAndWait() async {
        refresh()
        let operation = generation
        await withTaskCancellationHandler {
            await task?.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == operation else { return }
                self.stopLoading()
            }
        }
    }

    private func fetch() async throws -> String {
        if let loader { return try await loader(account) }
        let reader = makeReader()
        self.reader = reader
        webView = reader.webView
        stage = .connecting
        reader.onProgress = { [weak self, weak reader] stage in
            guard let self, let reader, self.reader === reader else { return }
            self.stage = stage
        }
        defer {
            if self.reader === reader {
                self.reader = nil
                webView = nil
            }
        }
        return try await reader.read(target: target, prepare: prepare, extract: extract, account: account)
    }

    /// 停止進行中的讀取，保留已讀到的資料（例如離開畫面時）。
    func stopLoading() {
        generation = UUID()
        task?.cancel()
        task = nil
        reader?.cancel()
        reader = nil
        webView = nil
        stage = .connecting
        isLoading = false
    }

    /// 登出或換帳號：停止工作並清除個人資料。
    func reset() {
        stopLoading()
        value = nil
        updatedAt = nil
        errorMessage = nil
        sessionID = nil
        account = ""
    }

    private func isCurrent(_ operation: UUID) -> Bool {
        !Task.isCancelled && generation == operation && sessionID != nil
            && sessionID == currentSession() && account.lowercased() == currentAccount()?.lowercased()
    }
}

typealias ScholarshipListModel = ScholarshipPageModel<[Scholarship]>
typealias ScholarshipRecordsModel = ScholarshipPageModel<[ScholarshipRecordRow]>

extension ScholarshipPageModel where Value == [Scholarship] {
    static func list(_ dependencies: ScholarshipDependencies, loader: Loader? = nil) -> ScholarshipListModel {
        ScholarshipListModel(target: ScholarshipEndpoint.list, prepare: nil,
                             extract: ScholarshipPageScript.listExtract,
                             decode: ScholarshipRules.decodeList,
                             currentSession: dependencies.currentSession, currentAccount: dependencies.currentAccount,
                             loader: loader)
    }
}

extension ScholarshipPageModel where Value == [ScholarshipRecordRow] {
    static func records(_ kind: ScholarshipRecordKind, _ dependencies: ScholarshipDependencies) -> ScholarshipRecordsModel {
        ScholarshipRecordsModel(target: kind.target,
                                prepare: ScholarshipPageScript.inFrames(ScholarshipPageScript.recordsPrepare),
                                extract: ScholarshipPageScript.inFrames(ScholarshipPageScript.recordsExtract),
                                decode: ScholarshipRecordRow.decode,
                                currentSession: dependencies.currentSession, currentAccount: dependencies.currentAccount,
                                loader: dependencies.recordsLoader(kind))
    }
}

/// 一份要在 App 內顯示的 PDF。
struct ScholarshipPDF: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let data: Data
}

/// 詳情頁的「相關辦法與檔案」：acade 檔案用校務登入下載後在 App 內顯示。
@MainActor
final class ScholarshipFileModel: ObservableObject {
    typealias Download = @MainActor @Sendable (_ url: URL, _ account: String) async throws -> Data

    @Published private(set) var opening: URL?
    @Published var pdf: ScholarshipPDF?
    @Published var errorMessage: String?

    private let dependencies: ScholarshipDependencies
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(dependencies: ScholarshipDependencies) {
        self.dependencies = dependencies
    }

    private func currentSession() -> String? { dependencies.currentSession() }
    private func currentAccount() -> String? { dependencies.currentAccount() }

    func open(_ link: Scholarship.Link) {
        guard opening == nil else { return }
        guard let session = currentSession(), let account = currentAccount(), !account.isEmpty else {
            errorMessage = "請先登入後再開啟校務系統的檔案"; return
        }
        opening = link.url
        errorMessage = nil
        let operation = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.dependencies.download(link.url, account)
                guard self.isCurrent(operation, session: session, account: account) else { return }
                self.pdf = ScholarshipPDF(title: link.label, data: data)
            } catch {
                if self.isCurrent(operation, session: session, account: account), !(error is CancellationError) {
                    self.errorMessage = ScholarshipMessages.fileMessage(for: error)
                }
            }
            if self.generation == operation { self.opening = nil; self.task = nil }
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        opening = nil
        pdf = nil
        errorMessage = nil
    }

    private func isCurrent(_ operation: UUID, session: String, account: String) -> Bool {
        !Task.isCancelled && generation == operation && currentSession() == session
            && currentAccount()?.lowercased() == account.lowercased()
    }

    static func liveDownload(_ url: URL, account: String) async throws -> Data {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return try await ScholarshipDownloadService(acadeEntry: { try await acadeEntry(account: account) })
            .download(url, cookies: cookies)
    }

    /// 新的 acade 入口；SSO token 被拒時經共用的重新登入更新一次。
    private static func acadeEntry(account: String) async throws -> URL {
        let guid: String
        do {
            guid = try await SSOGUIDBridge.requestGUID(account: account)
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            guard await SSOSessionService.shared.requestRefresh(force: true) else { throw ScholarshipError.sessionExpired }
            try Task.checkCancellation()
            guid = try await SSOGUIDBridge.requestGUID(account: account)
        }
        guard let url = SSOGUIDBridge.acadeLoginURL(guid: guid) else { throw ScholarshipError.invalidResponse }
        return url
    }
}

nonisolated enum ScholarshipMessages {
    static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost: return "目前無法連線，請連上網路後重試"
            case .timedOut: return "校方回應逾時，請稍後重試"
            case .cancelled: return "載入已取消，請重試"
            default: return "校方連線失敗，請稍後重試"
            }
        }
        switch error as? ScholarshipError {
        case .sessionExpired: return "校務登入已失效，請重試，或到設定重新登入"
        case .unavailable: return "校方頁面目前無法開啟，請稍後重試"
        default: return "校方回傳的資料無法辨識，請稍後重試"
        }
    }

    static func fileMessage(for error: Error) -> String {
        switch error as? ScholarshipError {
        case .notPDF: return "這個檔案不是 PDF，請到校務系統的獎助學金列表下載"
        case .tooLarge: return "檔案過大，請到校務系統的獎助學金列表下載"
        case .sessionExpired: return "校務登入已失效，請重試，或到設定重新登入"
        default:
            if error is URLError { return message(for: error) }
            return "無法開啟這個檔案，請到校務系統的獎助學金列表下載"
        }
    }
}
