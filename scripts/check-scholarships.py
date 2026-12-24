#!/usr/bin/env python3
"""獎助學金：用正式的 Swift 模型與下載規則加上測試替身編譯執行（TZ=UTC），
再用 node 對合成 DOM 執行正式的頁面腳本。不連網、不讀帳密。"""
from pathlib import Path
import json
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "Features/Scholarships"

doubles = r'''
import Foundation
nonisolated enum SchoolServerTrust {
    static func handle(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) { (.performDefaultHandling, nil) }
}
nonisolated extension URLSessionConfiguration { func useDeviceUserAgent() {} }
'''

checks = r'''
import Foundation
func taipei(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
    ScholarshipRules.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
}
func item(_ name: String, _ period: String) -> Scholarship {
    Scholarship(id: 0, json: ["獎助學金名稱": name, "申請期限": period])
}
func expect<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    if a != b { print("FAIL line \(line) \(what): \(a) != \(b)"); exit(1) }
}

@main struct Checks {
    static func main() throws {
        precondition(TimeZone.current.secondsFromGMT() == 0, "run with TZ=UTC")
        // 期限：台北時區，最後一天算整天。
        let s = item("扶輪社", "2026/11/05 ~ 2027/02/03")
        expect(s.opens, taipei(2026, 11, 5), "opens")
        expect(s.closes, taipei(2027, 2, 4), "closes next Taipei midnight")
        expect(s.opens!.timeIntervalSince1970, 1793808000, "opens is Taipei midnight in UTC")
        expect(s.status(at: taipei(2026, 11, 4, 23)), .upcoming, "day before")
        expect(s.status(at: taipei(2026, 11, 5)), .open, "first day midnight")
        expect(s.status(at: taipei(2027, 2, 3, 23).addingTimeInterval(3599)), .open, "last second of last day")
        expect(s.status(at: taipei(2027, 2, 4)), .closed, "next midnight")
        expect(item("", "").status(at: Date()), .unknown, "no period")
        expect(item("", "").title, "（學校未填名稱）", "blank name")
        expect(item("  ", "2026/02/30 ~ 2026/03/01").opens, taipei(2026, 3, 1), "impossible date skipped")
        expect(item("  ", "2026/02/30 ~ 2026/03/01").closes, nil, "one valid date left")
        expect(item("x", "2026/12/01").closes, nil, "single date has no close")
        expect(item("x", "2026/12/01").status(at: taipei(2026, 12, 2)), .open, "single date opens")
        expect(ScholarshipRules.when(s, now: taipei(2026, 11, 1)), "11/5（四）開始受理", "upcoming text")
        expect(ScholarshipRules.when(s, now: taipei(2027, 2, 1, 12)), "2/3（三）24:00 截止 · 剩 2 天", "open text")
        expect(ScholarshipRules.when(s, now: taipei(2027, 2, 3, 20)), "今天 24:00 截止 · 剩 4 小時", "today text")
        expect(ScholarshipRules.when(s, now: taipei(2027, 2, 2, 9)), "明天（三）24:00 截止 · 剩 39 小時", "tomorrow text")
        expect(ScholarshipRules.when(s, now: taipei(2027, 3, 1)), "已於 2027/02/03 截止", "closed text")
        expect(s.closesSoon(at: taipei(2027, 1, 28, 1)), true, "within a week")
        expect(s.closesSoon(at: taipei(2027, 1, 27)), false, "exactly a week is not soon")

        // 排序：受理中依截止、即將開始依開始、未提供期限、已截止最近的在前。
        let now = taipei(2026, 12, 21, 12)
        let sorted = ScholarshipRules.sorted([
            item("舊", "2026/01/01 ~ 2026/02/01"), item("晚截止", "2026/12/01 ~ 2027/02/01"),
            item("無期限", ""), item("將開始", "2027/01/05 ~ 2027/02/01"),
            item("早截止", "2026/12/01 ~ 2026/12/25"), item("剛截止", "2026/11/01 ~ 2026/12/01"),
        ], now: now)
        expect(sorted.map(\.name), ["早截止", "晚截止", "將開始", "無期限", "剛截止", "舊"], "sort order")

        // 身分條件、只收 https 連結、NBSP 與 null。
        let full = Scholarship(id: 1, json: [
            "身分條件": "低收入戶,中低收入戶，原住民、", "金額": "\u{00a0}", "注意事項": "null",
            "links": [["label": "辦法", "url": "https://niuosa.niu.edu.tw/a.pdf"],
                      ["label": "重複", "url": "https://niuosa.niu.edu.tw/a.pdf"],
                      ["label": "舊", "url": "http://example.com"],
                      ["label": "帳密", "url": "https://u:p@acade.niu.edu.tw/x"],
                      ["label": "", "url": "https://acade.niu.edu.tw/y"],
                      ["label": "腳本", "url": "javascript:alert(1)"]]])
        expect(full.identities, ["低收入戶", "中低收入戶", "原住民"], "identities")
        expect(full.links.map(\.label), ["辦法"], "https only, deduplicated, labelled")
        expect(full.amount, "", "nbsp is blank")
        expect(full.notes, "", "null is blank")
        expect(full.matches("中低"), true, "search identities")
        expect(full.matches("  "), true, "blank query")
        expect(full.matches("不存在"), false, "no match")

        // 紀錄：保留欄位順序，去掉學號、姓名、空欄名與空值。
        let rows = try ScholarshipRecordRow.decode("""
        {"rows":[[["","詳"],["學年期","1151"],["學號","B0000000"],["姓名","測試學生"],["申貸金額","36,582"],["審查狀態","已通過"],["備註",""]],
                 [["學號","B0000000"],["姓名","測試學生"]]]}
        """)
        expect(rows.count, 1, "row with only private fields dropped")
        expect(rows[0].fields.map(\.label), ["學年期", "申貸金額", "審查狀態"], "fields")
        expect(rows[0].title(kind: .loans), "115-1 就學貸款", "term title")
        expect(rows[0].statusField?.value, "已通過", "status")
        expect(rows[0].details.map(\.label), ["申貸金額"], "details")
        expect(ScholarshipRecordRow.tone("未通過"), .negative, "negative wins")
        expect(ScholarshipRecordRow.tone("已通過"), .positive, "positive")
        expect(ScholarshipRecordRow.tone("審查中"), .pending, "pending")
        expect(ScholarshipRecordRow.term("115-1"), "115-1", "already formatted")
        expect(try ScholarshipRecordRow.decode(#"{"rows":[]}"#).count, 0, "empty")

        // 下載：轉址只允許 acade／ccsys 的 https。
        let start = URL(string: "https://acade.niu.edu.tw/niu/utility/downloadFile.aspx?name=x.pdf")!
        expect(try ScholarshipDownloadService.nextHop(from: start, status: 200, location: nil), nil, "not a redirect")
        expect(try ScholarshipDownloadService.nextHop(from: start, status: 302, location: "/NIU/x.pdf")?.absoluteString,
               "https://acade.niu.edu.tw/NIU/x.pdf", "relative redirect")
        expect(try ScholarshipDownloadService.nextHop(from: start, status: 301, location: "https://ccsys.niu.edu.tw/a")?.host,
               "ccsys.niu.edu.tw", "ccsys allowed")
        for bad in ["http://acade.niu.edu.tw/a", "https://example.com/a", "https://ccsys1.niu.edu.tw/a",
                    "https://acade.niu.edu.tw:8443/a", "https://u@acade.niu.edu.tw/a", "//evil.example/a"] {
            do { _ = try ScholarshipDownloadService.nextHop(from: start, status: 302, location: bad); print("FAIL allowed \(bad)"); exit(1) }
            catch { expect(error as? ScholarshipError, .invalidResponse, bad) }
        }
        do { _ = try ScholarshipDownloadService.nextHop(from: start, status: 302, location: nil); print("FAIL no location"); exit(1) } catch {}
        expect(ScholarshipEndpoint.needsSchoolSignIn(start), true, "acade file in app")
        expect(ScholarshipEndpoint.needsSchoolSignIn(URL(string: "https://niuosa.niu.edu.tw/a.pdf")!), false, "public in browser")
        let pdf = Data("%PDF-1.4".utf8)
        expect(ScholarshipEndpoint.isPDF(status: 200, mimeType: "application/pdf", data: pdf), true, "pdf")
        expect(ScholarshipEndpoint.isPDF(status: 200, mimeType: "text/html", data: pdf), false, "html mime")
        expect(ScholarshipEndpoint.isPDF(status: 200, mimeType: "application/pdf", data: Data("<html>".utf8)), false, "html body")
        expect(ScholarshipEndpoint.isSignInPage(URL(string: "https://acade.niu.edu.tw/NIU/TimeoutPage.aspx")!), true, "timeout url")
        expect(ScholarshipEndpoint.isSignInPage(URL(string: "https://ccsys.niu.edu.tw/MvcTeam/Account/Login")!), true, "ccsys login")
        expect(ScholarshipEndpoint.isSignInPage(start), false, "file url")
        expect(ScholarshipEndpoint.isSignInPage(URL(string: "https://acade.niu.edu.tw/NIU/Login.aspx?GUID=abc")!), false, "GUID entry is fetched")
        expect(ScholarshipEndpoint.isSignInPage(URL(string: "https://acade.niu.edu.tw/NIU/Login.aspx")!), true, "plain login")
        expect(ScholarshipDownloadService.looksSignedOut(Data("<script>location='/NIU/TimeoutPage.aspx'</script>".utf8)), true, "timeout page")

        // 給 node 執行的正式頁面腳本。
        let scripts = ["list": ScholarshipPageScript.listExtract,
                       "recordsPrepare": ScholarshipPageScript.recordsPrepare,
                       "recordsExtract": ScholarshipPageScript.recordsExtract,
                       "inFrames": ScholarshipPageScript.inFrames("'ok'")]
        try JSONSerialization.data(withJSONObject: scripts).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("PASS: Taipei deadline boundaries, sorting, blank names, https links, record privacy and download hops (process TZ=UTC)")
    }
}
'''

