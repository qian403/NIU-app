import Foundation

/// The device's own Safari user agent, shared by the app and widget for every request
/// except the Moodle mobile API (which identifies as MoodleMobile). Cloudflare Turnstile
/// treats WKWebView's default (no `Safari/` token), or a version that does not match the
/// real WebKit, as a likely bot.
enum DeviceUserAgent {
    nonisolated static let safari: String = {
        #if os(macOS)
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(version.majorVersion)_\(version.minorVersion)"
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(os) like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
        #endif
    }()
}

extension URLRequest {
    nonisolated mutating func setDeviceUserAgent() {
        setValue(DeviceUserAgent.safari, forHTTPHeaderField: "User-Agent")
    }
}

extension URLSessionConfiguration {
    /// Replaces CFNetwork's default `<App>/<build> CFNetwork/… Darwin/…` user agent.
    nonisolated func useDeviceUserAgent() {
        var headers = httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = DeviceUserAgent.safari
        httpAdditionalHeaders = headers
    }
}
