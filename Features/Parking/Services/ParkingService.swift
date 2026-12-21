import Foundation

/// 讀取停車系統總覽，以及開啟校方停車網頁時要用的一次性入口。
@MainActor
protocol ParkingServing: AnyObject {
    func overview(account: String) async throws -> ParkingOverview
    func webEntry(account: String, path: String) async throws -> URL
}

@MainActor
final class ParkingService: ParkingServing {
    func overview(account: String) async throws -> ParkingOverview {
        let guid = try await Self.grantedGUID(account: account)
        try Task.checkCancellation()
        // 每次讀取都用新的 ephemeral session：pms_auth 只留在記憶體，讀完即丟，登出後不會殘留。
        let client = ParkingAPIClient()
        defer { client.close() }
        try await client.signIn(guid: guid)
        try Task.checkCancellation()
        return try await client.overview()
    }

    func webEntry(account: String, path: String) async throws -> URL {
        let guid = try await Self.grantedGUID(account: account)
        try Task.checkCancellation()
        guard let url = ParkingWebPolicy.entryURL(guid: guid, returnPath: path) else { throw ParkingError.invalidResponse }
        return url
    }

    /// 停車磚的 grant GUID；SSO token 被拒時透過共用的重新登入更新一次。
    private static func grantedGUID(account: String) async throws -> String {
        do {
            return try await SSOGUIDBridge.requestGrantedGUID(account: account, address: ParkingKind.portalAddress)
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            guard await SSOSessionService.shared.requestRefresh(force: true) else { throw ParkingError.sessionExpired }
            try Task.checkCancellation()
            return try await SSOGUIDBridge.requestGrantedGUID(account: account, address: ParkingKind.portalAddress)
        }
    }
}

/// `/ParkingV2/API` 的唯讀呼叫。登入只用 grant GUID 換來的 `pms_auth` cookie，
/// 不送 SSO token；cookie 存在這個 client 自己的 ephemeral session，不寫入磁碟、不和 WebView 共用。
nonisolated final class ParkingAPIClient: Sendable {
    static let origin = "https://ccsys1.niu.edu.tw"
    static let apiBase = origin + "/ParkingV2/API/"
    static let overviewPaths = [
        "parking/scooter-applications/me",
        "parking/scooter-applications/init",
        "parking/car/me",
        "parking/car-applications/init",
    ]

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: SchoolServerTrust.delegate, delegateQueue: nil)
    }

    /// session 會持有 delegate，用完要讓它失效。
    func close() { session.invalidateAndCancel() }

    static func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest? {
        guard let url = URL(string: apiBase + path) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setDeviceUserAgent()
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-TW,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin + "/ParkingV2/login", forHTTPHeaderField: "Referer")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func signIn(guid: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["guid": guid])
        guard let request = Self.request("auth/sso-exchange", method: "POST", body: body) else {
            throw ParkingError.invalidResponse
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            if Self.isUnknownAccount(data) { throw ParkingError.accountNotFound }
            throw ParkingError.server(status)
        }
        let cookies = session.configuration.httpCookieStorage?.cookies(for: request.url!) ?? []
        guard cookies.contains(where: { $0.name == "pms_auth" && !$0.value.isEmpty }) else {
            throw ParkingError.signInIncomplete
        }
    }

    static func isUnknownAccount(_ data: Data) -> Bool {
        let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String
        return code == "SSO_ACCOUNT_NOT_FOUND" || code == "USER_NOT_FOUND_IN_DB"
    }

    func overview() async throws -> ParkingOverview {
        async let scooter = get(Self.overviewPaths[0])
        async let scooterInit = get(Self.overviewPaths[1])
        async let car = get(Self.overviewPaths[2])
        async let carInit = get(Self.overviewPaths[3])
        let bodies = try await ["scooter": scooter, "scooterInit": scooterInit, "car": car, "carInit": carInit]
        var raw: [String: Any] = [:]
        for (key, data) in bodies {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ParkingError.invalidResponse
            }
            raw[key] = object
        }
        return ParkingOverview(raw: raw)
    }

    private func get(_ path: String) async throws -> Data {
        guard let request = Self.request(path) else { throw ParkingError.invalidResponse }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 401 || status == 403 { throw ParkingError.sessionExpired }
        guard status == 200 else { throw ParkingError.server(status) }
        return data
    }
}
