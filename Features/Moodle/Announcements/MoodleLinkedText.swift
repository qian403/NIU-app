import SwiftUI

/// Moodle HTML as readable text runs that keep `<a href>` links and turn bare
/// addresses into links, so a teacher's form or shared-file link can be opened.
/// Only http and https with a host are ever linked.
nonisolated enum MoodleLinkedText {
    struct Run: Equatable {
        var text: String
        var url: URL?
    }

    private static let open: Character = "\u{E000}"
    private static let close: Character = "\u{E001}"
    private static let anchor = try? NSRegularExpression(
        pattern: #"(?is)<a\b[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))[^>]*>(.*?)</a\s*>"#)
    // Stops at whitespace, markup, quotes and Chinese punctuation.
    private static let bare = try? NSRegularExpression(
        pattern: "https?://[^\\s<>\"'，。、）)」』！？；：\u{E000}\u{E001}]+", options: .caseInsensitive)
    private static let marker = try? NSRegularExpression(pattern: "\u{E000}([0-9]+)\u{E001}")

    static func linkableURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func runs(_ html: String) -> [Run] {
        // Private-use markers stand in for anchors while the rest is flattened.
        var source = html.filter { $0 != open && $0 != close }
        var links: [Run] = []
        if let anchor {
            let matches = anchor.matches(in: source, range: NSRange(source.startIndex..., in: source))
            for match in matches.reversed() {
                guard let whole = Range(match.range, in: source) else { continue }
                let href = (1...3).lazy.compactMap { Range(match.range(at: $0), in: source) }.first
                    .map { MoodleSearch.decodeEntities(String(source[$0])) } ?? ""
                let labelHTML = Range(match.range(at: 4), in: source).map { String(source[$0]) } ?? ""
                guard let url = linkableURL(href) else {
                    source.replaceSubrange(whole, with: labelHTML)
                    continue
                }
                let label = flatten(labelHTML).trimmingCharacters(in: .whitespacesAndNewlines)
                links.append(Run(text: label.isEmpty ? url.absoluteString : label, url: url))
                source.replaceSubrange(whole, with: "\(open)\(links.count - 1)\(close)")
            }
        }
        return split(flatten(source), links: links)
    }

    private static func flatten(_ html: String) -> String {
        MoodleRichText.runs(html).map { MoodleRichText.scripted($0.text, $0.position) ?? $0.text }.joined()
    }

    private static func split(_ text: String, links: [Run]) -> [Run] {
        var runs: [Run] = []
        func appendText(_ value: Substring) {
            guard !value.isEmpty else { return }
            if let last = runs.last, last.url == nil {
                runs[runs.count - 1].text += value
            } else {
                runs.append(Run(text: String(value), url: nil))
            }
        }
        func appendBare(_ value: Substring) {
            var cursor = value.startIndex
            let matches = bare?.matches(in: String(value), range: NSRange(value.startIndex..., in: value)) ?? []
            for match in matches {
                guard let range = Range(match.range, in: value) else { continue }
                var address = value[range]
                // Sentence punctuation after an address is not part of it.
                while let last = address.last, ".,;:!?".contains(last) { address.removeLast() }
                appendText(value[cursor..<range.lowerBound])
                if let url = linkableURL(String(address)) {
                    runs.append(Run(text: String(address), url: url))
                } else {
                    appendText(address)
                }
                cursor = address.endIndex
            }
            appendText(value[cursor...])
        }
        var cursor = text.startIndex
        let matches = marker?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        for match in matches {
            guard let range = Range(match.range, in: text), let number = Range(match.range(at: 1), in: text) else { continue }
            appendBare(text[cursor..<range.lowerBound])
            if let index = Int(text[number]), links.indices.contains(index) {
                runs.append(links[index])
            }
            cursor = range.upperBound
        }
        appendBare(text[cursor...])
        return runs
    }

    static func attributed(_ runs: [Run]) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            if let url = run.url {
                part.link = url
                part.underlineStyle = .single
            }
            result += part
        }
        return result
    }
}

/// Selectable message text whose links open through `moodleLinkHandling()`.
struct MoodleLinkedTextView: View {
    let html: String
    var placeholder = "（無內文）"

    var body: some View {
        let runs = MoodleLinkedText.runs(html)
        Text(runs.isEmpty ? AttributedString(placeholder) : MoodleLinkedText.attributed(runs))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MoodleLinkTarget: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
}

/// M 園區 pages open in the signed-in web view; everything else in the system browser.
/// Never logs the address, which may carry a teacher's share key.
private struct MoodleLinkHandling: ViewModifier {
    @State private var target: MoodleLinkTarget?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let url = MoodleLinkedText.linkableURL(url.absoluteString) else { return .discarded }
                if url.host?.lowercased() == "euni.niu.edu.tw" {
                    target = MoodleLinkTarget(url: url)
                    return .handled
                }
                return .systemAction(url)
            })
            .navigationDestination(item: $target) { target in
                MoodleWebPageView(title: "M 園區", targetURL: target.url.absoluteString)
            }
    }
}

extension View {
    func moodleLinkHandling() -> some View { modifier(MoodleLinkHandling()) }
}
