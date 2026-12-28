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

    private static let start = Array("‹".utf8), end = Array("›".utf8)

    /// Whether the text holds a marker. By bytes, since a mark or joiner beside one makes a single
    /// `Character` of the two, which text search then misses.
    private func isMarked(_ text: String) -> Bool { firstWord(ArraySlice(Array(text.utf8))) != nil }

    private func firstWord(_ bytes: ArraySlice<UInt8>) -> Int? {
        let word = Array(word.utf8)
        var index = bytes.startIndex
        while index + word.count <= bytes.endIndex {
            if bytes[index] == word[0], bytes[index...].starts(with: word) { return index }
            index += 1
        }
        return nil
    }

    /// The text cut at each marker: plain text, or the number of the marker there.
    func pieces(_ text: String) -> [(text: String, marker: Int?)] {
        var rest = ArraySlice(Array(text.utf8))
        var pieces: [(text: String, marker: Int?)] = []
        var plain: [UInt8] = []
        func endPlain() {
            if !plain.isEmpty { pieces.append((String(decoding: plain, as: UTF8.self), nil)) }
            plain = []
        }
        while let found = firstWord(rest) {
            let after = rest[(found + word.utf8.count)...]
            let digits = after.prefix { (0x30...0x39).contains($0) }
            if rest[..<found].suffix(3).elementsEqual(Self.start), after[digits.endIndex...].starts(with: Self.end),
               let index = Int(String(decoding: digits, as: UTF8.self)), sources.indices.contains(index) {
                plain += rest[..<(found - 3)]
                endPlain()
                pieces.append((sources[index], index))
                rest = after[(digits.endIndex + 3)...]
            } else {
                plain += rest[..<after.startIndex]
                rest = after
            }
        }
        plain += rest
        endPlain()
        return pieces.isEmpty ? [("", nil)] : pieces
    }

    /// The text with every marker as its source.
    func written(_ text: String) -> String {
        isMarked(text) ? pieces(text).map(\.text).joined() : text
    }

    /// An address, in which the parser writes a marker's punctuation as percent codes.
    func written(address: String) -> String {
        guard isMarked(address) else { return address }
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
        guard isMarked(text) else { return nil }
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
