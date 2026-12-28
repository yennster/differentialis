import Foundation

/// Stand-ins for what a pass takes out of a document's source before it is read as Markdown. A marker
/// that ends up where it can't be replaced by a block, such as inside code, turns back into its source,
/// so nothing a document says is lost.
struct MarkdownMarkers: Sendable {
    private let word: String
    private(set) var sources: [String] = []

    /// The word is random, so that a document can't hold a marker of its own.
    init(for text: String) {
        var word: String
        repeat { word = "m" + String(UInt64.random(in: .min ... .max), radix: 36) + "x" } while text.contains(word)
        self.word = word
    }

    /// A marker for the source. The punctuation around it, as around `[^1]` or `{x}`, keeps emphasis
    /// beside it working.
    mutating func add(_ source: String) -> String {
        sources.append(source)
        return "‹\(word)\(sources.count - 1)›"
    }

    /// The text cut at each marker: plain text, or the number of the marker there.
    func pieces(_ text: String) -> [(text: String, marker: Int?)] {
        guard text.contains(word) else { return [(text, nil)] }
        let parts = text.components(separatedBy: "‹" + word)
        var pieces: [(text: String, marker: Int?)] = parts[0].isEmpty ? [] : [(parts[0], nil)]
        for part in parts.dropFirst() {
            let digits = part.prefix { $0 != "›" }
            guard digits.endIndex < part.endIndex, let index = Int(digits), sources.indices.contains(index) else { continue }
            pieces.append((sources[index], index))
            let rest = part[part.index(after: digits.endIndex)...]
            if !rest.isEmpty { pieces.append((String(rest), nil)) }
        }
        return pieces
    }

    /// The text with every marker as its source.
    func written(_ text: String) -> String {
        text.contains(word) ? pieces(text).map(\.text).joined() : text
    }

    /// An address, in which the parser writes a marker's punctuation as percent codes.
    func written(address: String) -> String {
        guard address.contains(word) else { return address }
        return written(address.replacingOccurrences(of: "%E2%80%B9" + word, with: "‹" + word)
            .replacingOccurrences(of: "%E2%80%BA", with: "›"))
    }

    /// The markers a block consists of, if it holds nothing else. Markers indented like code come as one
    /// block.
    func only(_ block: MarkdownBlock) -> [Int]? {
        let text: String
        switch block.content {
        case .paragraph(let paragraph): text = paragraph.plain
        case .code(nil, let code): text = code
        default: return nil
        }
        guard text.contains(word) else { return nil }
        let pieces = pieces(text)
        guard pieces.allSatisfy({ $0.marker != nil || $0.text.allSatisfy(\.isWhitespace) }) else { return nil }
        return pieces.compactMap(\.marker)
    }

    /// The block with its markers replaced: in running text by what `span` makes of them, and elsewhere
    /// by their source.
    func replacing(in block: MarkdownBlock, _ span: (Int, MarkdownSpan) -> MarkdownSpan) -> MarkdownBlock {
        func replace(_ text: MarkdownText) -> MarkdownText {
            var result = MarkdownText()
            for old in text.spans {
                var old = old
                old.link = old.link.map(written(address:))
                old.image = old.image.map(written(address:))
                for piece in pieces(old.text) {
                    var part = old
                    part.text = piece.text
                    if let marker = piece.marker, old.image == nil, old.style.isDisjoint(with: [.code, .html]) {
                        part = span(marker, part)
                    }
                    result.append(part)
                }
            }
            return result
        }
        var block = block
        switch block.content {
        case .heading(let level, let text): block.content = .heading(level: level, replace(text))
        case .paragraph(let text): block.content = .paragraph(replace(text))
        case .code(let language, let text): block.content = .code(language: language.map { written($0) }, written(text))
        case .html(let text): block.content = .html(written(text))
        case .table(var table):
            table.rows = table.rows.map { $0.map(replace) }
            block.content = .table(table)
        case .rule, .component, .output: break
        }
        return block
    }
}
