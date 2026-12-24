import Foundation

/// A run of text in one style. Text is what a reader sees, so an image's is its alternative text.
struct MarkdownSpan: Hashable, Sendable {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let bold = Style(rawValue: 1)
        static let italic = Style(rawValue: 2)
        static let strikethrough = Style(rawValue: 4)
        static let code = Style(rawValue: 8)
        /// An HTML tag, shown as written: the preview runs and loads nothing from a document.
        static let html = Style(rawValue: 16)
    }

    var text: String
    var style: Style = []
    /// Where a link goes.
    var link: String?
    /// Where an image is. It is never loaded.
    var image: String?
}

struct MarkdownText: Hashable, Sendable {
    var spans: [MarkdownSpan]

    init(_ spans: [MarkdownSpan] = []) { self.spans = spans }

    var plain: String { spans.map(\.text).joined() }
}

struct MarkdownTable: Hashable, Sendable {
    enum Alignment: Hashable, Sendable { case left, center, right }

    var alignments: [Alignment]
    /// The header first.
    var rows: [[MarkdownText]]
}

/// One heading, paragraph, code block, or table, with the quotes and list items around it. A
/// document is a flat list of these, so two versions line up block by block.
struct MarkdownBlock: Hashable, Sendable {
    enum Content: Hashable, Sendable {
        case heading(level: Int, MarkdownText)
        case paragraph(MarkdownText)
        case code(language: String?, String)
        case html(String)
        case rule
        case table(MarkdownTable)
    }

    enum Container: Hashable, Sendable {
        case quote
        case item(Item)
    }

    struct Item: Hashable, Sendable {
        /// Its number in an ordered list; nil for a bullet.
        var number: Int?
        /// The block is the item's first, so it carries the marker.
        var isStart: Bool
        /// The item is its list's first.
        var startsList: Bool
        /// A task's checkbox, on the item's first block.
        var isChecked: Bool?
    }

    /// Outermost first.
    var containers: [Container] = []
    var content: Content

    /// What the block says, for matching it with an edited version.
    var plain: String {
        switch content {
        case .heading(_, let text), .paragraph(let text): return text.plain
        case .code(_, let text), .html(let text): return text
        case .rule: return ""
        case .table(let table):
            return table.rows.map { $0.map(\.plain).joined(separator: " ") }.joined(separator: "\n")
        }
    }

    /// The document's distinct link targets, in order.
    var links: [String] {
        let texts: [MarkdownText]
        switch content {
        case .heading(_, let text), .paragraph(let text): texts = [text]
        case .table(let table): texts = table.rows.flatMap { $0 }
        case .code, .html, .rule: texts = []
        }
        var seen = Set<String>()
        return texts.flatMap(\.spans).compactMap(\.link).filter { seen.insert($0).inserted }
    }

    /// Takes the `[ ]` or `[x]` off the front of a list item's first paragraph and makes it the item's
    /// checkbox.
    mutating func readTaskMarker() {
        guard case .paragraph(var text) = content, case .item(var item)? = containers.last, item.isStart,
              let first = text.spans.first, first.style.isEmpty, first.link == nil, first.image == nil
        else { return }
        let marker = first.text.prefix(4)
        guard marker.count == 4, marker.last == " " else { return }
        switch marker.prefix(3) {
        case "[ ]": item.isChecked = false
        case "[x]", "[X]": item.isChecked = true
        default: return
        }
        text.spans[0].text.removeFirst(4)
        if text.spans[0].text.isEmpty { text.spans.removeFirst() }
        containers[containers.count - 1] = .item(item)
        content = .paragraph(text)
    }

    /// Two blocks with the same key read the same. An ordered item's number is left out, so adding an
    /// item doesn't mark every one below it. Compared by bytes, as the text diff does.
    var key: ExactText {
        var key = ""
        func add(_ field: String) {
            key += "\(field.utf8.count):"
            key += field
        }
        func add(_ text: MarkdownText) {
            add("\(text.spans.count)")
            for span in text.spans {
                add(span.text)
                add("\(span.style.rawValue)")
                add(span.link.map { "l" + $0 } ?? "")
                add(span.image.map { "i" + $0 } ?? "")
            }
        }
        for container in containers {
            switch container {
            case .quote: add("quote")
            case .item(let item):
                add((item.number == nil ? "bullet" : "number") + (item.isStart ? " start" : "")
                    + (item.isChecked.map { $0 ? " checked" : " unchecked" } ?? ""))
            }
        }
        switch content {
        case .heading(let level, let text): add("heading \(level)"); add(text)
        case .paragraph(let text): add("paragraph"); add(text)
        case .code(let language, let text): add("code"); add(language ?? ""); add(text)
        case .html(let text): add("html"); add(text)
        case .rule: add("rule")
        case .table(let table):
            add("table \(table.alignments)")
            for row in table.rows {
                add("row \(row.count)")
                for cell in row { add(cell) }
            }
        }
        return ExactText(key)
    }
}

/// Settings some tools keep between `---` lines at the top of a Markdown file. Read as Markdown they
/// would turn into a rule and a large heading.
enum MarkdownFrontMatter {
    static func split(_ text: String) -> (yaml: String, body: String)? {
        guard text.hasPrefix("---") else { return nil }
        let lines = LineDiff.split(text)
        func isFence(_ line: String, _ fence: String) -> Bool {
            line.hasPrefix(fence) && line.dropFirst(3).allSatisfy(\.isWhitespace)
        }
        guard lines.count > 2, isFence(lines[0], "---"), !LineMatchOptions.isBlank(lines[1]),
              let end = lines.dropFirst().firstIndex(where: { isFence($0, "---") || isFence($0, "...") }),
              end > 1, lines[1..<end].contains(where: { $0.contains(":") }) else { return nil }
        return (lines[1..<end].joined(separator: "\n"), lines[(end + 1)...].joined(separator: "\n"))
    }
}
