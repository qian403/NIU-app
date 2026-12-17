#!/usr/bin/env python3
"""Compile and exercise the production attendance parser, offline, without an account.
Usage: python3 scripts/check-attendance-response.py
"""
from pathlib import Path
import base64
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Features/Moodle/Views/MoodleWebView.swift").read_text()
scanner = (root / "Features/Moodle/Views/MoodleAttendanceScannerView.swift").read_text()
outcome = source[source.index("struct MoodleAttendanceWebOutcome"):source.index("/// Moodle page viewer.")]
snapshots = source[source.index("    private struct AttendancePageNotification"):source.index("    private func inspectAttendancePage")]
parser = source[source.index("    private func makeAttendanceOutcome"):source.index("    private func failAsNeedsRelogin")]
qr = scanner[scanner.index("enum MoodleAttendanceQRCode"):scanner.index("@MainActor\nfinal class MoodleAttendanceScanner")]
fixture = "import Foundation\n" + outcome + qr + "\nstruct Parser {\nvar originalTargetURL: String?\n" + snapshots + parser + "\n}\n"
fixture = fixture.replace("private ", "")
fixture += r'''
let original = "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=fixture-only&sessid=123"
let parser = Parser(originalTargetURL: original)
var checks = 0
func check(_ expected: MoodleAttendanceWebOutcome.Kind, _ text: String = "", url: String = original,
           form: Bool = false, codes: [String] = [], notification: Bool = true) {
    let snapshot = Parser.AttendancePageSnapshot(url: url, body: text, hasAttendanceForm: form,
        notifications: notification ? [.init(text: text, className: "alert", type: "")] : [], errorCodes: codes)
    let result = parser.makeAttendanceOutcome(from: snapshot)
    precondition(result.kind == expected, "Expected \(expected), got \(result.kind)")
    precondition(result.opensWebResponseAutomatically == (expected == .requiresAction || expected == .pending))
    checks += 1
}
check(.expired, "The QR code has expired, please scan the QR code again.")
check(.expired, "QR session has expired.")
check(.expired, "QR Code 已過期，請重新掃描。")
check(.expired, "QR碼已過期")
check(.expired, "QR\n代碼 已過期")
check(.expired, "二維碼已過期")
check(.expired, "Unrecognised translation", codes: ["qr_pass_wrong"])
check(.expired, "Unrecognised translation", codes: ["qr_cookie_error"])
check(.expired, "QR code has expired", form: true)
check(.requiresAction, "You have entered an incorrect password and your attendance has not been recorded.", form: true)
check(.failed, "You have entered an incorrect password and your attendance has not been recorded.")
check(.alreadyRecorded, "您的出缺席已經設置好了。")
check(.alreadyRecorded, "Your attendance has already been marked as Late.")
check(.recorded, "Your attendance in this session has been recorded.",
      url: "https://euni.niu.edu.tw/mod/attendance/view.php?id=8")
check(.unknown, "Your attendance in this session has been recorded.",
      url: "https://euni.niu.edu.tw/my/")
check(.unknown, "Your attendance in this session has been recorded.",
      url: "https://euni.niu.edu.tw/mod/attendance/view.php?id=8", notification: false)
check(.unknown, "Dashboard", url: "https://euni.niu.edu.tw/my/")
check(.unknown, "", url: "https://euni.niu.edu.tw/mod/attendance/view.php?id=8")
check(.requiresAction, "Choose a status", form: true)
check(.unknown, "QR code has expired", url: "https://example.org/", codes: ["qr_pass_wrong"])
for kind in [MoodleAttendanceWebOutcome.Kind.expired, .failed, .recorded, .alreadyRecorded] {
    let outcome = MoodleAttendanceWebOutcome(kind: kind, message: "", courseModuleID: nil)
    precondition(outcome.isTerminal)
    precondition(outcome.allowsAttendanceLinkSharing == (kind == .recorded || kind == .alreadyRecorded))
}
for kind in [MoodleAttendanceWebOutcome.Kind.requiresAction, .pending, .unknown] {
    let outcome = MoodleAttendanceWebOutcome(kind: kind, message: "", courseModuleID: nil)
    precondition(!outcome.isTerminal)
    precondition(!outcome.allowsAttendanceLinkSharing)
}
let sharedLink = "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=RAjWP5gHWP6P6Jg&sessid=3032"
for text in [sharedLink, "  \(sharedLink)\n", "點名連結：\(sharedLink) 快點",
             "「\(sharedLink)」", "euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=RAjWP5gHWP6P6Jg&sessid=3032"] {
    precondition(MoodleAttendanceQRCode.validatedURL(fromSharedText: text)?.absoluteString == sharedLink, text)
    checks += 1
}
for text in ["", "http://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=a&sessid=1",
             "https://example.org/mod/attendance/attendance.php?qrpass=a&sessid=1",
             "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=a&sessid=0",
             "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=a&sessid=1&next=https://x",
             "https://euni.niu.edu.tw/my/"] {
    precondition(MoodleAttendanceQRCode.validatedURL(fromSharedText: text) == nil, text)
    checks += 1
}
// NIU 快速點名 (local/niuattendancequick): QR only, GPS＋QR and GPS only.
let quick = "https://euni.niu.edu.tw/local/niuattendancequick/qrcheckin.php?sessionid=4500&code=niuq1.1796257233.56f561af77355f29799cd0f458ace2a9b3196e62e20cc325e6baef99ec3b6002"
precondition(MoodleAttendanceQRCode.validatedURL(from: quick)?.absoluteString == quick)
precondition(MoodleAttendanceQRCode.isQuickCheckIn(URL(string: quick)!))
precondition(MoodleAttendanceQRCode.validatedURL(fromSharedText: "掃這個 \(quick) 。")?.absoluteString == quick)
precondition(MoodleAttendanceQRCode.validatedURL(
    from: quick.replacingOccurrences(of: "qrcheckin", with: "checkin")) != nil)
for text in ["\(quick)&sessionid=1", quick.replacingOccurrences(of: "4500", with: "0"), "\(quick)#x",
             quick.replacingOccurrences(of: "qrcheckin", with: "../x"),
             quick.replacingOccurrences(of: "euni.", with: "evil."),
             quick.replacingOccurrences(of: "https:", with: "http:"),
             "https://euni.niu.edu.tw/local/niuattendancequick/qrdisplay.php?sessionid=4500",
             "https://euni.niu.edu.tw/local/niuattendancequick/checkin.php?sessionid=4500",
             "https://euni.niu.edu.tw/local/niuattendancequick/qrcheckin.php?sessionid=4500&code="] {
    precondition(MoodleAttendanceQRCode.validatedURL(from: text) == nil, text)
    checks += 1
}
let quickParser = Parser(originalTargetURL: quick)
func quickPage(_ expected: MoodleAttendanceWebOutcome.Kind, _ text: String, codes: [String] = []) {
    let snapshot = Parser.AttendancePageSnapshot(url: quick, body: text, hasAttendanceForm: false,
        notifications: [], errorCodes: codes)
    let result = quickParser.makeAttendanceOutcome(from: snapshot)
    precondition(result.kind == expected, "Expected \(expected), got \(result.kind) for \(text)")
    checks += 1
}
quickPage(.requiresAction, "確認 QR code 簽到\n系統已驗證您掃描的是目前有效的 QR code。請等待 3 秒後確認簽到。")
quickPage(.pending, "簽到已暫存\n您已通過本次驗證。若被抽中，畫面會自動切換至複核碼。")
quickPage(.requiresAction, "現場隨機複核\n請立即向教師出示")
quickPage(.requiresAction, "GPS 定位簽到\n請允許瀏覽器取得目前位置")
quickPage(.expired, "此 QR code 已失效，請重新掃描教師目前顯示的 QR code。")
quickPage(.recorded, "簽到已暫存\n簽到已寫入 Attendance。")
quickPage(.recorded, "已通過 GPS 範圍驗證並完成簽到。")
quickPage(.failed, "您距離教師設定位置約 120 公尺，超出允許的 50 公尺範圍。")
quickPage(.failed, "本次點名尚未開放、已結束，或您目前無法自助簽到。")
quickPage(.failed, "教師未通過本次現場複核")
quickPage(.unknown, "")
quickPage(.expired, "", codes: ["qrtokenexpired"])
quickPage(.failed, "", codes: ["outsidegpsrange"])
// Moodle's already-recorded wording on a different quick check-in session is not this scan.
let otherQuick = quick.replacingOccurrences(of: "4500", with: "4501")
let otherResult = quickParser.makeAttendanceOutcome(from: Parser.AttendancePageSnapshot(
    url: otherQuick, body: "出席已標記為 出席", hasAttendanceForm: false, notifications: [], errorCodes: []))
precondition(otherResult.kind == .unknown, "other quick session matched as already recorded")
precondition(MoodleAttendanceQRCode.sessionID(from: URL(string: quick)!) == 4500)
// Uppercase QR payloads normalize to the address WebKit later reports.
precondition(MoodleAttendanceQRCode.validatedURL(from: "HTTPS://EUNI.NIU.EDU.TW/MOD/attendance/attendance.php?qrpass=a&sessid=1")?.absoluteString
    == "https://euni.niu.edu.tw/mod/attendance/attendance.php?qrpass=a&sessid=1")
checks += 3
// The confirm page's 請等待 N 秒 countdown, as the school's JavaScript rewrites it.
precondition(Parser.quickConfirmWait("系統已驗證您掃描的是目前有效的 QR code。請等待 3 秒後確認簽到。") == 3)
precondition(Parser.quickConfirmWait("請等待\n12 秒") == 12)
precondition(Parser.quickConfirmWait("現在可以確認簽到") == nil)
checks += 3
print("PASS: \(checks) attendance response and shared link cases; only real forms open automatically")
'''
# Exercise the production DOM extractor in WebKit without account/network access.
script = re.search(r'let script = """\n(.*?)\n\s*"""',
                   source[source.index("    private func inspectAttendancePage"):], re.S).group(1)