dom = r'''
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const s = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const cell = (innerText, links = []) => ({innerText, querySelectorAll: sel => sel === 'a[href]' ? links : []});
const row = (cells, header = false) => ({cells, querySelector: sel => header && sel === 'th' ? {} : null});
const link = (innerText, href) => ({innerText, href});
const page = (path, rows, extra = {}) => ({
  location: {hostname: 'acade.niu.edu.tw', pathname: path}, readyState: 'complete',
  getElementById: id => id === 'DataGrid' ? (rows ? {rows} : null) : (extra[id] || null),
});
const run = (script, document, extra = {}) =>
  vm.runInNewContext(script, {window: {document, frames: []}, document, location: document.location, ...extra});
const heads = ['分類', '身分條件', '獎助學金名稱', '金額', '申請資格', '應繳資料', '注意事項', '申請期限', '相關辦法、文件、檔案'];
const list = page('/NIU/Application/SGM/SGM20/SGM2015_01.aspx', [
  row(heads.map(h => cell(h)), true),
  row(['獎學金', '低收入戶,中低收入戶,', '扶輪社獎助學金', '\u00a0', '1.在學學生\n2.成績75分以上', '在學證明', ' ', '2026/11/05 ~ 2027/02/03']
    .map(t => cell(t)).concat(cell('', [link('', ''), link('函、計畫、申請表', 'https://niuosa.niu.edu.tw/a.pdf'),
      link('申請表', 'https://acade.niu.edu.tw/niu/utility/downloadFile.aspx?name=x.pdf'), link('舊連結', 'http://example.com/')]))),
  row([' ', ' ', ' ', ' ', '就讀條件：大三以上', '在學證明正本', '受理網路報名', '2026/08/31 ~ 2026/09/18']
    .map(t => cell(t)).concat(cell('', [link('相關網站', 'https://service.taipower.com.tw/scholarship/')]))),
]);
const data = JSON.parse(run(s.list, list));
assert.equal(data.items.length, 2);
assert.equal(data.items[0]['獎助學金名稱'], '扶輪社獎助學金');
assert.equal(data.items[0]['申請資格'], '1.在學學生\n2.成績75分以上');
assert.equal(data.items[0]['金額'], '');
assert.deepEqual(data.items[0].links.map(l => l.label), ['函、計畫、申請表', '申請表']);
assert.equal(data.items[1]['獎助學金名稱'], '');
assert.equal(run(s.list, page('/NIU/MainFrame.aspx', [])), null);
assert.equal(run(s.list, page('/NIU/Application/SGM/SGM20/SGM2015_01.aspx', null)), null);

const storage = new Map();
const sessionStorage = {getItem: k => storage.get(k) ?? null, setItem: (k, v) => storage.set(k, v)};
let clicks = 0;
const year = {value: '115'};
const loans = page('/NIU/Application/SAC/SAC50/SAC5010_01.aspx', [
  row(['', '學年期', '學號', '姓名', '申貸金額', '審查狀態'].map(h => cell(h)), true),
  row(['詳', '1151', 'B0000000', '測試學生', '36,582', '已通過'].map(t => cell(t))),
], {QUERY_BTN1: {disabled: false, click: () => clicks++}, Q_APP_AYEAR: year});
let now = 1000;
const env = {sessionStorage, Date: {now: () => now}};
assert.equal(run(s.recordsExtract, loans, env), null, 'not searched yet');
assert.equal(run(s.recordsPrepare, loans, env), false);
assert.equal(clicks, 1);
assert.equal(year.value, '');
assert.equal(run(s.recordsPrepare, loans, env), false, 'still settling');
now += 2000;
assert.equal(run(s.recordsPrepare, loans, env), true);
assert.equal(clicks, 1, 'searched once');
assert.deepEqual(JSON.parse(run(s.recordsExtract, loans, env)).rows, [
  [['', '詳'], ['學年期', '1151'], ['學號', 'B0000000'], ['姓名', '測試學生'], ['申貸金額', '36,582'], ['審查狀態', '已通過']],
]);
const none = page('/NIU/Application/SGM/SGM20/SGM2050_01.aspx', [row([cell('學年期')], true), row([cell('查無符合資料!!')])]);
storage.set('niuRecordsQueried:/niu/application/sgm/sgm20/sgm2050_01.aspx', '1');
assert.deepEqual(JSON.parse(run(s.recordsExtract, none, env)).rows, []);
const child = {eval: () => 'ok', frames: []};
const top = {eval: () => null, frames: [child]};
assert.equal(vm.runInNewContext(s.inFrames, {window: top}), 'ok');
console.log('PASS: 獎助學金 page scripts against synthetic DOM');
'''

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    (folder / "Checks.swift").write_text(checks)
    (folder / "Doubles.swift").write_text(doubles)
    binary = folder / "checks"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                    "-default-isolation", "MainActor", "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
                    "-module-cache-path", str(folder / "ModuleCache"),
                    str(BASE / "Models/ScholarshipModels.swift"), str(BASE / "Services/ScholarshipDownloadService.swift"),
                    str(folder / "Doubles.swift"), str(folder / "Checks.swift"), "-o", str(binary)], check=True)
    scripts = folder / "scripts.json"
    subprocess.run([str(binary), str(scripts)], env={**os.environ, "TZ": "UTC"}, check=True, timeout=30)
    if shutil.which("node"):
        (folder / "dom.cjs").write_text(dom)
        subprocess.run(["node", str(folder / "dom.cjs"), str(scripts)], check=True, timeout=30)
    else:
        print("SKIP: node 不存在，未執行頁面腳本檢查")

