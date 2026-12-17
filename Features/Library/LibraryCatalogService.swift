import Foundation

nonisolated struct LibraryBook: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let author: String
    let publisher: String
    let year: String
    let classNumber: String
    /// Only an e-book: there is no printed copy to find on a shelf.
    let isEBookOnly: Bool

    var webURL: URL { URL(string: "https://webpacx.niu.edu.tw/bookDetail/\(id)")! }
}

nonisolated struct LibraryHolding: Identifiable, Hashable, Sendable {
    let id: String
    let library: String
    let room: String
    let callNumber: String
    let status: String
    let dueDate: String
    let isOnShelf: Bool

    var location: String { [library, room].filter { !$0.isEmpty }.joined(separator: " ") }
}

nonisolated enum LibrarySearchField: String, CaseIterable, Identifiable, Sendable {
    case keyword = "FullText", title = "TI", author = "PN", subject = "SU", isbn = "ISBN"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .keyword: "關鍵字"
        case .title: "書名"
        case .author: "作者"
        case .subject: "主題"
        case .isbn: "ISBN"
        }
    }
}

nonisolated struct LibrarySearchQuery: Hashable, Sendable {
    var keyword: String
    var field: LibrarySearchField
    /// Facet index (such as `LANG`) to the chosen value; one value per facet.
    var filters: [String: String] = [:]
    var startYear: Int?
    var endYear: Int?
    /// Leave out e-books and other records without a printed copy in a library.
    var physicalOnly = false

    var activeFilterCount: Int {
        filters.count + (startYear != nil || endYear != nil ? 1 : 0) + (physicalOnly ? 1 : 0)
    }
}

nonisolated struct LibraryFacet: Identifiable, Hashable, Sendable {
    struct Option: Identifiable, Hashable, Sendable {
        let value: String
        let label: String
        let count: Int
        var id: String { value }
    }

    let index: String
    let title: String
    let options: [Option]
    var id: String { index }
}

nonisolated struct LibrarySearchPage: Sendable {
    let books: [LibraryBook]
    let total: Int
    let pageNo: Int
    let totalPage: Int
    /// Only the first page asks for facets; later pages leave these empty.
    let facets: [LibraryFacet]
    let yearRange: ClosedRange<Int>?
}

nonisolated enum LibraryCatalogError: LocalizedError {
    case unavailable
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unavailable: "館藏查詢系統暫時無法連線，請稍後再試"
        case .invalidResponse: "館藏查詢系統回應格式不符，請稍後再試"
        }
    }
}

