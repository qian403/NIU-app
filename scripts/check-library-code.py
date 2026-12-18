#!/usr/bin/env python3
"""Exercise the production library code service with a scripted transport and
synthetic tokens. No Keychain, account or network is used.
Usage: python3 scripts/check-library-code.py
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
service = (root / "Features/Library/LibraryCodeService.swift").read_text()
# Run on macOS: NSImage offers the same init(data:) and size the service uses.
service = service.replace("import UIKit", "import AppKit\ntypealias UIImage = NSImage")

fixture = r'''
@MainActor final class SSOTokenStore {
    static let shared = SSOTokenStore()
    var token: String? = "token-1"
    var account: String? = "t0000001"
    var expiration: Date? = Date().addingTimeInterval(3 * 3600)
    var needsRenewal: Bool { expiration.map { $0.timeIntervalSinceNow < 3600 } ?? false }
}
@MainActor final class SSOTokenRenewer {
    static let shared = SSOTokenRenewer()
    var sessionGeneration = 0
    var renewCalls = 0
    var backgroundCalls = 0
    var backgroundFinished = false
    var held: CheckedContinuation<Void, Never>?
    var holdRenewal = false
    func renewIfNeeded() async -> Bool {
        backgroundCalls += 1
        if holdRenewal { await withCheckedContinuation { held = $0 } }
        SSOTokenStore.shared.token = "token-renewed"
        SSOTokenStore.shared.expiration = Date().addingTimeInterval(3 * 3600)
        backgroundFinished = true
        return true
    }
    func renew() async -> Bool {
        renewCalls += 1
        SSOTokenStore.shared.token = "token-\(renewCalls + 1)"
        return true
    }
}
@MainActor final class SSOSessionService {
    static let shared = SSOSessionService()
    var refreshCalls = 0
    func requestRefresh(force: Bool) async -> Bool { refreshCalls += 1; return false }
}
enum SchoolServerTrust {
    static let delegate: URLSessionTaskDelegate? = nil
    static func applyBrowserHeaders(to request: inout URLRequest, token: String) {
        request.setValue("niu_sso_at=\(token)", forHTTPHeaderField: "Cookie")
    }
}
extension URLSessionConfiguration { func useDeviceUserAgent() {} }

let png: Data = {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}()

@MainActor final class Server {
    var counts: [String: Int] = [:]
    var tickets: [String] = []
    var ticketTokens: [String] = []
    /// Status for the next requests to a path; later requests answer 200.
    var scripted: [String: [Int]] = [:]
    var transportHeader: String?
    var ticketSerial = 0
    func count(_ path: String) -> Int { counts[path, default: 0] }
    func handle(_ request: URLRequest) async -> (Data, URLResponse) {
        let url = request.url!
        let path = url.path
        counts[path, default: 0] += 1
        await Task.yield()
        let status = scripted[path].flatMap { $0.isEmpty ? nil : $0 }.map { _ in scripted[path]!.removeFirst() } ?? 200
        let body: Data
        switch path {
        case "/SSO/API/Authorization/qrcode-ticket":
            transportHeader = request.value(forHTTPHeaderField: "X-Auth-Transport")
            ticketTokens.append(request.value(forHTTPHeaderField: "Cookie") ?? "")
            ticketSerial += 1
            body = Data(#"{"Ticket":"ticket-\#(ticketSerial)"}"#.utf8)
        case "/QRCode/Number":
            tickets.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            body = Data(#"{"no":"N1"}"#.utf8)
        case "/QRCode/Create/Barcode":
            tickets.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
            body = png
        default:
            body = png
        }
        return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@main struct Checks {
    @MainActor static func make(_ server: Server, clock: @escaping () -> Date = Date.init) -> LibraryCodeService {
        LibraryCodeService(transport: { request in await server.handle(request) }, now: clock)
    }
    @MainActor static func resetState() {
        SSOTokenStore.shared.token = "token-1"
        SSOTokenStore.shared.account = "t0000001"
        SSOTokenStore.shared.expiration = Date().addingTimeInterval(3 * 3600)
        SSOTokenRenewer.shared.renewCalls = 0
        SSOTokenRenewer.shared.backgroundCalls = 0
        SSOTokenRenewer.shared.backgroundFinished = false
        SSOTokenRenewer.shared.holdRenewal = false
        SSOSessionService.shared.refreshCalls = 0
    }
    static let ticketPath = "/SSO/API/Authorization/qrcode-ticket"

    @MainActor static func main() async throws {
        let account = "T0000001"

        // Both codes share one ticket and one connection setup.
        resetState()
        var server = Server()
        var now = Date()
        var service = make(server) { now }
        _ = try await service.code(for: .entrance, account: account)
        _ = try await service.code(for: .borrowing, account: account)
        precondition(server.count(ticketPath) == 1, "the second code reuses the young ticket")
        precondition(server.count("/QRCode/Number") == 1 && server.count("/QRCode/Create") == 1
                     && server.count("/QRCode/Create/Barcode") == 1)
        precondition(server.tickets == ["Bearer ticket-1", "Bearer ticket-1"])
        precondition(server.transportHeader == "cookie", "ticket request marks cookie transport like the portal")
        precondition(SSOTokenRenewer.shared.renewCalls == 0 && SSOSessionService.shared.refreshCalls == 0)

        // Reopening within the portal's five minutes needs no request at all.
        let requests = server.counts.values.reduce(0, +)
        precondition(service.cachedCode(for: .entrance, account: account) != nil)
        _ = try await service.code(for: .entrance, account: account)
        precondition(server.counts.values.reduce(0, +) == requests, "a current code is served from memory")

        // After five minutes the code and the ticket are both replaced.
        now = now.addingTimeInterval(LibraryCodeService.codeLifetime + 1)
        precondition(service.cachedCode(for: .entrance, account: account) == nil)
        _ = try await service.code(for: .entrance, account: account)
        precondition(server.count(ticketPath) == 2 && server.count("/QRCode/Number") == 2)

        // 重新整理 skips the cache.
        _ = try await service.code(for: .entrance, account: account, reload: true)
        precondition(server.count("/QRCode/Number") == 3 && server.count(ticketPath) == 2)

        // A new login or logout makes every code of the old session invisible.
        SSOTokenRenewer.shared.sessionGeneration += 1
        precondition(service.cachedCode(for: .borrowing, account: account) == nil)
        SSOTokenRenewer.shared.sessionGeneration -= 1
        service.reset()
        precondition(service.cachedCode(for: .entrance, account: account) == nil)

        // Concurrent requests (the view and a prefetch) share one request chain.
        resetState()
        server = Server()
        let shared = make(server)
        async let first = shared.code(for: .entrance, account: account)
        async let second = shared.code(for: .entrance, account: account)
        async let third = shared.code(for: .borrowing, account: account)
        _ = try await (first, second, third)
        precondition(server.count("/QRCode/Number") == 1, "one entrance request for two callers")
        precondition(server.count(ticketPath) == 1, "one ticket for concurrent codes")

        // The code API rejecting a ticket replaces the ticket only: no SSO renewal or login.
        resetState()
        server = Server()
        service = make(server)
        _ = try await service.code(for: .borrowing, account: account)
        server.scripted["/QRCode/Number"] = [401]
        _ = try await service.code(for: .entrance, account: account)
        precondition(server.count(ticketPath) == 2, "a rejected ticket is replaced once")
        precondition(server.tickets.last == "Bearer ticket-2")
        precondition(SSOTokenRenewer.shared.renewCalls == 0 && SSOSessionService.shared.refreshCalls == 0)

        // A rejected SSO token is renewed through the refresh endpoint, not the login page.
        resetState()
        server = Server()
        service = make(server)
        server.scripted[ticketPath] = [401]
        _ = try await service.code(for: .borrowing, account: account)
        precondition(SSOTokenRenewer.shared.renewCalls == 1 && SSOSessionService.shared.refreshCalls == 0)
        precondition(server.ticketTokens == ["niu_sso_at=token-1", "niu_sso_at=token-2"])

        // Only a token the school keeps rejecting falls back to re-login.
        resetState()
        server = Server()
        service = make(server)
        server.scripted[ticketPath] = [401, 401, 401, 401]
        do {
            _ = try await service.code(for: .borrowing, account: account)
            fatalError("Expected loginRequired")
        } catch LibraryCodeError.loginRequired {}
        precondition(SSOSessionService.shared.refreshCalls == 1)

        // Another account's token is never paired with this account's request.
        resetState()
        server = Server()
        service = make(server)
        SSOTokenStore.shared.account = "t0000002"
        do {
            _ = try await service.code(for: .borrowing, account: account)
            fatalError("Expected loginRequired")
        } catch LibraryCodeError.loginRequired {}
        precondition(server.count(ticketPath) == 0)

        // A token with time left renews alongside the request instead of before it.
        resetState()
        server = Server()
        service = make(server)
        SSOTokenStore.shared.expiration = Date().addingTimeInterval(10 * 60)
        SSOTokenRenewer.shared.holdRenewal = true
        _ = try await service.code(for: .borrowing, account: account)
        precondition(SSOTokenRenewer.shared.backgroundCalls == 1 && !SSOTokenRenewer.shared.backgroundFinished,
                     "the code arrived while renewal was still running")
        precondition(server.ticketTokens == ["niu_sso_at=token-1"])
        SSOTokenRenewer.shared.held?.resume()
        await Task.yield()

        // A token about to lapse is renewed first.
        resetState()
        server = Server()
        service = make(server)
        SSOTokenStore.shared.expiration = Date().addingTimeInterval(60)
        _ = try await service.code(for: .borrowing, account: account)
        precondition(SSOTokenRenewer.shared.backgroundFinished)
        precondition(server.ticketTokens == ["niu_sso_at=token-renewed"])

        // A code finished on the next Taiwan day is discarded and requested again.
        resetState()
        server = Server()
        var taipei = Calendar(identifier: .gregorian)
        taipei.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let midnight = taipei.startOfDay(for: Date()).addingTimeInterval(86400)
        var tick = midnight.addingTimeInterval(-2)
        service = make(server) { defer { tick = tick.addingTimeInterval(1) }; return tick }
        let code = try await service.code(for: .borrowing, account: account)
        precondition(server.count("/QRCode/Create/Barcode") == 2, "the pre-midnight code is replaced")
        precondition(taipei.isDate(code.fetchedAt, inSameDayAs: midnight))

        print("PASS: shared ticket, five-minute cache, coalesced requests, ticket vs token rejection, account guard, background vs blocking renewal, Taipei midnight")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="niu-library-code-") as directory:
    folder = Path(directory)
    (folder / "Service.swift").write_text(service)
    (folder / "Checks.swift").write_text("import Foundation\nimport AppKit\n" + fixture)
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    str(folder / "Service.swift"), str(folder / "Checks.swift"), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=30)
