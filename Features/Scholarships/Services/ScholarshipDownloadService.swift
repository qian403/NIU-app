import Foundation

/// 下載 acade 上要登入才能取得的檔案（如 `downloadFile.aspx`）。
///
/// 每次下載用自己的 ephemeral session：只帶 acade／ccsys 的 cookie，不寫入磁碟快取；
/// 轉址逐一手動處理，每一跳都必須是 acade 或 ccsys 的 https。現有登入無效時，
/// 才取一次新的 GUID 登入 acade 後重試。
nonisolated final class ScholarshipDownloadService: NSObject, URLSessionTaskDelegate, Sendable {
    typealias AcadeEntry = @MainActor @Sendable () async throws -> URL

    private let acadeEntry: AcadeEntry
    private let configuration: @Sendable () -> URLSessionConfiguration
    static let maxHops = 6

    init(acadeEntry: @escaping AcadeEntry,
         configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.acadeEntry = acadeEntry
        self.configuration = configuration
    }

    @concurrent func download(_ url: URL, cookies: [HTTPCookie]) async throws -> Data {
        guard ScholarshipEndpoint.allowsDownloadHop(url) else { throw ScholarshipError.invalidResponse }
        let config = configuration()
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.httpCookieAcceptPolicy = .always
        for cookie in cookies where ScholarshipEndpoint.isCookieDomain(cookie.domain) {
            config.httpCookieStorage?.setCookie(cookie)
        }
        config.useDeviceUserAgent()
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var result = try await get(url, in: session)
        if !result.isPDF {
            // 沿用的登入失效（被導到登入或逾時頁）才花一個新的 GUID。
            guard result.isSignedOut else { throw ScholarshipError.notPDF }
            let entry = try await acadeEntry()
            guard ScholarshipEndpoint.allowsDownloadHop(entry) else { throw ScholarshipError.invalidResponse }
            _ = try await get(entry, in: session)
            result = try await get(url, in: session)
            if result.isSignedOut { throw ScholarshipError.sessionExpired }
            guard result.isPDF else { throw ScholarshipError.notPDF }
        }
        return result.data
    }

    private struct Fetched {
        let data: Data
        let isPDF: Bool
        let isSignedOut: Bool
    }

    private func get(_ start: URL, in session: URLSession) async throws -> Fetched {
        var url = start
        for _ in 0..<Self.maxHops {
            try Task.checkCancellation()
            guard ScholarshipEndpoint.allowsDownloadHop(url) else { throw ScholarshipError.invalidResponse }
            if ScholarshipEndpoint.isSignInPage(url) {
                return Fetched(data: Data(), isPDF: false, isSignedOut: true)
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("application/pdf,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw ScholarshipError.invalidResponse }
            if let fields = http.allHeaderFields as? [String: String] {
                for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                where ScholarshipEndpoint.isCookieDomain(cookie.domain) || cookie.domain.isEmpty {
                    session.configuration.httpCookieStorage?.setCookie(cookie)
                }
            }
            if let next = try Self.nextHop(from: url, status: http.statusCode, location: http.value(forHTTPHeaderField: "Location")) {
                bytes.task.cancel()
                url = next
                continue
            }
            guard http.statusCode < 400 else {
                bytes.task.cancel()
                if http.statusCode == 401 { return Fetched(data: Data(), isPDF: false, isSignedOut: true) }
                throw ScholarshipError.unavailable
            }
            guard response.expectedContentLength <= ScholarshipEndpoint.downloadSizeLimit else {
                bytes.task.cancel()
                throw ScholarshipError.tooLarge
            }
            let mime = http.mimeType?.lowercased()
            // HTML 等其他內容只讀前段，夠判斷是不是登入頁即可。
            let limit = mime == "application/pdf" ? ScholarshipEndpoint.downloadSizeLimit : 64 * 1024
            var data = Data()
            for try await byte in bytes {
                if data.count >= limit {
                    if mime == "application/pdf" { throw ScholarshipError.tooLarge }
                    break
                }
                data.append(byte)
            }
            try Task.checkCancellation()
            let isPDF = ScholarshipEndpoint.isPDF(status: http.statusCode, mimeType: mime, data: data)
            return Fetched(data: isPDF ? data : Data(), isPDF: isPDF, isSignedOut: !isPDF && Self.looksSignedOut(data))
        }
        throw ScholarshipError.invalidResponse
    }

    /// 3xx 的下一跳；不是轉址回傳 nil。轉到 acade／ccsys 以外或非 https 一律拒絕。
    static func nextHop(from url: URL, status: Int, location: String?) throws -> URL? {
        guard (300..<400).contains(status) else { return nil }
        guard let location, let next = URL(string: location, relativeTo: url)?.absoluteURL,
              ScholarshipEndpoint.allowsDownloadHop(next) else { throw ScholarshipError.invalidResponse }
        return next
    }

    /// 校方登入逾時頁會以 200 回傳；從頁面內容辨識。
    static func looksSignedOut(_ data: Data) -> Bool {
        let html = String(decoding: data.prefix(64 * 1024), as: UTF8.self).lowercased()
        return html.contains("timeoutpage.aspx") || html.contains("/niu/default.aspx") || html.contains("/niu/login.aspx")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // 轉址由 get(_:in:) 逐一檢查後再送出。
        completionHandler(nil)
    }

    // ccsys 缺少交叉憑證時改用學校根憑證；其他連線照系統預設。
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        SchoolServerTrust.handle(challenge)
    }
}