# The script is a Swift string literal; run the JavaScript WebKit receives in the app.
assert set(re.findall(r'\\.', script)) <= {'\\\\'}, "unsupported Swift escape in extraction script"
script = script.replace('\\\\', '\\')
encoded = base64.b64encode(script.encode()).decode()
fixture += '\nimport AppKit\nimport WebKit\nlet extractionScript = String(data: Data(base64Encoded: "' + encoded + '")!, encoding: .utf8)!\n'
fixture += r'''
@MainActor final class DOMChecks: NSObject, WKNavigationDelegate {
    let webView = WKWebView()
    var index = 0
    let cases: [(String, String, MoodleAttendanceWebOutcome.Kind)] = [
        ("localized error identifier", "<div id='region-main'><div class='errorbox'>Unknown translation</div><a href='https://docs.moodle.org/en/error/attendance/qr_pass_wrong'>Help</a></div>", .expired),
        ("error past long menu", "<nav>" + String(repeating: "navigation ", count: 1500) + "</nav><main id='region-main'><div class='errormessage'>QR Code 已過期</div></main>", .expired),
        ("cookie expired", "<div data-rel='fatalerror'>QR session has expired.</div>", .expired),
        ("hidden session is not a form", "<input name='sessid' value='123'><form action='/login/index.php'><input name='username'><button type='submit'>Login</button></form>", .unknown),
        ("real status form", "<form action='/mod/attendance/attendance.php'><input name='sessid' value='123'><input type='radio' name='status' value='1'><button type='submit'>Submit</button></form>", .requiresAction),
        ("correctable password", "<div class='alert'>Incorrect password, attendance not recorded.</div><form action='/mod/attendance/attendance.php'><input name='sessid' value='123'><input name='studentpassword'><input type='submit'></form>", .requiresAction),
        ("unknown redirect", "<main id='region-main'>Dashboard</main>", .unknown),
        ("recorded with hidden Moodle chrome", "<div id='user-notifications'><div class='alert alert-success' role='alert'>您在此上課時段的出席已被記錄。<button type='button' class='close' data-dismiss='alert'><span aria-hidden='true'>&times;</span><span class='sr-only'>取消此通知</span></button></div></div><div data-region='message-drawer'><div data-region='confirm-dialogue' role='alert' hidden><label>為我和其他人刪除</label>\n\n\n<button>封鎖</button></div></div><div class='alert' style='display:none'>封鎖</div><main id='region-main'>出缺席</main>", .recorded),
        ("recorded whitespace collapses", "<div class='alert alert-success'>Your attendance\n\n\tin this   session has been recorded.</div>", .recorded),
        ("hidden error inside recorded alert", "<div class='alert alert-success'>您在此上課時段的出席已被記錄。<span style='display:none'>Incorrect password</span><span style='visibility:hidden'>密碼錯誤</span></div><main id='region-main'>出缺席</main>", .recorded),
        ("drawers layout keeps main alert", "<div id='page' class='drawers'><div class='drawer drawer-left'><div class='alert'>封鎖</div></div><div id='region-main'><div class='alert alert-success'>您在此上課時段的出席已被記錄。</div></div></div>", .recorded),
        ("br separates words", "<div class='alert alert-success'>Your attendance<br>in this session has been recorded.</div>", .recorded),
        ("blocks separate words", "<div class='alert alert-success'><p>Your attendance in this</p><p>session has been recorded.</p></div>", .recorded),
        ("hidden br stays joined", "<div class='alert alert-success'>您在此上課時段的出席已被<span hidden><br></span><span style='display:none'><br></span><br hidden><br style='display:none'><br aria-hidden='true'><br style='visibility:hidden'>記錄。</div>", .recorded),
        ("inline tags stay joined", "<div class='alert alert-success'>您在此<strong>上課</strong>時段的出席已被<span>記錄</span>。</div>", .recorded),
        ("expired notification outside main", "<div id='user-notifications'><div class='alert alert-danger'>QR Code 已過期</div></div><main id='region-main'>出缺席</main>", .expired),
        ("password notification outside main", "<div id='user-notifications'><div class='alert alert-danger'>密碼錯誤</div></div><main id='region-main'>出缺席</main>", .failed),
        ("already recorded outside main", "<div id='user-notifications'><div class='alert alert-info'>您的出缺席已經設置好了。</div></div><main id='region-main'>出缺席</main>", .alreadyRecorded),
        ("quick confirm page", "<div id='region-main'><h2>確認 QR code 簽到</h2><p>系統已驗證您掃描的是目前有效的 QR code。請等待 3 秒後確認簽到。</p><form method='post' action='/local/niuattendancequick/qrcheckin.php'><input type='hidden' name='sessionid' value='4500'><button type='submit'>確認簽到</button></form></div>", .requiresAction),
        ("quick confirm countdown", "<div id='region-main'><h2>確認 QR code 簽到</h2><p>請等待 3 秒後確認簽到。</p><form method='post'><button type='submit' disabled>確認簽到</button></form></div>", .requiresAction),
        ("quick pending page", "<div id='region-main'><h2>簽到已暫存</h2><p>您已通過本次驗證。若被抽中，畫面會自動切換至複核碼。</p></div>", .pending),
        ("quick recorded notification", "<div id='user-notifications'><div class='alert alert-success'>QR code 驗證通過，已完成簽到。</div></div><div id='region-main'>NIU 快速點名</div>", .recorded),
        ("quick error help link", "<div id='region-main'><div class='errorbox'>Unknown error</div><a href='https://docs.moodle.org/404/zh_tw/error/local_niuattendancequick/qrtokenexpired'>更多資訊</a></div>", .expired),
        ("quick errorcode query", "<div id='region-main'><div class='errorbox'>Out of range</div><a href='/help.php?errorcode=outsidegpsrange'>說明</a></div>", .failed),
    ]
    let expectedMessages = [
        "recorded with hidden Moodle chrome": "您在此上課時段的出席已被記錄。",
        "recorded whitespace collapses": "Your attendance in this session has been recorded.",
        "hidden error inside recorded alert": "您在此上課時段的出席已被記錄。",
        "drawers layout keeps main alert": "您在此上課時段的出席已被記錄。",
        "br separates words": "Your attendance in this session has been recorded.",
        "blocks separate words": "Your attendance in this session has been recorded.",
        "inline tags stay joined": "您在此上課時段的出席已被記錄。",
        "hidden br stays joined": "您在此上課時段的出席已被記錄。",
        "already recorded outside main": "您的出缺席已經設置好了。",
    ]
    /// Expected 確認簽到 state per fixture: nil when the page has no such button.
    let expectedConfirm: [String: Bool] = ["quick confirm page": false, "quick confirm countdown": true]
    let recordedURL = "https://euni.niu.edu.tw/mod/attendance/view.php?id=8"
    func next() {
        guard index < cases.count else {
            print("PASS: \(cases.count) WebKit HTML fixtures using production extraction and parser")
            exit(0)
        }
        // Quick check-in pages load at the plugin's path; the confirm button is only read there.
        webView.loadHTMLString(cases[index].1, baseURL: URL(string: cases[index].0.hasPrefix("quick") ? quick : original))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(extractionScript) { [self] value, error in
            precondition(error == nil, "DOM extraction failed")
            let data = (value as! String).data(using: .utf8)!
            let snapshot = try! JSONDecoder().decode(Parser.AttendancePageSnapshot.self, from: data)
            let url = cases[index].0.hasPrefix("quick") ? quick : cases[index].2 == .recorded ? recordedURL : original
            let response = Parser.AttendancePageSnapshot(url: url, body: snapshot.body,
                hasAttendanceForm: snapshot.hasAttendanceForm, notifications: snapshot.notifications,
                errorCodes: snapshot.errorCodes)
            let result = (cases[index].0.hasPrefix("quick") ? quickParser : parser).makeAttendanceOutcome(from: response)
            precondition(result.kind == cases[index].2, "DOM fixture failed: \(cases[index].0)")
            precondition(snapshot.confirm?.disabled == expectedConfirm[cases[index].0],
                "confirm button misread in \(cases[index].0)")
            if cases[index].0 == "quick confirm countdown" {
                precondition(Parser.quickConfirmWait(snapshot.body) == 3)
            }
            if let expected = expectedMessages[cases[index].0] {
                precondition(result.message == expected,
                    "hidden or duplicated page text leaked in \(cases[index].0): \(result.message)")
            }
            index += 1
            next()
        }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let domChecks = MainActor.assumeIsolated {
    let checks = DOMChecks()
    checks.webView.navigationDelegate = checks
    checks.next()
    return checks
}
DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
    fputs("FAIL: WebKit fixture timeout\n", stderr)
    exit(1)
}
app.run()
'''
with tempfile.TemporaryDirectory(prefix="niu-attendance-test-") as directory:
    swift = Path(directory) / "main.swift"
    binary = Path(directory) / "check"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-module-cache-path", str(Path(tempfile.gettempdir()) / "niu-attendance-module-cache"),
                    str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
