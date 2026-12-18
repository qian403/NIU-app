import Foundation
import UIKit

enum LibraryCodeKind: String, CaseIterable, Identifiable {
    case entrance
    case borrowing

    var id: Self { self }
    var title: String { self == .entrance ? "門禁 QR Code" : "借書條碼" }
}

/// Mirrors the student portal's LibraryService. Codes stay in memory and are
/// requested only for the signed-in AppState user. The school's QRCode API
/// takes a short-lived ticket traded for the ccsys1 SSO cookie token; the token is
/// used only when it belongs to that user and is never logged.
///
/// One shared instance keeps the connection, the ticket and the codes of the
/// current login, so switching codes or reopening the page within the portal's
/// five-minute refresh shows the code immediately.
@MainActor
final class LibraryCodeService {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    static let shared = LibraryCodeService()

    /// The portal replaces its codes every 300 seconds.
    static let codeLifetime: TimeInterval = 300
    /// Tickets last about two minutes; stop reusing one well before that.
    static let ticketLifetime: TimeInterval = 90
    /// With more time than this left on the SSO token, renew it alongside the
    /// request instead of before it.
    static let blockingRenewalMargin: TimeInterval = 120

    struct Code {
        let image: UIImage
        let fetchedAt: Date
    }

    private struct CodeKey: Hashable {
        let account: String
        let kind: LibraryCodeKind
        /// Changes on every login and logout, so codes never outlive their session.
        let session: Int
    }

    private struct Ticket {
        let value: String
        let token: String
        let issuedAt: Date
    }

    private struct PendingTicket {
        let id: UUID
        let token: String
        let task: Task<String?, Error>
    }

    private let baseURL = URL(string: "https://sso.niu.edu.tw/QRCode/")!
    private let transport: Transport
    private let now: () -> Date
    private var codes: [CodeKey: Code] = [:]
    private var pendingCodes: [CodeKey: (id: UUID, task: Task<Code, Error>)] = [:]
    private var ticket: Ticket?
    private var pendingTicket: PendingTicket?

