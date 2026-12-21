#if DEBUG
import SwiftUI
import UIKit

/// 只用記憶體裡的合成資料，不連校務系統、不讀帳密。
/// 啟動參數：`-NIUScholarshipUIFixture <list|search|detail|records|records-loans|records-empty|loading|error>`
enum ScholarshipUIFixture {
    static var screen: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-NIUScholarshipUIFixture") else { return nil }
        return arguments.indices.contains(index + 1) ? arguments[index + 1] : "list"
    }

    static var requested: Bool { screen != nil }

    /// 期限相對於今天，讓受理中／即將開始／已截止都有資料。
    static func listJSON(now: Date = Date()) -> String {
        func day(_ offset: Int) -> String {
            let calendar = ScholarshipRules.calendar
            let date = calendar.date(byAdding: .day, value: offset, to: now) ?? now
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        let items: [[String: Any]] = [
            ["分類": "獎學金", "身分條件": "低收入戶,中低收入戶,", "獎助學金名稱": "示範清寒優秀獎學金",
             "金額": "每名 10,000 元", "申請資格": "1. 本校學士班在學學生。\n2. 前一學期學業成績 75 分以上，操行甲等。",
             "應繳資料": "申請表、在學證明、前一學期成績單、清寒證明。", "注意事項": "請於期限內將紙本送至學務處生活輔導組。",
             "申請期限": "\(day(-10)) ~ \(day(3))",
             "links": [["label": "申請辦法與申請表", "url": "https://acade.niu.edu.tw/NIU/fixture/downloadFile.aspx?name=demo.pdf"],
                       ["label": "學務處公告", "url": "https://www.niu.edu.tw/"]]],
            ["分類": "獎學金-民間捐贈", "身分條件": "無申請資格限制,", "獎助學金名稱": "示範基金會圓夢獎學金",
             "金額": "", "申請資格": "大學部在學學生，各科成績 70 分以上。", "應繳資料": "申請表、成績單、自傳。",
             "注意事項": "", "申請期限": "\(day(-2)) ~ \(day(40))", "links": []],
            ["分類": "獎學金", "身分條件": "原住民,身心障礙,特殊境遇家庭,家庭突遭變故", "獎助學金名稱": "示範地方文教基金會獎學金",
             "金額": "每名 5,000 元", "申請資格": "設籍本縣之在學學生。", "應繳資料": "申請表、戶籍謄本。",
             "注意事項": "", "申請期限": "\(day(5)) ~ \(day(30))", "links": []],
            ["分類": "助學金", "身分條件": "", "獎助學金名稱": "", "金額": "", "申請資格": "就讀條件：大三以上",
             "應繳資料": "在學證明正本", "注意事項": "受理網路報名", "申請期限": "", "links": []],
            ["分類": "獎助學金-生活助學金", "身分條件": "弱勢學生,", "獎助學金名稱": "示範生活助學金",
             "金額": "每月 6,000 元", "申請資格": "經濟弱勢學生，需配合生活服務學習。", "應繳資料": "申請表、家庭年收入證明。",
             "注意事項": "", "申請期限": "\(day(-60)) ~ \(day(-30))", "links": []]
        ]
        return json(["items": items])
    }

    static func recordsJSON(_ kind: ScholarshipRecordKind, empty: Bool) -> String {
        guard !empty, kind == .loans else { return json(["rows": []]) }
        let row: [[String]] = [["", "詳"], ["學年期", "1151"], ["學號", "B0000000"], ["姓名", "測試學生"],
                               ["系所年級", "大學資工1"], ["應繳金額", "31,582"], ["加貸金額", "5000"],
                               ["申貸金額", "36,582"], ["審查狀態", "已通過"], ["家庭所得級距", "家庭所得120萬元以下"]]
        let older: [[String]] = [["學年期", "1142"], ["系所年級", "大學資工1"], ["申貸金額", "30,120"], ["審查狀態", "審查中"], ["備註", ""]]
        return json(["rows": [row, older]])
    }

    private static func json(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8), as: UTF8.self)
    }

    static func samplePDF(title: String) -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { context in
            context.beginPage()
            let text = "\(title)\n\n離線測試用的合成 PDF，沒有真實學生資料。" as NSString
            text.draw(in: CGRect(x: 48, y: 64, width: 499, height: 700),
                      withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
    }

    static func dependencies(screen: String) -> ScholarshipDependencies {
        ScholarshipDependencies(
            currentSession: { "fixture" },
            currentAccount: { "fixture" },
            recordsLoader: { kind in
                { _ in
                    try await Task.sleep(for: .milliseconds(300))
                    return recordsJSON(kind, empty: screen == "records-empty")
                }
            },
            download: { url, _ in
                try await Task.sleep(for: .milliseconds(500))
                return samplePDF(title: url.lastPathComponent)
            }
        )
    }
}

struct ScholarshipUIFixtureRoot: View {
    private let screen = ScholarshipUIFixture.screen ?? "list"
    @StateObject private var list: ScholarshipListModel

    init() {
        let screen = ScholarshipUIFixture.screen ?? "list"
        _list = StateObject(wrappedValue: .list(ScholarshipUIFixture.dependencies(screen: screen),
            loader: { _ in
                switch screen {
                case "loading": try await Task.sleep(for: .seconds(3600))
                case "error": throw URLError(.notConnectedToInternet)
                default: try await Task.sleep(for: .milliseconds(300))
                }
                return ScholarshipUIFixture.listJSON()
            }))
    }

    var body: some View {
        let dependencies = ScholarshipUIFixture.dependencies(screen: screen)
        NavigationStack {
            switch screen {
            case "detail":
                if let item = try? ScholarshipRules.decodeList(ScholarshipUIFixture.listJSON()).first {
                    ScholarshipDetailView(scholarship: item, dependencies: dependencies)
                }
            case "records":
                ScholarshipRecordsHubView(dependencies: dependencies)
            case "records-loans", "records-empty":
                ScholarshipRecordsView(kind: screen == "records-empty" ? .applications : .loans,
                                       dependencies: dependencies)
            default:
                ScholarshipListView(model: list, dependencies: dependencies,
                                    initialQuery: screen == "search" ? "不存在的名稱" : "")
            }
        }
    }
}
#endif
