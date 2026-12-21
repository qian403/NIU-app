import Foundation
import WebKit

nonisolated enum AcadePageLoadStage: Int, CaseIterable, Sendable {
    case connecting, signingIn, opening, reading

    var title: String {
        switch self {
        case .connecting: return "連接教務系統"
        case .signingIn: return "確認登入狀態"
        case .opening: return "開啟校務頁面"
        case .reading: return "讀取資料"
        }
    }
}

/// 用隱藏的 WebView 開一個 acade 頁面，等頁面準備好（`prepare` 回傳 true）後
/// 執行 `extract`，取得第一個字串結果。
///
/// 先沿用共用的 acade cookie；校方回報登入失效時才換 GUID，最多兩次 GUID、
/// 一次 SSO 更新，整體有逾時。每個 reader 只讀一次，讀完或取消就停止 WebView。
@MainActor
final class AcadePageReader: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    var onProgress: ((AcadePageLoadStage) -> Void)?

    private var continuation: CheckedContinuation<String, Error>?
    private var pollTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var bridgeTask: Task<Void, Never>?
    private var bridgeWatchdog: Task<Void, Never>?
    private var target: URL?
    private var prepare: String?
    private var extract = ""
    private var account = ""
    private var targetReady = false
    private var prepared = false
    private var targetLoads = 0
    private var bridgeAttempts = 0
    private var didRefreshSSO = false
    private var didRetryStalledBridge = false
    private var reportedStage: AcadePageLoadStage?
    private var navigationGeneration = UUID()

    private let refreshSSO: @MainActor () async -> Bool
    private let bridgeStallTimeout: Duration
    private let timeout: Duration
    private static let maxTargetLoads = 4

    init(webView: WKWebView? = nil,
         refreshSSO: @escaping @MainActor () async -> Bool = { await SSOSessionService.shared.requestRefresh(force: true) },
         bridgeStallTimeout: Duration = .seconds(15),
         timeout: Duration = .seconds(45)) {
        self.refreshSSO = refreshSSO
        self.bridgeStallTimeout = bridgeStallTimeout
        self.timeout = timeout
        if let webView {
            self.webView = webView
        } else {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 360, height: 640), configuration: config)
            self.webView.customUserAgent = DeviceUserAgent.safari
        }
        super.init()
        self.webView.navigationDelegate = self
    }

    func read(target: URL, prepare: String?, extract: String, account: String) async throws -> String {
        try Task.checkCancellation()
        guard continuation == nil, self.target == nil else { throw ScholarshipError.invalidResponse }
        self.target = target
        self.prepare = prepare
        self.extract = extract
        self.account = account
        report(.connecting)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                armTimeout()
                loadTarget()
                startPolling()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<String, Error>) {
        let waiting = continuation
        continuation = nil
        for task in [pollTask, timeoutTask, bridgeTask, bridgeWatchdog] { task?.cancel() }
        pollTask = nil
        timeoutTask = nil
        bridgeTask = nil
        bridgeWatchdog = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        onProgress = nil
        if waiting != nil, case .failure(let error) = result { trace("結束 code=\((error as NSError).code)") }
        waiting?.resume(with: result)
    }

    private func trace(_ event: String) {
        #if DEBUG
        // 只記路徑：Login.aspx 的 query 含一次性 GUID。
        print("[AcadePage] \(event)")
        #endif
    }

    private func report(_ stage: AcadePageLoadStage) {
        if let reportedStage, stage.rawValue <= reportedStage.rawValue { return }
        reportedStage = stage
        onProgress?(stage)
    }

    private func armTimeout() {
        timeoutTask?.cancel()
        let timeout = timeout
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(.failure(URLError(.timedOut)))
        }
    }

    private func isTarget(_ url: URL) -> Bool {
        guard let target else { return false }
        return url.host?.lowercased() == target.host?.lowercased()
            && url.path.lowercased() == target.path.lowercased()
    }

    /// 校方的「progcd」入口頁會把 mainFrame 導到 `_01`，直接載入 `_01` 即可。
    /// 同一網址最多要求幾次，避免頁面一直跳走時無限重載。
    private func loadTarget() {
        guard continuation != nil, let target else { return }
        guard targetLoads < Self.maxTargetLoads else { finish(.failure(ScholarshipError.unavailable)); return }
        targetLoads += 1
        targetReady = false
        prepared = false
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(ScholarshipEndpoint.mainFrame.absoluteString, forHTTPHeaderField: "Referer")
        webView.load(request)
    }

    private func startPolling() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard let self, self.continuation != nil else { return }
                guard self.targetReady, self.bridgeTask == nil else { continue }
                let generation = self.navigationGeneration
                do {
                    if let prepare = self.prepare, !self.prepared {
                        let ready = try await self.webView.evaluateJavaScript(prepare)
                        guard !Task.isCancelled, self.continuation != nil, self.navigationGeneration == generation else { continue }
                        // 準備腳本可能觸發整頁重載；重載後再確認一次。
                        guard ready as? Bool == true else { continue }
                        self.prepared = true
                    }
                    let value = try await self.webView.evaluateJavaScript(self.extract)
                    guard !Task.isCancelled, self.continuation != nil, self.navigationGeneration == generation else { continue }
                    if let json = value as? String, !json.isEmpty {
                        self.finish(.success(json)); return
                    }
                } catch {
                    // 換頁時 frame 可能被替換；在逾時內繼續嘗試。
                    if Task.isCancelled { return }
                }
            }
        }
    }

    private func refreshSSOOnce() async throws {
        didRefreshSSO = true
        timeoutTask?.cancel()
        timeoutTask = nil
        let refreshed = await refreshSSO()
        guard !Task.isCancelled, continuation != nil else { throw CancellationError() }
        guard refreshed else { throw ScholarshipError.sessionExpired }
        armTimeout()
    }

    private func connectUsingExistingSSO() {
        guard continuation != nil, bridgeTask == nil else { return }
        // GUID 登入後仍被導到登出頁，代表 SSO token 本身失效。
        let needsFreshSSO = bridgeAttempts > 0
        guard bridgeAttempts < 2, !(needsFreshSSO && didRefreshSSO) else {
            finish(.failure(ScholarshipError.sessionExpired)); return
        }
        startBridge(needsFreshSSO: needsFreshSSO)
    }

    private func startBridge(needsFreshSSO: Bool) {
        bridgeWatchdog?.cancel()
        bridgeWatchdog = nil
        navigationGeneration = UUID()
        targetReady = false
        prepared = false
        webView.stopLoading()
        report(.signingIn)
        bridgeTask = Task { [weak self] in
            guard let self else { return }
            do {
                if needsFreshSSO { try await self.refreshSSOOnce() }
                let guid: String
                do {
                    guid = try await SSOGUIDBridge.requestGUID(account: self.account)
                } catch let error as URLError where error.code == .userAuthenticationRequired && !self.didRefreshSSO {
                    guard !Task.isCancelled, self.continuation != nil else { return }
                    try await self.refreshSSOOnce()
                    guid = try await SSOGUIDBridge.requestGUID(account: self.account)
                }
                guard !Task.isCancelled, self.continuation != nil else { return }
                guard let url = SSOGUIDBridge.acadeLoginURL(guid: guid) else { throw ScholarshipError.invalidResponse }
                self.bridgeAttempts += 1
                self.bridgeTask = nil
                // 登入後重新計算目標頁的載入次數。
                self.targetLoads = 0
                self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
                self.watchBridge(generation: self.navigationGeneration)
            } catch {
                guard !Task.isCancelled, self.continuation != nil else { return }
                let expired = (error as? URLError)?.code == .userAuthenticationRequired
                    || error as? ScholarshipError == .sessionExpired
                self.finish(.failure(expired ? ScholarshipError.sessionExpired : error))
            }
        }
    }

    /// Login.aspx 偶爾完全沒有回應。GUID 只能用一次，所以停住時換新 GUID 重試一次。
    private func watchBridge(generation: UUID) {
        let timeout = bridgeStallTimeout
        bridgeWatchdog = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.continuation != nil, self.bridgeTask == nil,
                  self.navigationGeneration == generation else { return }
            self.bridgeWatchdog = nil
            guard !self.didRetryStalledBridge else { self.finish(.failure(URLError(.timedOut))); return }
            self.didRetryStalledBridge = true
            self.bridgeAttempts -= 1
            self.armTimeout()
            self.startBridge(needsFreshSSO: false)
        }
    }

    // ccsys1 缺少交叉憑證，系統無法驗證時改用學校根憑證；其他連線照系統預設。
    func webView(_ webView: WKWebView,
                 respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await SchoolServerTrust.respond(to: challenge)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard continuation != nil else { return }
        if bridgeWatchdog != nil {
            bridgeWatchdog?.cancel()
            bridgeWatchdog = nil
        }
        if let url = webView.url, isTarget(url) {
            // 目標頁整頁重載（例如查詢後）時，等 didFinish 再讀。
            targetReady = false
        } else if reportedStage == .connecting {
            report(.signingIn)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard continuation != nil, bridgeTask == nil, let url = webView.url else { return }
        trace("已載入 path=\(url.path)")
        if SSOGUIDBridge.isSessionExpiredURL(url) {
            connectUsingExistingSSO()
        } else if isTarget(url) {
            targetReady = true
            report(.opening)
            report(.reading)
        } else if Self.isPendingGUIDLogin(url) || url.absoluteString == "about:blank" {
            // Login.aspx?GUID 可能在轉址前就完成載入。
            return
        } else if ScholarshipEndpoint.allowsPageNavigation(url) {
            report(.opening)
            loadTarget()
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        let isMainFrame = action.targetFrame?.isMainFrame != false
        if isMainFrame, SSOGUIDBridge.isSessionExpiredURL(url) {
            trace("登入失效 path=\(url.path)")
            decisionHandler(.cancel)
            connectUsingExistingSSO()
            return
        }
        // MainFrame 會預載隱藏的 TimeoutPage；子 frame 的登入頁不代表目前查詢失效。
        let allowed = ScholarshipEndpoint.allowsPageNavigation(url)
        decisionHandler(allowed ? .allow : .cancel)
        if !allowed, isMainFrame { finish(.failure(ScholarshipError.invalidResponse)) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        let nsError = error as NSError
        // WebKit 的取消載入（含換頁、frame 替換）不是使用者看到的失敗。
        guard nsError.domain != NSURLErrorDomain || nsError.code != NSURLErrorCancelled else { return }
        guard nsError.domain != "WebKitErrorDomain" || nsError.code != 102 else { return }
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(ScholarshipError.invalidResponse))
    }

    static func isPendingGUIDLogin(_ url: URL) -> Bool {
        url.host?.lowercased() == "acade.niu.edu.tw" && url.path.lowercased().hasSuffix("/login.aspx")
            && ScholarshipEndpoint.hasGUID(url)
    }
}