    init(transport: Transport? = nil, now: @escaping () -> Date = Date.init) {
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 40
            configuration.useDeviceUserAgent()
            let session = URLSession(configuration: configuration)
            // ccsys1 may need the school's extra root certificate.
            self.transport = { try await session.data(for: $0, delegate: SchoolServerTrust.delegate) }
        }
        self.now = now
    }

    /// Drops every code, ticket and request of the previous login.
    func reset() {
        pendingCodes.values.forEach { $0.task.cancel() }
        pendingCodes = [:]
        pendingTicket?.task.cancel()
        pendingTicket = nil
        codes = [:]
        ticket = nil
    }

    /// A code of this login that the portal would still be showing.
    func cachedCode(for kind: LibraryCodeKind, account: String) -> Code? {
        guard let key = key(kind, account) else { return nil }
        purgeOtherSessions(key.session)
        guard let code = codes[key], isCurrent(code.fetchedAt) else { return nil }
        return code
    }

    /// Returns the cached code unless `reload`, joining a request already running.
    func code(for kind: LibraryCodeKind, account: String, reload: Bool = false) async throws -> Code {
        guard let key = key(kind, account) else { throw LibraryCodeError.missingAccount }
        if !reload, let code = cachedCode(for: kind, account: account) { return code }
        if let pending = pendingCodes[key] { return try await pending.task.value }

        let id = UUID()
        let task = Task { try await self.fetchCode(kind, account: key.account) }
        pendingCodes[key] = (id, task)
        defer { if pendingCodes[key]?.id == id { pendingCodes[key] = nil } }
        let code = try await task.value
        // Login or logout replaced the session while this request ran.
        guard SSOTokenRenewer.shared.sessionGeneration == key.session else { throw CancellationError() }
        codes[key] = code
        return code
    }

    /// Loads a code in the background so switching to it shows it immediately.
    func prefetch(_ kind: LibraryCodeKind, account: String) {
        guard cachedCode(for: kind, account: account) == nil,
              let key = key(kind, account), pendingCodes[key] == nil else { return }
        Task { _ = try? await self.code(for: kind, account: account) }
    }

    private func key(_ kind: LibraryCodeKind, _ account: String) -> CodeKey? {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !account.isEmpty else { return nil }
        return CodeKey(account: account, kind: kind, session: SSOTokenRenewer.shared.sessionGeneration)
    }

    private func purgeOtherSessions(_ session: Int) {
        guard codes.keys.contains(where: { $0.session != session }) else { return }
        codes = codes.filter { $0.key.session == session }
    }

    /// Fresh enough for the portal and issued today in Taiwan.
    private func isCurrent(_ date: Date) -> Bool {
        let age = now().timeIntervalSince(date)
        return age >= 0 && age < Self.codeLifetime && Self.taipei.isDate(date, inSameDayAs: now())
    }

    private static let taipei: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()

    private func fetchCode(_ kind: LibraryCodeKind, account: String) async throws -> Code {
        // A code issued just before midnight may finish downloading on the
        // following day; that one is discarded and today's code requested once.
        for _ in 0..<2 {
            let startedAt = now()
            let image = try await image(for: kind, account: account)
            if Self.taipei.isDate(startedAt, inSameDayAs: now()) {
                return Code(image: image, fetchedAt: now())
            }
        }
        throw LibraryCodeError.invalidResponse
    }

    private func image(for kind: LibraryCodeKind, account: String) async throws -> UIImage {
        let data: Data
        switch kind {
        case .entrance:
            let response = try await post("Number/", body: ["role": "student", "acnt": account], account: account)
            struct NumberResponse: Decodable { let no: String }
            guard let number = try? JSONDecoder().decode(NumberResponse.self, from: response),
                  !number.no.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LibraryCodeError.invalidResponse
            }
            let validationURL = baseURL.appendingPathComponent("Validate").appendingPathComponent(number.no)
            var components = URLComponents(url: baseURL.appendingPathComponent("Create"), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "u", value: validationURL.absoluteString)]
            guard let imageURL = components.url else { throw LibraryCodeError.invalidResponse }
            data = try await send(URLRequest(url: imageURL))
        case .borrowing:
            data = try await post("Create/Barcode", body: ["ou": "student", "acnt": account], account: account)
        }

        try Task.checkCancellation()
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            throw LibraryCodeError.invalidResponse
        }
        return image
    }

    /// Like the app's other SSO features, a missing or rejected token triggers
    /// one background re-login with the saved credentials before giving up.
    private func post(_ path: String, body: [String: String], account: String) async throws -> Data {
        do {
            return try await authorizedPost(path, body: body, account: account)
        } catch LibraryCodeError.loginRequired {
            try Task.checkCancellation()
            print("[LibraryCode] SSO 登入失效，背景更新登入")
            guard await SSOSessionService.shared.requestRefresh(force: true) else {
                throw LibraryCodeError.loginRequired
            }
            try Task.checkCancellation()
            return try await authorizedPost(path, body: body, account: account)
        }
    }

    /// Renews a token close to expiry. While it still has a while to go, the
    /// request uses it right away and renewal runs alongside.
    private func renewIfNeeded(_ renewer: SSOTokenRenewer) async {
        let store = SSOTokenStore.shared
        guard store.needsRenewal else { return }
        if let expiration = store.expiration,
           expiration.timeIntervalSince(now()) > Self.blockingRenewalMargin {
            Task { _ = await renewer.renewIfNeeded() }
        } else {
            _ = await renewer.renewIfNeeded()
        }
    }

    private func authorizedPost(_ path: String, body: [String: String], account: String) async throws -> Data {
        let renewer = SSOTokenRenewer.shared
        for attempt in 0..<2 {
            let generation = renewer.sessionGeneration
            if attempt == 0 {
                await renewIfNeeded(renewer)
            } else if !(await renewer.renew()) {
                try Task.checkCancellation()
                // A rejected renewal clears the stored token; anything else is transient.
                throw SSOTokenStore.shared.token == nil ? LibraryCodeError.loginRequired : LibraryCodeError.unavailable
            }
            try Task.checkCancellation()
            // Login or logout replaced the session while renewing.
            guard renewer.sessionGeneration == generation else { throw CancellationError() }
            // Never pair another account's token with this account's code request.
            guard let token = SSOTokenStore.shared.token,
                  SSOTokenStore.shared.account?.lowercased() == account else {
                print("[LibraryCode] 無可用的 SSO token（未儲存或帳號不符）")
                throw LibraryCodeError.loginRequired
            }

            // A rejected ticket is replaced once; only a rejected SSO token is renewed.
            for fresh in [false, true] {
                // The QRCode API takes a short-lived ticket, not the SSO token itself.
                guard let ticket = try await qrCodeTicket(token: token, fresh: fresh) else { break }

                var request = URLRequest(url: baseURL.appendingPathComponent(path))
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
                request.setValue("Bearer \(ticket)", forHTTPHeaderField: "Authorization")
                // Header parity with the portal page that calls this API.
                request.setValue(Self.portalOrigin, forHTTPHeaderField: "Origin")
                request.setValue(Self.portalOrigin + "/", forHTTPHeaderField: "Referer")
                request.httpBody = try JSONEncoder().encode(body)

                let (data, status) = try await perform(request)
                // Path and status only; never the token, account or response body.
                print("[LibraryCode] POST \(path) attempt=\(attempt) fresh=\(fresh) status=\(status)")
                if status == 401 || status == 403 {
                    if self.ticket?.value == ticket { self.ticket = nil }
                    continue
                }
                guard (200..<300).contains(status) else { throw LibraryCodeError.unavailable }
                return data
            }
        }
        throw LibraryCodeError.loginRequired
    }

    private static let portalOrigin = "https://ccsys1.niu.edu.tw"

    /// Reuses this token's ticket while it is young; concurrent callers share
    /// one request. Returns nil when the school rejects the token.
    private func qrCodeTicket(token: String, fresh: Bool) async throws -> String? {
        if !fresh, let ticket, ticket.token == token,
           now().timeIntervalSince(ticket.issuedAt) < Self.ticketLifetime {
            return ticket.value
        }
        if let pendingTicket, pendingTicket.token == token {
            return try await pendingTicket.task.value
        }
        let id = UUID()
        let issuedAt = now()
        let task = Task { try await self.requestTicket(token: token) }
        pendingTicket = PendingTicket(id: id, token: token, task: task)
        defer { if pendingTicket?.id == id { pendingTicket = nil } }
        guard let value = try await task.value else {
            if ticket?.token == token { ticket = nil }
            return nil
        }
        ticket = Ticket(value: value, token: token, issuedAt: issuedAt)
        return value
    }

    /// Trades the SSO token (sent as the portal's own cookie) for the ticket the
    /// QRCode API accepts, valid for about two minutes.
    private func requestTicket(token: String) async throws -> String? {
        var request = URLRequest(url: URL(string: Self.portalOrigin + "/SSO/API/Authorization/qrcode-ticket")!)
        request.httpMethod = "POST"
        SchoolServerTrust.applyBrowserHeaders(to: &request, token: token)
        // The portal marks every API call as cookie-authenticated.
        request.setValue("cookie", forHTTPHeaderField: "X-Auth-Transport")
        // IIS answers 411 to a POST without a length; an empty body sends Content-Length: 0.
        request.httpBody = Data()

        let (data, status) = try await perform(request)
        // Path and status only; never the token or ticket.
        print("[LibraryCode] POST qrcode-ticket status=\(status)")
        if status == 401 || status == 403 { return nil }
        guard (200..<300).contains(status) else { throw LibraryCodeError.unavailable }

        struct TicketResponse: Decodable {
            let ticket: String?
            private enum CodingKeys: String, CodingKey { case upper = "Ticket", lower = "ticket" }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                ticket = (try? container.decode(String.self, forKey: .upper))
                    ?? (try? container.decode(String.self, forKey: .lower))
            }
        }
        guard let ticket = (try? JSONDecoder().decode(TicketResponse.self, from: data))?.ticket?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !ticket.isEmpty else {
            throw LibraryCodeError.invalidResponse
        }
        return ticket
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await perform(request)
        guard (200..<300).contains(status) else { throw LibraryCodeError.unavailable }
        return data
    }

    private func perform(_ request: URLRequest) async throws -> (Data, Int) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            // Error descriptions can contain the request URL; log the code only.
            print("[LibraryCode] \(request.url?.path ?? "") 連線失敗 code=\((error as NSError).code)")
            throw error
        }
        try Task.checkCancellation()
        return (data, (response as? HTTPURLResponse)?.statusCode ?? -1)
    }
}

enum LibraryCodeError: LocalizedError {
    case missingAccount
    case invalidResponse
    case unavailable
    case loginRequired

    var errorDescription: String? {
        switch self {
        case .missingAccount: return "請先登入，再開啟圖書館通行碼。"
        case .invalidResponse: return "學校暫時未提供有效圖碼，請稍後重新整理。"
        case .unavailable: return "目前無法取得圖書館通行碼，請稍後再試。"
        case .loginRequired: return "登入狀態已過期，請重新登入後再開啟圖書館通行碼。"
        }
    }
}
