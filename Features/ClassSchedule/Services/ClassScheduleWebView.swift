import SwiftUI
import WebKit

// MARK: - Result type

enum ClassScheduleWebResult {
    case success([[String]])   // 2-D array of table cell texts
    case notAvailable(String)  // Portal message (e.g. "不開放查詢時間")
    case sessionExpired        // SSO session has expired
    case failure(String)       // Other errors
}

// MARK: - UIViewRepresentable wrapper

/// An invisible WKWebView that navigates SSO → academic system → schedule page,
/// extracts the schedule table and returns rows via `onResult`.
struct ClassScheduleWebView: UIViewRepresentable {

    let onResult: (ClassScheduleWebResult) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onResult: onResult)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()  // share cookies with SSO login
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.customUserAgent = DeviceUserAgent.safari

        context.coordinator.webView = wv

        // Kick off the modern bridge flow:
        //   1. Fetch a one-shot GUID with the stored JWT
        //   2. Load acade.niu.edu.tw/NIU/Login.aspx?GUID=<guid> which redirects
        //      to MainFrame.aspx and establishes the legacy ASP.NET session
        //   3. WKNavigationDelegate then drives the rest of the flow
        context.coordinator.startBridge()
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancel()
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {

        var onResult: ((ClassScheduleWebResult) -> Void)?
        weak var webView: WKWebView?

        private var step: Step = .waitForMainFrame
        private var bridgeTask: Task<Void, Never>?
        private var active = true   // set false after we call onResult once

        private enum Step {
            case getAcadeMain
            case waitForMainFrame
            case waitForSchedulePage
            case waitForTable
        }

        init(onResult: @escaping (ClassScheduleWebResult) -> Void) {
            self.onResult = onResult
        }

        func startBridge() {
            bridgeTask = Task { @MainActor [weak self] in
                let account = SSOTokenStore.shared.account
                    ?? LoginRepository.shared.getSavedCredentials()?.username ?? ""
                let guid = account.isEmpty ? nil : await SSOGUIDBridge.fetchGUID(account: account)
                guard !Task.isCancelled, let self, self.active,
                      let webView = self.webView else { return }
                guard let guid, let url = SSOGUIDBridge.acadeLoginURL(guid: guid) else {
                    self.finish(.sessionExpired)
                    return
                }
                webView.load(URLRequest(url: url))
            }
        }

        func cancel() {
            active = false
            bridgeTask?.cancel()
            bridgeTask = nil
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            onResult = nil
        }

        // MARK: WKNavigationDelegate

        // ccsys1 缺少交叉憑證，系統無法驗證時改用學校根憑證；其他連線照系統預設。
        func webView(
            _ webView: WKWebView,
            respondTo challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await SchoolServerTrust.respond(to: challenge)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard active else { return }
            let url = webView.url?.absoluteString ?? ""

            // Detect expired session → bounced to the modern Angular SSO page,
            // the legacy default page, or acade's TimeOut page
            if url.contains("ccsys1.niu.edu.tw/SSO") {
                finish(.sessionExpired)
                return
            }
            if url.contains("TimeOutPage.aspx") {
                finish(.sessionExpired)
                return
            }
            if url.contains("Default.aspx") && step != .getAcadeMain {
                finish(.sessionExpired)
                return
            }

            switch step {
            case .getAcadeMain:
                // We're on Std002 or were redirected to Default (not logged in)
                if url.contains("Default.aspx") {
                    finish(.sessionExpired)
                } else {
                    extractAcadeMainAndNavigate(webView: webView)
                }

            case .waitForMainFrame:
                if url.contains("MainFrame.aspx") {
                    step = .waitForSchedulePage
                    navigateToSchedulePage(webView: webView)
                }
                // Some SSO chains land directly on schedule page
                if url.contains("TKE2240_01.aspx") {
                    step = .waitForTable
                    clickQueryAndPoll(webView: webView)
                }

            case .waitForSchedulePage:
                if url.contains("TKE2240_01.aspx") {
                    step = .waitForTable
                    clickQueryAndPoll(webView: webView)
                }

            case .waitForTable:
                break   // handled by polling
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        /// A navigation replaced by a newer one is not a failure: WebKit reports it as cancelled,
        /// or as "frame load interrupted" (WebKitErrorDomain 102). The load timeout covers the rest.
        private func handleNavigationError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            finish(.failure("網路連線失敗：\(error.localizedDescription)"))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finish(.failure("課表網頁已中斷，請稍後再試"))
        }

        // MARK: WKUIDelegate – JS alerts

        func webView(_ webView: WKWebView,
                     runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            completionHandler()
            guard active else { return }
            if message.contains("不開放") {
                finish(.notAvailable(message))
            }
        }

        // MARK: - Navigation helpers

        private func extractAcadeMainAndNavigate(webView: WKWebView) {
            let js = """
            (function() {
                var el = document.getElementById(
                    'ctl00_ContentPlaceHolder1_RadListView1_ctrl0_HyperLink1');
                return el ? el.getAttribute('href') : null;
            })()
            """
            webView.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self = self, self.active else { return }

                guard let href = result as? String, !href.isEmpty else {
                    // The expected link element is absent. This most commonly
                    // means the SSO session is in a borderline-expired state:
                    // the portal served Std002 without redirecting to Default.aspx,
                    // but the page content isn't showing the logged-in view.
                    // Treat it as session expiry so the ViewModel can silently
                    // re-authenticate and retry.
                    self.finish(.sessionExpired)
                    return
                }

                let base = "https://ccsys.niu.edu.tw/SSO/"
                let fullURL: String
                if href.hasPrefix("http") {
                    fullURL = href
                } else {
                    let clean = href.hasPrefix("./") ? String(href.dropFirst(2)) : href
                    fullURL = base + clean
                }

                guard let url = URL(string: fullURL) else {
                    self.finish(.failure("無效的 SSO 連結"))
                    return
                }

                self.step = .waitForMainFrame
                DispatchQueue.main.async {
                    webView.load(URLRequest(url: url))
                }
            }
        }

        private func navigateToSchedulePage(webView: WKWebView) {
            guard let url = URL(string:
                "https://acade.niu.edu.tw/NIU/Application/TKE/TKE22/TKE2240_01.aspx")
            else { return }

            var req = URLRequest(url: url)
            req.setValue(
                "https://acade.niu.edu.tw/NIU/Application/TKE/TKE22/TKE2240_01.aspx",
                forHTTPHeaderField: "Referer")
            webView.load(req)
        }

        private func clickQueryAndPoll(webView: WKWebView) {
            webView.evaluateJavaScript(
                "document.querySelector('input#QUERY_BTN3')?.click();"
            ) { [weak self] _, _ in
                self?.pollForTable(webView: webView, attempt: 0)
            }
        }

        // Poll every 300 ms, up to 100 times (~30 s)
        private func pollForTable(webView: WKWebView, attempt: Int) {
            guard active else { return }
            guard attempt < 100 else {
                finish(.failure("課表載入逾時，請稍後再試"))
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak webView] in
                guard let self = self, let webView = webView, self.active else { return }

                let js = """
                (function() {
                    var t = document.getElementById('table2');
                    if (!t) return null;
                    var txt = t.innerText || '';
                    if (!txt.includes('星期')) return null;
                    var rows = [];
                    t.querySelectorAll('tr').forEach(function(row) {
                        var cells = [];
                        row.querySelectorAll('td, th').forEach(function(cell) {
                            cells.push(cell.innerText.trim());
                        });
                        rows.push(cells);
                    });
                    return JSON.stringify(rows);
                })()
                """

                webView.evaluateJavaScript(js) { [weak self] result, _ in
                    guard let self = self, self.active else { return }

                    if let jsonStr = result as? String, !jsonStr.isEmpty,
                       let data = jsonStr.data(using: .utf8),
                       let rows = try? JSONSerialization.jsonObject(with: data) as? [[String]] {
                        self.finish(.success(rows))
                    } else {
                        self.pollForTable(webView: webView, attempt: attempt + 1)
                    }
                }
            }
        }

        // MARK: - Finish

        fileprivate func finish(_ result: ClassScheduleWebResult) {
            guard active else { return }
            active = false
            DispatchQueue.main.async {
                self.onResult?(result)
                self.onResult = nil
            }
        }
    }
}