/// The library OPAC (HyWeb webpacx) answers GraphQL anonymously once a page visit has
/// created a `HYSESSION` cookie; every request must echo that session's CSRF token.
actor LibraryCatalogService {
    static let shared = LibraryCatalogService()

    private static let base = URL(string: "https://webpacx.niu.edu.tw/")!
    private static let endpoint = URL(string: "https://webpacx.niu.edu.tw/api/HyLibWS/graphql")!
    private static let pageSize = 20

    private let session: URLSession
    private var csrfToken: String?
    private var labels: [String: Any] = [:]
    private var physicalCollections: [String: [String]] = [:]

    init() {
        // Ephemeral keeps the session cookie in memory only; it carries no user identity.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.useDeviceUserAgent()
        session = URLSession(configuration: configuration)
    }

    /// Facets shown as filters, in display order. The school's grouping also returns
    /// RangeYEAR, which becomes the year range instead.
    private static let facetTitles: [(index: String, title: String)] = [
        ("LANG", "語言"), ("CLN", "資料類型"), ("LOC", "館別"),
        ("PN", "作者"), ("SU", "主題"), ("SE", "叢書")
    ]

    func search(_ request: LibrarySearchQuery, page: Int) async throws -> LibrarySearchPage {
        // The first page also fetches facets in the same request; they follow the active filters.
        let grouping = page == 1 ? "queryGrouping(Input: $form) { groupList { index list { title value cnt } } }" : ""
        let query = """
        query search($form: SearchForm) { search(Input: $form) {
          info { total pageNo totalPage }
          list { values { ref { key value } } } } \(grouping) }
        """
        var form: [String: Any] = ["searchField": [request.field.rawValue], "searchInput": [request.keyword],
                                   "pageNo": page, "limit": Self.pageSize]
        let filters = request.filters.sorted { $0.key < $1.key }
        if !filters.isEmpty {
            form["filterField"] = filters.map(\.key)
            form["filterValue"] = filters.map(\.value)
        }
        if let year = request.startYear { form["startYear"] = String(year) }
        if let year = request.endYear { form["endYear"] = String(year) }
        if request.physicalOnly {
            let codes = try await collections(for: request)
            guard !codes.isEmpty else {
                return LibrarySearchPage(books: [], total: 0, pageNo: 1, totalPage: 0, facets: [], yearRange: nil)
            }
            form["cln"] = codes
        }
        let data: SearchData = try await graphQL(query, variables: ["form": form])
        guard let result = data.search else { throw LibraryCatalogError.invalidResponse }
        let books = result.list.values.compactMap { row -> LibraryBook? in
            let fields = row.fields
            guard let id = Int(fields["sid"] ?? ""), let title = nonEmpty(fields["title"]) else { return nil }
            let types = fields["dataType"] ?? ""
            return LibraryBook(
                id: id, title: title, author: fields["author"] ?? "",
                publisher: fields["publisher"] ?? "", year: fields["pubyear2"] ?? "",
                classNumber: fields["classno"] ?? "",
                isEBookOnly: types.contains("ebook") && fields["isCanLend"] != "Y"
            )
        }
        let groups = data.queryGrouping?.groupList ?? []
        let facets = Self.facetTitles.compactMap { index, title -> LibraryFacet? in
            guard let group = groups.first(where: { $0.index == index }) else { return nil }
            let options = group.list.compactMap { item -> LibraryFacet.Option? in
                guard let value = nonEmpty(item.value) else { return nil }
                return LibraryFacet.Option(value: value, label: label(item.title ?? value), count: item.cnt ?? 0)
            }
            // A single option narrows nothing, unless it is the one already chosen.
            guard options.count > 1 || request.filters[index] != nil else { return nil }
            return LibraryFacet(index: index, title: title, options: options)
        }
        let years = groups.first { $0.index == "RangeYEAR" }?.list.compactMap { Int($0.value ?? "") } ?? []
        // The school reports 0 as the minimum when a record lacks a year.
        var yearRange: ClosedRange<Int>?
        if let low = years.min(), let high = years.max(), max(low, 1900) < high {
            yearRange = max(low, 1900)...high
        }
        return LibrarySearchPage(books: books, total: result.info.total,
                                 pageNo: result.info.pageNo, totalPage: result.info.totalPage,
                                 facets: facets, yearRange: yearRange)
    }

    /// Codes like `common:webpac.tablelanguage.2` are i18n keys; the page ships their Chinese text.
    private func label(_ key: String) -> String {
        guard key.hasPrefix("common:") else { return key }
        var node: Any? = labels
        for part in key.dropFirst("common:".count).split(separator: ".") {
            node = (node as? [String: Any])?[String(part)]
        }
        return node as? String ?? key
    }

    /// Holdings for several records in one request, one GraphQL alias per record, so a
    /// result page can show availability without a request per row.
    func holdings(of ids: [Int]) async throws -> [Int: [LibraryHolding]] {
        let ids = Array(Set(ids)).sorted()
        guard !ids.isEmpty else { return [:] }
        let parameters = ids.map { "$f\($0): HoldForm" }.joined(separator: ", ")
        let fields = ids.map {
            "h\($0): getHoldByKeepSite(Input: $f\($0)) { list { values { ref { key value } } } }"
        }.joined(separator: " ")
        var variables: [String: Any] = [:]
        for id in ids {
            variables["f\(id)"] = ["marcId": id, "pageNo": 1, "limit": 100, "keepSiteId": 0]
        }
        let data: [String: HoldData.Result?] = try await graphQL(
            "query holdings(\(parameters)) { \(fields) }", variables: variables)
        var result: [Int: [LibraryHolding]] = [:]
        for id in ids {
            guard let entry = data["h\(id)"] else { throw LibraryCatalogError.invalidResponse }
            result[id] = entry.map(Self.holdings) ?? []
        }
        return result
    }

    private static func holdings(_ result: HoldData.Result) -> [LibraryHolding] {
        result.list.values.enumerated().map { index, row in
            let fields = row.fields
            return LibraryHolding(
                id: nonEmpty(fields["holdId"]) ?? nonEmpty(fields["barcode"]) ?? "\(index)",
                library: fields["keepSiteLabelName"] ?? "",
                room: fields["keepRoomLabelName"] ?? "",
                callNumber: fields["callNumber"] ?? "",
                status: fields["bookStatusLabelName"] ?? "",
                dueDate: fields["statusExpire"] ?? "",
                isOnShelf: fields["bookStatusName"] == "common:webpac.book_status.1"
            )
        }
    }

    /// E-books carry no collection code, so every printed copy matches one of the codes
    /// found for this keyword. Several `cln` values are combined with OR.
    private func collections(for request: LibrarySearchQuery) async throws -> [String] {
        let key = request.field.rawValue + "\u{1}" + request.keyword
        if let codes = physicalCollections[key] { return codes }
        let query = "query g($form: SearchForm) { queryGrouping(Input: $form) { groupList { index list { title value cnt } } } }"
        let form: [String: Any] = ["searchField": [request.field.rawValue], "searchInput": [request.keyword]]
        let data: SearchData = try await graphQL(query, variables: ["form": form])
        let codes = data.queryGrouping?.groupList.first { $0.index == "CLN" }?.list
            .compactMap { nonEmpty($0.value) }.filter { $0 != "EB" } ?? []
        physicalCollections[key] = codes
        return codes
    }

    // MARK: - Transport

    private func graphQL<T: Decodable>(_ query: String, variables: [String: Any]) async throws -> T {
        do {
            return try await post(query, variables: variables)
        } catch LibraryCatalogError.unavailable where csrfToken != nil {
            // The school session may have expired; start a fresh one once.
            csrfToken = nil
            return try await post(query, variables: variables)
        }
    }

    private func post<T: Decodable>(_ query: String, variables: [String: Any]) async throws -> T {
        let token = try await currentToken()
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-CSRF-Token")
        request.setValue("https://webpacx.niu.edu.tw", forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw LibraryCatalogError.unavailable }
        guard let payload = try? JSONDecoder().decode(Response<T>.self, from: data),
              let result = payload.data else { throw LibraryCatalogError.invalidResponse }
        return result
    }

    private func currentToken() async throws -> String {
        if let csrfToken { return csrfToken }
        let (data, response) = try await session.data(from: Self.base)
        let marker = #"<script id="__NEXT_DATA__" type="application/json">"#
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let start = html.range(of: marker)?.upperBound,
              let end = html.range(of: "</script>", range: start..<html.endIndex)?.lowerBound,
              let next = try? JSONSerialization.jsonObject(with: Data(html[start..<end].utf8)) as? [String: Any],
              let props = (next["props"] as? [String: Any])?["pageProps"] as? [String: Any],
              let token = (props["session"] as? [String: Any])?["csrfToken"] as? String, !token.isEmpty else {
            throw LibraryCatalogError.unavailable
        }
        let i18n = props["initialI18nStore"] as? [String: Any]
        labels = ((i18n?["zh"] as? [String: Any])?["common"] as? [String: Any]) ?? [:]
        csrfToken = token
        return token
    }
}