# 靜態檢查：只放記憶體、DEBUG fixture、入口與日誌。
views = (BASE / "Views/ScholarshipViews.swift").read_text()
models = (BASE / "ViewModels/ScholarshipViewModels.swift").read_text()
reader = (BASE / "Services/AcadePageReader.swift").read_text()
for source in [views, models, reader]:
    assert "UserDefaults.standard.set" not in source and "FileManager" not in source, "資料只放記憶體"
assert ".onChange(of: account)" in views and "model.reset()" in views, "換帳號清掉紀錄"
assert "minHeight: 44" in views
assert "print(" not in reader.replace('print("[AcadePage] \\(event)")', ""), "日誌只走 trace"
assert "absoluteString" not in reader.split("private func trace", 1)[1].split("}", 1)[0]
fixture = (BASE / "Fixtures/ScholarshipUIFixture.swift").read_text()
assert fixture.startswith("#if DEBUG") and fixture.rstrip().endswith("#endif")
home = (ROOT / "Features/Home/Views/HomeView.swift").read_text()
features = home[home.index("private enum HomeFeatures"):]
features = features[:features.index("\n}")]
group = features[features.index('"申請"'):].split("]", 1)[0]
assert group.count("destination: .scholarships)") == features.count("destination: .scholarships)") == 1, "獎助學金只列在「申請」一次"
assert "case .scholarships: ScholarshipsEntryView()" in home
project = (ROOT / "NIU-App.xcodeproj/project.pbxproj").read_text()
for path in BASE.rglob("*.swift"):
    rel = str(path.relative_to(ROOT))
    assert project.count(f"/* {rel} in Sources */") == 2, rel
print("PASS: memory-only data, account reset, 44 pt targets, DEBUG fixture, home entry in 申請 and project wiring")
