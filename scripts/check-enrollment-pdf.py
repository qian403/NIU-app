#!/usr/bin/env python3
"""Exercise the production certificate download offline: a URLProtocol plays the
school's acade menu, the one-time ccsys link and the PDF. Never requests a real
certificate and uses no account."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = r'''
import Foundation
import CoreGraphics
@MainActor enum SSOGUIDBridge {
    static func requestGUID(account: String) async throws -> String { fatalError("No live GUID requests") }
    static func acadeLoginURL(guid: String) -> URL? { nil }
    static func isSessionExpiredURL(_ url: URL) -> Bool { false }
}
@MainActor final class SSOSessionService {
    static let shared = SSOSessionService()
    func requestRefresh(force: Bool) async -> Bool { fatalError("Live SSO must not be used") }
}

let samplePDF: Data = {
    let bytes = NSMutableData()
    let consumer = CGDataConsumer(data: bytes)!
    var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)!
    context.beginPDFPage(nil)
    context.endPDFPage()
    context.closePDF()
    return bytes as Data
}()

/// The school, as seen on 2026-12-18: the menu answers with window.open(link)
/// only to a signed-in acade session; the link signs ccsys in and redirects to the PDF.
final class School: URLProtocol {
    nonisolated(unsafe) static var signedIn = false
    nonisolated(unsafe) static var bridgeSignsIn = true
    nonisolated(unsafe) static var ssoTarget = "https://ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProved"
    nonisolated(unsafe) static var certificate = (type: "application/pdf", body: samplePDF)
    nonisolated(unsafe) static var paths: [String] = []
    static let link = "https://ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProvedSso?GUID=0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"

    static func reset() {
        signedIn = false; bridgeSignsIn = true; paths = []
        ssoTarget = "https://ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProved"
        certificate = ("application/pdf", samplePDF)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        Self.paths.append(url.host! + url.path)
        switch url.path {
        case "/NIU/MenuRedirect.aspx":
            if Self.signedIn { reply(url, "text/html", Data("<script>window.open('\(Self.link)');</script>".utf8)) }
            else { redirect(url, "https://acade.niu.edu.tw/NIU/TimeoutPage.aspx") }
        case "/NIU/Login.aspx":
            if Self.bridgeSignsIn { Self.signedIn = true }
            reply(url, "text/html", Data("<frameset></frameset>".utf8))
        case "/MvcTeam/AcadeExport/StudyProvedSso":
            redirect(url, "https://ccsys.niu.edu.tw/MvcTeam/Account/Sso?guid=one-time&returnUrl=~%2FAcadeExport%2FStudyProved")
        case "/MvcTeam/Account/Sso":
            redirect(url, Self.ssoTarget)
        case "/MvcTeam/AcadeExport/StudyProved":
            reply(url, Self.certificate.type, Self.certificate.body)
        default:
            reply(url, "text/html", Data("<p>其他頁面</p>".utf8))
        }
    }

    private func reply(_ url: URL, _ type: String, _ body: Data) {
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func redirect(_ url: URL, _ target: String) {
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target, "Content-Length": "0"])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        // Like HTTP, a refused redirect leaves the 302 itself as the response.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor final class Entries {
    var count = 0
    var url = URL(string: "https://acade.niu.edu.tw/NIU/Login.aspx?GUID=synthetic")!
}

@main struct Checks {
    static func expect(_ expected: EnrollmentError, _ action: () throws -> Void) {
        do { try action(); fatalError("Expected rejection: \(expected)") }
        catch { precondition(error as? EnrollmentError == expected, "\(error)") }
    }

    @MainActor static func download(_ entries: Entries) async throws -> Data {
        let service = EnrollmentPDFService(acadeEntry: { entries.count += 1; return entries.url }, configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [School.self]
            return configuration
        })
        return try await service.load(cookies: [])
    }

    @MainActor static func expectDownload(_ expected: EnrollmentError, _ entries: Entries) async {
        do { _ = try await download(entries); fatalError("Expected rejection: \(expected)") }
        catch { precondition(error as? EnrollmentError == expected, "Expected \(expected), got \(error) paths=\(School.paths)") }
    }

    @MainActor static func main() async throws {
        for domain in ["ccsys.niu.edu.tw", ".ccsys.niu.edu.tw", ".CCSYS.NIU.EDU.TW", "acade.niu.edu.tw", ".niu.edu.tw"] {
            precondition(EnrollmentPDFService.isCertificateCookieDomain(domain))
        }
        for domain in ["ccsys1.niu.edu.tw", "ccsys.niu.edu.tw.example.com", ".edu.tw", "niu.edu.tw"] {
            precondition(!EnrollmentPDFService.isCertificateCookieDomain(domain))
        }

        let pdfURL = URL(string: "https://ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProved")!
        func response(_ status: Int = 200, _ type: String = "application/pdf", _ length: String? = nil, _ destination: URL? = nil) -> HTTPURLResponse {
            var headers = ["Content-Type": type]
            headers["Content-Length"] = length
            return HTTPURLResponse(url: destination ?? pdfURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        try EnrollmentPDFService.validateResponse(response())
        expect(.invalidResponse) { try EnrollmentPDFService.validateResponse(response(200, "text/html")) }
        expect(.unavailable) { try EnrollmentPDFService.validateResponse(response(503)) }
        expect(.unavailable) { try EnrollmentPDFService.validateResponse(response(403)) }
        expect(.sessionExpired) { try EnrollmentPDFService.validateResponse(response(401)) }
        expect(.sessionExpired) { try EnrollmentPDFService.validateResponse(response(200, "text/html", nil, URL(string: "https://ccsys.niu.edu.tw/MvcTeam/Account/Login?ReturnUrl=%2FMvcTeam")!)) }
        expect(.invalidResponse) { try EnrollmentPDFService.validateResponse(response(302, "text/html")) }
        expect(.invalidResponse) { try EnrollmentPDFService.validateResponse(response(200, "application/pdf", nil, URL(string: "https://example.com/MvcTeam/AcadeExport/StudyProved")!)) }
        expect(.tooLarge) { try EnrollmentPDFService.validateResponse(response(200, "application/pdf", "99999999")) }
        expect(.invalidResponse) { try EnrollmentPDFService.validateDocument(Data("<html>登入頁</html>".utf8)) }
        expect(.invalidResponse) { try EnrollmentPDFService.validateDocument(Data("%PDF-invalid".utf8)) }
        expect(.tooLarge) { try EnrollmentPDFService.validateDocument(Data(repeating: 0, count: EnrollmentPDFService.sizeLimit + 1)) }
        try EnrollmentPDFService.validateDocument(samplePDF)

        // The registration query left acade signed in: no new GUID is spent.
        School.reset(); School.signedIn = true
        var entries = Entries()
        let downloaded = try await download(entries)
        precondition(downloaded == samplePDF)
        precondition(entries.count == 0)
        precondition(School.paths == ["acade.niu.edu.tw/NIU/MenuRedirect.aspx",
                                      "ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProvedSso",
                                      "ccsys.niu.edu.tw/MvcTeam/Account/Sso",
                                      "ccsys.niu.edu.tw/MvcTeam/AcadeExport/StudyProved"], "\(School.paths)")

        // An expired acade session is signed in once with a fresh GUID.
        School.reset()
        entries = Entries()
        let again = try await download(entries)
        precondition(again == samplePDF)
        precondition(entries.count == 1)
        precondition(School.paths.filter { $0.hasSuffix("MenuRedirect.aspx") }.count == 2)

        // A bridge that still leaves acade signed out is a login problem, retried no further.
        School.reset(); School.bridgeSignsIn = false
        entries = Entries()
        await expectDownload(.sessionExpired, entries)
        precondition(entries.count == 1 && !School.paths.contains { $0.contains("StudyProved") })

        // The entry link must stay on the school hosts.
        School.reset()
        entries = Entries(); entries.url = URL(string: "https://example.com/NIU/Login.aspx?GUID=synthetic")!
        await expectDownload(.invalidResponse, entries)
        precondition(!School.paths.contains { $0.hasPrefix("example.com") })

        // ccsys redirecting elsewhere is refused before the request leaves.
        School.reset(); School.signedIn = true; School.ssoTarget = "https://example.com/MvcTeam/AcadeExport/StudyProved"
        await expectDownload(.invalidResponse, Entries())
        precondition(!School.paths.contains { $0.hasPrefix("example.com") })

        // ccsys rejecting the link lands on its login page.
        School.reset(); School.signedIn = true; School.ssoTarget = "https://ccsys.niu.edu.tw/MvcTeam/Account/Login?ReturnUrl=%2FMvcTeam"
        await expectDownload(.sessionExpired, Entries())

        // A page instead of the PDF is not a certificate.
        School.reset(); School.signedIn = true; School.certificate = ("text/html", Data("<html>錯誤</html>".utf8))
        await expectDownload(.invalidResponse, Entries())

        print("PASS: menu link with existing acade session, one GUID for an expired session, bounded retry, school-only hosts and redirects, login landing, PDF MIME/signature/document and size limit")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='niu-enrollment-pdf-') as directory:
    folder = Path(directory)
    checks = folder / 'Checks.swift'
    checks.write_text(source)
    binary = folder / 'checks'
    files = [root / 'Features/EnrollmentCertificate/Models/EnrollmentCertificateModels.swift', root / 'Features/EnrollmentCertificate/Services/EnrollmentCertificateService.swift', root / 'Core/Services/SchoolServerTrust.swift', root / 'NIU-LiveActivities/DeviceUserAgent.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-module-cache-path', str(folder / 'ModuleCache'), *map(str, files), str(checks), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=30)
