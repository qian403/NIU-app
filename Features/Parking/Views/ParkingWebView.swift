import SwiftUI
import WebKit

/// 登入後的校方停車網頁。每次開啟都向 SSO 換一個新的 grant GUID，
/// 交給 `ParkingV2/login`，網頁自己換成登入狀態後導到要去的頁面。
struct ParkingWebScreen: View {
    let page: ParkingWebPage
    let entry: () async throws -> URL

    @State private var url: URL?
    @State private var errorMessage: String?
    @State private var progress = 0.0
    @State private var failure: String?
    @State private var printer: ParkingWebController?

    var body: some View {
        VStack(spacing: 0) {
            if let url {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .opacity(progress < 1 ? 1 : 0)
                    .accessibilityHidden(progress >= 1)
                if let failure {
                    ParkingBanner(message: failure, tone: .error)
                        .padding(Theme.Spacing.medium)
                }
                ParkingWebContainer(url: url, progress: $progress, failure: $failure, controller: $printer)
            } else if let errorMessage {
                VStack(spacing: Theme.Spacing.medium) {
                    Text("無法開啟停車系統").font(.headline)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重試") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                }
                .padding(Theme.Spacing.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("正在連線")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let printer, url != nil, page.title.hasSuffix("繳費單") {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { printer.print() } label: { Image(systemName: "printer") }
                        .accessibilityLabel("列印或儲存為 PDF")
                }
            }
        }
        // 離開畫面時自動取消，不會把舊的入口帶到新的頁面。
        .task { await load() }
    }

    private func load() async {
        errorMessage = nil
        do {
            let next = try await entry()
            try Task.checkCancellation()
            url = next
        } catch {
            guard !ParkingViewModel.isCancellation(error) else { return }
            errorMessage = ParkingViewModel.message(for: error)
        }
    }
}

/// 讓工具列的列印按鈕拿到目前的 WebView。
@MainActor
final class ParkingWebController {
    weak var webView: WKWebView?

    func print() {
        guard let webView else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.outputType = .general
        info.jobName = webView.title ?? "停車系統"
        controller.printInfo = info
        controller.printFormatter = webView.viewPrintFormatter()
        controller.present(animated: true)
    }
}

private struct ParkingWebContainer: UIViewRepresentable {
    let url: URL
    @Binding var progress: Double
    @Binding var failure: String?
    @Binding var controller: ParkingWebController?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // 每次都是全新、不落地的網站資料：cookie 不會留到下一次，也不會被別的帳號看到。
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = DeviceUserAgent.safari
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.observe(webView)
        let printer = ParkingWebController()
        printer.webView = webView
        DispatchQueue.main.async { controller = printer }
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.observation = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: ParkingWebContainer
        var observation: NSKeyValueObservation?

        init(_ parent: ParkingWebContainer) { self.parent = parent }

        func observe(_ webView: WKWebView) {
            observation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let value = view.estimatedProgress
                // KVO 回呼不在主執行緒保證內；Task 自帶 weak 擷取，不共用外層可變的 self。
                Task { @MainActor [weak self] in self?.parent.progress = value }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction)
            async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if navigationAction.targetFrame?.isMainFrame != false, ParkingWebPolicy.isSSOLogin(url) {
                parent.failure = "停車系統的登入已失效，返回後再開啟一次。"
                return .cancel
            }
            switch ParkingWebPolicy.decision(for: url, userInitiated: navigationAction.navigationType == .linkActivated) {
            case .allow: return .allow
            case .openExternally:
                await UIApplication.shared.open(url)
                return .cancel
            case .cancel: return .cancel
            }
        }

        /// `target=_blank` 的站內連結在同一個畫面開啟，站外交給系統瀏覽器。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            switch ParkingWebPolicy.decision(for: url, userInitiated: true) {
            case .allow where ParkingWebPolicy.isAllowed(url): webView.load(navigationAction.request)
            case .openExternally: UIApplication.shared.open(url)
            default: break
            }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.failure = nil
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge)
            async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            await SchoolServerTrust.respond(to: challenge)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.reload()
        }

        // WKWebView 沒有 UI delegate 處理時，網頁的 alert() 不會顯示、confirm() 一律回 false，
        // 「同意」「送出」這類先跳確認框的按鈕就會看起來按不下去。只處理停車系統自己的頁面。
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async {
            guard ParkingWebPolicy.isAllowed(frame.request.url ?? webView.url ?? URL(fileURLWithPath: "/")) else { return }
            _ = await present(message: message, from: webView, cancellable: false)
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async -> Bool {
            guard ParkingWebPolicy.isAllowed(frame.request.url ?? webView.url ?? URL(fileURLWithPath: "/")) else { return false }
            return await present(message: message, from: webView, cancellable: true)
        }

        private func present(message: String, from webView: WKWebView, cancellable: Bool) async -> Bool {
            guard var top = webView.window?.rootViewController else { return false }
            while let next = top.presentedViewController { top = next }
            let presenter = top
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                if cancellable {
                    alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in continuation.resume(returning: false) })
                }
                alert.addAction(UIAlertAction(title: "確定", style: .default) { _ in continuation.resume(returning: true) })
                presenter.present(alert, animated: true)
            }
        }

        private func report(_ error: Error) {
            let error = error as NSError
            // 取消載入（含政策擋下的導覽）不算失敗。
            if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
            if error.domain == WKError.errorDomain, error.code == 102 { return }
            parent.failure = error.domain == NSURLErrorDomain
                && [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost].contains(error.code)
                ? "目前無法連線，請連上網路後重試。" : "網頁載入失敗，返回後再試一次。"
        }
    }
}
