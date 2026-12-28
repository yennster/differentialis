import Foundation

/// The kinds of alert GitHub makes of a quote whose first line is `[!NOTE]`.
enum MarkdownAlert: String, CaseIterable, Hashable, Sendable {
    case note, tip, important, warning, caution

    var label: String { rawValue.capitalized }

    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.bubble"
        case .warning: "exclamationmark.triangle"
        case .caution: "exclamationmark.octagon"
        }
    }

    /// Takes the marker off the front of a quote's first paragraph, which can leave it empty. As on GitHub
    /// the marker has to be alone on its line: `lineEnd` is how long the paragraph's first line is.
    static func take(from text: inout MarkdownText, lineEnd: Int?) -> MarkdownAlert? {
        guard let first = text.spans.first, first.style.isEmpty, first.link == nil, first.image == nil,
              first.text.hasPrefix("[!"), let end = first.text.prefix(16).firstIndex(of: "]"),
              let alert = MarkdownAlert(rawValue: first.text[..<end].dropFirst(2).lowercased()) else { return nil }
        let after = first.text[first.text.index(after: end)...]
        let line = first.text[..<end].count + 1
        guard lineEnd.map({ $0 == line }) ?? (after.isEmpty && text.spans.count == 1) else { return nil }
        text.spans[0].text = String(after.drop(while: \.isWhitespace))
        if text.spans[0].text.isEmpty { text.spans.removeFirst() }
        return alert
    }
}
