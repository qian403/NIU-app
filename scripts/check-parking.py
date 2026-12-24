#!/usr/bin/env python3
"""停車位申請的離線檢查：用真實回應 fixture 跑正式的解析、狀態、費率、期間、須知、
站內路徑與剩餘天數；grant GUID 的 app 搜尋；API client 的標頭與 cookie（URLProtocol 替身，
不連學校）；WebView 導覽白名單；以及日誌不含 guid／token 的靜態檢查。
Run on macOS with Xcode: python3 scripts/check-parking.py
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FEATURE = ROOT / "Features/Parking"
models = FEATURE / "Models/ParkingModels.swift"
fixtures = FEATURE / "Fixtures/ParkingFixtures.swift"
service = (FEATURE / "Services/ParkingService.swift").read_text()
bridge = (ROOT / "Core/Services/SSOGUIDBridge.swift").read_text()

# 只取出不碰 SSO／Keychain 的部分：API client 與 grant app 搜尋。
api_client = service[service.index("/// `/ParkingV2/API` 的唯讀呼叫"):]
find_app = re.search(r"    nonisolated static func grantedAppID\(.*?\n    \}\n", bridge, re.S)[0]

checks = r'''
import Foundation

enum SSOGUIDBridge {
FIND_APP
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { fatalError("FAIL line \(line): \(message)") }
}

func taipei(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
    return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}

/// 依路徑回應，並記錄每個請求；不會連到網路。
final class Stub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var cookies: HTTPCookieStorage?
    nonisolated(unsafe) static var reply: (URLRequest) -> (Int, String, [String: String]) = { _ in (200, "{}", [:]) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Stub.requests.append(request)
        Stub.bodies.append(body)
        let (status, text, headers) = Stub.reply(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: headers.merging(["Content-Type": "application/json"]) { a, _ in a })!
        // URLProtocol 替身不經過 CFNetwork 的 cookie 處理，照 Set-Cookie 自己存進 session 的 cookie storage。
        if let storage = Stub.cookies {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: request.url!) {
                storage.setCookie(cookie)
            }
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func stubbedClient() -> ParkingAPIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    Stub.cookies = configuration.httpCookieStorage
    Stub.requests = []
    Stub.bodies = []
    return ParkingAPIClient(configuration: configuration)
}

@main struct Checks {
    static func main() async throws {
        // MARK: 真實回應（2026-12，沒有車位的學生）
        let real = ParkingOverview(raw: ParkingFixtures.real())
        let scooter = real.scooter
        expect(scooter.canApplyNew, "scooter open")
        expect(scooter.status == "受理中", scooter.status)
        expect(scooter.statusTone == .open, "tone")
        expect(scooter.windows == [.init(label: "學年制", value: "2026/08/01～2027/07/31"),
                                   .init(label: "學期制", value: "2027/02/01～2027/07/31")], "\(scooter.windows)")
        expect(scooter.rates.first == ParkingRate(label: "學年制", amount: 600), "rate")
        expect(scooter.rates.count == 6, "six scooter rates")
        expect(scooter.used == 0 && scooter.limit == 1, "capacity")
        expect(scooter.vehicles.isEmpty && scooter.history.isEmpty, "no space")
        expect(scooter.memo.components(separatedBy: "\n").first!.hasPrefix("一、停車清潔費收費如下"), scooter.memo)
        expect(scooter.memo.contains("\n二、禁止停放腳踏車"), scooter.memo)
        expect(scooter.memo.contains("\n五、車籍變更每學期限申請一次。"), scooter.memo)
        expect(real.preferredKind == .scooter, "scooter first")

        let car = real.car
        expect(!car.canApplyNew, "car closed")
        expect(car.status == "申請已截止" && car.statusTone == .closed, car.status)
        expect(car.reason.contains("2026/08/21 截止"), car.reason)
        expect(car.windows.map(\.label) == ["申請登記", "抽籤", "租用期間"], "\(car.windows)")
        expect(car.windows[0].value == "2026/08/05～2026/08/21", car.windows[0].value)
        expect(car.windows[1].value == "2026/08/26", car.windows[1].value)
        expect(car.windows[2].value == "2026/09/01～2027/08/31", car.windows[2].value)
        expect(car.rates == [ParkingRate(label: "月制", amount: 2000), ParkingRate(label: "年制", amount: 4000)], "\(car.rates)")
        expect(car.memo.hasPrefix("1. 依據停車管理辦法"), car.memo)
        expect(car.memo.contains("\n6. 若有需要車籍變更者"), car.memo)
        expect(!car.memo.contains("<") && !car.memo.contains("&quot;") && !car.memo.contains("&nbsp;"), car.memo)
        expect(!car.memo.contains("  "), "whitespace collapsed")

        // MARK: 申請期間的各種狀態
        func carStatus(_ phase: String, open: Bool = false) -> String {
            ParkingDashboard(kind: .car, me: ["openWindow": ["phase": phase, "isOpen": open]], initial: [:]).status
        }
        expect(carStatus("Open") == "受理中", "Open")
        expect(carStatus("BeforeOpen") == "即將開放", "BeforeOpen")
        expect(carStatus("AwaitingLottery") == "抽籤作業中", "AwaitingLottery")
        expect(carStatus("AfterLottery") == "申請已截止", "AfterLottery")
        expect(carStatus("", open: true) == "受理中", "open without phase")
        expect(ParkingDashboard(kind: .scooter, me: [:], initial: [:]).status == "未開放申請", "scooter closed")
        // capacity 沒有原因時用 openWindow 的原因；JSON null 與字串 "null" 都當空白。
        let reason = ParkingDashboard(kind: .scooter, me: ["capacity": ["disabledReason": "null"],
                                                           "openWindow": ["disabledReason": "尚未開放"]], initial: [:])
        expect(reason.reason == "尚未開放", reason.reason)
        expect(ParkingDashboard(kind: .scooter, me: ["canApplyNew": 1], initial: [:]).canApplyNew == false, "only JSON true")

        // MARK: 合成的有車位資料
        let spaces = ParkingOverview(raw: ParkingFixtures.withSpaces)
        expect(spaces.preferredKind == .scooter, "both kinds -> scooter")
        let v = spaces.scooter.vehicles[0]
        expect(v.plate == "ABC-1234" && v.rentKind == "學年制" && v.amount == 600, "vehicle")
        expect(v.payment == "ATM 繳款" && v.paidAt == "2026/07/30", v.payment + v.paidAt)
        expect(v.period == "2026/08/01～2027/07/31", v.period)
        expect(v.tone == .success, "active tone")
        expect(v.actions["voucher"]!.usable, "voucher usable")
        expect(!v.actions["renew"]!.usable && v.actions["renew"]!.reason == "尚未到續約期間", "renew disabled")
        expect(!v.actions["refund"]!.usable, "external refund url rejected")
        expect(v.usableActions.map(\.label) == ["繳費單", "車籍變更"], "\(v.usableActions)")
        expect(v.usableActions[0].path == "/print/payment-slip/1", "voucher path")
        expect(v.disabledReasons == [.init(label: "續約", value: "尚未到續約期間")], "\(v.disabledReasons)")
        expect(v.changes == [.init(label: "車籍變更", value: "審核中")], "\(v.changes)")
        expect(v.modifyTitle == nil, "no modify")
        expect(spaces.scooter.history.first?.title == "ABC-1234 · 新申請", "history title")
        expect(spaces.scooter.history.first?.result == "審核通過", "history result")
        let rejected = spaces.car.vehicles[0]
        expect(rejected.rentKind == "月制" && rejected.rejection == "行照影本模糊，請重新上傳。", rejected.rejection)
        expect(rejected.tone == .error && rejected.modifyTitle == "修改或取消申請", "rejected")
        expect(ParkingOverview(raw: ["car": ["activeVehicles": [["status": "active"]]]]).preferredKind == .car, "car only")

        // MARK: 還剩 N 天（台北無時區時間）
        let card = ParkingVehicle(kind: .car, json: [
            "carNumber": "XYZ-9", "rentKind": "年", "status": "active",
            "rentStartAt": "2026-09-01T00:00:00", "rentCloseAt": "2027-08-31T23:59:00",
            "actions": ["voucher": ["enabled": true, "url": "https://elsewhere.test/"],
                        "renew": ["enabled": true, "url": "/parking/car/renew?pkno=9"]],
            "subApplications": ["refund": ["statusLabel": "審核中"]],
        ])
        expect(card.rentKind == "年制", card.rentKind)
        expect(card.daysLeft(now: taipei(2027, 8, 30, 12)) == "還剩 2 天", card.daysLeft(now: taipei(2027, 8, 30, 12)))
        expect(card.daysLeft(now: taipei(2027, 8, 31, 23)) == "還剩 1 天", "last day")
        expect(card.daysLeft(now: taipei(2027, 9, 1)) == "", "ended")
        expect(ParkingTime.instant("2027-08-31T23:59:00") == taipei(2027, 8, 31, 23).addingTimeInterval(59 * 60), "zone-less Taipei")
        expect(ParkingTime.instant("2027-08-31") == taipei(2027, 8, 31), "date only")
        expect(ParkingTime.instant("bad") == nil, "bad time")
        expect(ParkingVehicle(kind: .car, json: ["status": "pending-start", "rentCloseAt": "2027-01-01"]).daysLeft(now: .now) == "待生效", "pending")
        expect(ParkingVehicle(kind: .car, json: ["status": "reviewing", "rentCloseAt": "2099-01-01"]).daysLeft(now: .now) == "", "reviewing")
        expect(!card.actions["voucher"]!.usable, "absolute URL rejected")
        expect(card.usableActions == [ParkingActionItem(label: "續約", symbol: "arrow.clockwise",
            path: "/rules?type=C&return=%2Fparking%2Fcar%2Frenew%3Fpkno%3D9")], "\(card.usableActions)")
        expect(card.changes == [.init(label: "退租申請", value: "審核中")], "refund change")

        // MARK: 只收站內路徑
        for path in ["/parking/car", "/print/payment-slip/1", "/rules?type=S&return=%2F"] {
            expect(ParkingText.isSitePath(path), path)
        }
        for path in ["", "parking/car", "//evil.example/x", "/\\evil.example", "https://ccsys1.niu.edu.tw/ParkingV2/",
                     "javascript:alert(1)", "/a\nb"] {
            expect(!ParkingText.isSitePath(path), path)
        }
        expect(ParkingKind.scooter.throughRules(ParkingKind.scooter.application)
               == "/rules?type=S&return=%2Fparking%2Fscooter%2Fapplication", "rules")
        expect(ParkingText.money(4000) == "4,000" && ParkingText.money(600) == "600" && ParkingText.money(1234567) == "1,234,567", "money")

        // MARK: WebView 入口與導覽白名單
        let entry = ParkingWebPolicy.entryURL(guid: "g+1/2", returnPath: "/parking/scooter")!
        expect(entry.absoluteString == "https://ccsys1.niu.edu.tw/ParkingV2/login?guid=g%2B1%2F2&returnUrl=%2Fparking%2Fscooter", entry.absoluteString)
        expect(ParkingWebPolicy.entryURL(guid: "g", returnPath: "https://evil.example/") == nil, "entry rejects absolute")
        expect(ParkingWebPolicy.entryURL(guid: "", returnPath: "/parking/car") == nil, "entry needs guid")
        for value in ["https://ccsys1.niu.edu.tw/ParkingV2/parking/car", "https://CCSYS1.niu.edu.tw/parkingv2/rules?type=S",
                      "https://ccsys1.niu.edu.tw:443/ParkingV2/login"] {
            expect(ParkingWebPolicy.isAllowed(URL(string: value)!), value)
        }
        for value in ["http://ccsys1.niu.edu.tw/ParkingV2/", "https://ccsys1.niu.edu.tw/SSO/", "https://ccsys1.niu.edu.tw/ParkingV2",
                      "https://ccsys1.niu.edu.tw.evil.example/ParkingV2/", "https://user:pw@ccsys1.niu.edu.tw/ParkingV2/",
                      "https://ccsys1.niu.edu.tw:8443/ParkingV2/", "https://ccsys.niu.edu.tw/ParkingV2/",
                      "https://ccsys1.niu.edu.tw/ParkingV2Evil/"] {
            expect(!ParkingWebPolicy.isAllowed(URL(string: value)!), value)
        }
        expect(ParkingWebPolicy.decision(for: URL(string: "https://www.niu.edu.tw/")!, userInitiated: true) == .openExternally, "user link out")
        expect(ParkingWebPolicy.decision(for: URL(string: "https://www.niu.edu.tw/")!, userInitiated: false) == .cancel, "script redirect out")
        expect(ParkingWebPolicy.decision(for: URL(string: "tel:0912")!, userInitiated: true) == .cancel, "other schemes")
        expect(ParkingWebPolicy.decision(for: URL(string: "about:blank")!, userInitiated: false) == .allow, "blank")
        expect(ParkingWebPolicy.isSSOLogin(URL(string: "https://ccsys1.niu.edu.tw/SSO/login")!), "SSO login")
        expect(!ParkingWebPolicy.isSSOLogin(URL(string: "https://ccsys1.niu.edu.tw/ParkingV2/login")!), "parking login")

        // MARK: grant GUID 的 app 搜尋（巢狀 Children、GrantBound、SYSURL 前綴）
        let apps: Any = [
            ["PKID": 10, "SYSURL": "https://ccsys1.niu.edu.tw/ParkingV2/login?", "GrantBound": false],
            ["PKID": 156, "SYSURL": "", "GrantBound": false, "Children": [
                ["PKID": 11, "SYSURL": "https://ccsys1.niu.edu.tw/Other/", "GrantBound": true],
                ["PKID": 157, "SYSURL": " https://ccsys1.niu.edu.tw/ParkingV2/login? ", "GrantBound": true],
            ]],
        ]
        expect(SSOGUIDBridge.grantedAppID(in: apps, address: ParkingKind.portalAddress) == 157, "nested grant app")
        expect(SSOGUIDBridge.grantedAppID(in: [["PKID": 157, "SYSURL": "https://ccsys1.niu.edu.tw/ParkingV2/", "GrantBound": 1]],
                                          address: ParkingKind.portalAddress) == nil, "GrantBound must be true")
        expect(SSOGUIDBridge.grantedAppID(in: [String: Any](), address: ParkingKind.portalAddress) == nil, "not a list")

        // MARK: API client（URLProtocol 替身）
        Stub.reply = { request in
            if request.url!.path.hasSuffix("/auth/sso-exchange") {
                return (200, #"{"role":"Student"}"#, ["Set-Cookie": "pms_auth=abc; path=/ParkingV2; HttpOnly"])
            }
            let path = request.url!.path
            let name = path.hasSuffix("/scooter-applications/me") ? "scooter" : path.hasSuffix("/scooter-applications/init") ? "scooterInit"
                : path.hasSuffix("/car/me") ? "car" : "carInit"
            let data = try! JSONSerialization.data(withJSONObject: ParkingFixtures.real()[name]!)
            return (200, String(decoding: data, as: UTF8.self), [:])
        }
        let client = stubbedClient()
        try await client.signIn(guid: "g-157")
        let exchange = Stub.requests[0]
        expect(exchange.httpMethod == "POST" && exchange.url!.absoluteString == "https://ccsys1.niu.edu.tw/ParkingV2/API/auth/sso-exchange", "exchange")
        let exchangeBody = try JSONSerialization.jsonObject(with: Stub.bodies[0]) as? [String: String]
        expect(exchangeBody == ["guid": "g-157"], "exchange body")
        for (field, value) in ["Accept": "application/json, text/plain, */*", "Sec-Fetch-Dest": "empty", "Sec-Fetch-Mode": "cors",
                               "Sec-Fetch-Site": "same-origin", "Origin": "https://ccsys1.niu.edu.tw",
                               "Referer": "https://ccsys1.niu.edu.tw/ParkingV2/login", "Content-Type": "application/json"] {
            expect(exchange.value(forHTTPHeaderField: field) == value, field)
        }
        expect(exchange.value(forHTTPHeaderField: "Accept-Language")?.hasPrefix("zh-TW") == true, "language")
        expect(exchange.value(forHTTPHeaderField: "User-Agent")?.contains("Safari") == true, "UA")
        let overview = try await client.overview()
        expect(overview == real, "overview equals fixture")
        let reads = Stub.requests.dropFirst()
        expect(Set(reads.map { $0.url!.path }) == Set(ParkingAPIClient.overviewPaths.map { "/ParkingV2/API/" + $0 }), "four reads")
        expect(reads.allSatisfy { $0.httpMethod == "GET" }, "reads only")
        expect(Stub.requests.allSatisfy { !($0.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("niu_sso_at") } }, "no SSO cookie sent")
        client.close()

        Stub.reply = { _ in (404, #"{"code":"SSO_ACCOUNT_NOT_FOUND"}"#, [:]) }
        do { try await stubbedClient().signIn(guid: "g"); expect(false, "should throw") }
        catch { expect(error as? ParkingError == .accountNotFound, "\(error)") }
        Stub.reply = { _ in (200, "{}", [:]) }
        do { try await stubbedClient().signIn(guid: "g"); expect(false, "should throw") }
        catch { expect(error as? ParkingError == .signInIncomplete, "\(error)") }
        Stub.reply = { request in
            request.url!.path.hasSuffix("/sso-exchange") ? (200, "{}", ["Set-Cookie": "pms_auth=x; path=/ParkingV2"]) : (401, "{}", [:])
        }
        let expired = stubbedClient()
        try await expired.signIn(guid: "g")
        do { _ = try await expired.overview(); expect(false, "should throw") }
        catch { expect(error as? ParkingError == .sessionExpired, "\(error)") }
        print("PASS: real 2026-12 response, statuses, rates, periods, memo, days left, site-only actions, rules wrap")
        print("PASS: grant app search, WebView allowlist, entry URL, API headers, pms_auth cookie, unknown account, expiry")
    }
}
'''.replace("FIND_APP", find_app)

with tempfile.TemporaryDirectory(prefix="niu-parking-") as directory:
    folder = Path(directory)
    source = folder / "Checks.swift"
    source.write_text(checks)
    client = folder / "ParkingAPIClient.swift"
    client.write_text("import Foundation\n" + api_client)
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-D", "DEBUG", "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-enable-bare-slash-regex",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    str(models), str(fixtures), str(client),
                    str(ROOT / "NIU-LiveActivities/DeviceUserAgent.swift"),
                    str(ROOT / "Core/Services/SchoolServerTrust.swift"),
                    str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], env={**os.environ, "TZ": "UTC"}, check=True, timeout=60)

# MARK: 靜態檢查
sources = {path: path.read_text() for path in FEATURE.rglob("*.swift")}
grant = bridge[bridge.index("static func requestGrantedGUID"):bridge.index("static func grantedAppID")]
for path, text in [*sources.items(), (Path("SSOGUIDBridge.requestGrantedGUID"), grant)]:
    for line in text.splitlines():
        if re.search(r"\b(print|NSLog|os_log|Logger|debugPrint|dump)\s*\(", line):
            assert not re.search(r"guid|token|cookie|url|entry", line, re.I), f"{path}: log may leak secrets: {line.strip()}"
assert "niu_sso_at" not in "".join(sources.values()), "The parking API must never get the SSO token"
assert "URLSessionConfiguration = .ephemeral" in service and "invalidateAndCancel()" in service
assert "defer { client.close() }" in service
web = sources[FEATURE / "Views/ParkingWebView.swift"]
assert "websiteDataStore = .nonPersistent()" in web, "Parking WebView must not share or persist cookies"
assert "await SchoolServerTrust.respond(to: challenge)" in web
assert "ParkingWebPolicy.decision(for:" in web and "ParkingWebPolicy.isSSOLogin" in web
assert "javaScriptCanOpenWindowsAutomatically = false" in web
assert "static func dismantleUIView" in web and "observation = nil" in web
assert 'request.setValue("0", forHTTPHeaderField: "Content-Length")' in grant, "IIS answers 411 without a length"
assert "clear(ifMatching: token)" in grant and "sessionGeneration == session" in grant
assert "/SSO/API/" in grant and "GUID/grant/" in grant and "157" not in grant, "Find the PKID, never hard-code it"
view = sources[FEATURE / "Views/ParkingView.swift"]
assert "minHeight: 44" in view and ".font(.system(size:" not in view, "44pt targets and semantic type"
assert "isAccessibilitySize" in view
fixture = fixtures.read_text()
assert fixture.startswith("#if DEBUG") and fixture.rstrip().endswith("#endif")
assert "#if DEBUG\n/// `-NIUParkingUIFixture" in view
home = (ROOT / "Features/Home/Views/HomeView.swift").read_text()
features = home[home.index("private enum HomeFeatures"):]
features = features[:features.index("\n}")]
group = features[features.index('"申請"'):].split("]", 1)[0]
assert group.count("destination: .parking)") == features.count("destination: .parking)") == 1, "停車位申請 is listed once, in 申請"
assert "case .parking: ParkingView()" in home and "case .parking: self = .parking" in home
widget = (ROOT / "NIU-LiveActivities/CampusQuickAccessWidget.swift").read_text()
assert "CampusQuickAction.allCases" in widget, "The medium widget shows every quick action, parking included"
shortcuts = (ROOT / "App/CampusAppShortcuts.swift").read_text()
assert '.parking: "停車位申請"' in shortcuts and "case .parking: .parking" in shortcuts
project = (ROOT / "NIU-App.xcodeproj/project.pbxproj").read_text()
for path in sources:
    relative = path.relative_to(ROOT)
    assert project.count(f"{relative} in Sources */,") == 1, f"Add {relative} to the app target"
print("PASS: no secret logging, no SSO token to parking, ephemeral API and WebView data, TLS, lifecycles, entry points")