// MARK: - Wire format

private nonisolated func nonEmpty(_ text: String?) -> String? {
    guard let text, !text.isEmpty else { return nil }
    return text
}

private nonisolated struct Response<T: Decodable>: Decodable {
    let data: T?
}

private nonisolated struct Row: Decodable {
    struct Pair: Decodable {
        let key: String
        let value: String?
    }
    let ref: [Pair]

    var fields: [String: String] {
        Dictionary(ref.map { ($0.key, Self.clean($0.value ?? "")) }, uniquingKeysWith: { first, _ in first })
    }

    /// Catalog fields arrive padded and with doubled spaces from MARC records.
    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private nonisolated struct Rows: Decodable {
    let values: [Row]
}

private nonisolated struct SearchData: Decodable {
    struct Info: Decodable {
        let total: Int
        let pageNo: Int
        let totalPage: Int
    }
    struct Result: Decodable {
        let info: Info
        let list: Rows
    }
    struct Group: Decodable {
        struct Item: Decodable {
            let title: String?
            let value: String?
            let cnt: Int?
        }
        let index: String
        let list: [Item]
    }
    struct Grouping: Decodable {
        let groupList: [Group]
    }
    let search: Result?
    let queryGrouping: Grouping?
}

private nonisolated struct HoldData: Decodable {
    struct Result: Decodable {
        let list: Rows
    }
    let getHoldByKeepSite: Result?
}
