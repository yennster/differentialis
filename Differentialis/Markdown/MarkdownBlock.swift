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
    /// Where an image is.
    var image: String?
    /// The `MarkdownPicture` found there.
    var picture: String?
    /// The footnote it refers to; the text is that note's number.
    var note: String?
    /// The formula it is; the text is the formula's source.
    var formula: MarkdownFormula?

    func looksLike(_ other: MarkdownSpan) -> Bool {
        style == other.style && link == other.link && image == other.image && picture == other.picture && note == nil && other.note == nil
            && formula == other.formula
    }
}

struct MarkdownText: Hashable, Sendable {
    var spans: [MarkdownSpan]

    init(_ spans: [MarkdownSpan] = []) { self.spans = spans }

    var plain: String { spans.map(\.text).joined() }

    /// What ranges in this text count. Not `plain`'s characters, which are fewer where a character is
    /// made of parts of two spans.
    var characters: [Character] { spans.flatMap(\.text) }
    var count: Int { spans.reduce(0) { $0 + $1.text.count } }

    /// Adds a span the way it reads: text that looks the same becomes one span, and a combining mark
    /// at the start of a span joins the character before it.
    mutating func append(_ span: MarkdownSpan) {
        guard !span.text.isEmpty else { return }
        guard let last = spans.last else { spans.append(span); return }
        // Two formulas side by side stay two.
        if span.formula == nil, last.looksLike(span) {
            spans[spans.count - 1].text += span.text
            return
        }
        var span = span
        // The limit keeps a character with thousands of marks from being read again for each of them.
        if let end = last.text.last, end.utf8.count <= 256, let joined = (String(end) + span.text).first {
            let extra = joined.unicodeScalars.count - end.unicodeScalars.count
            if extra > 0 {
                let split = span.text.unicodeScalars.index(span.text.startIndex, offsetBy: extra)
                spans[spans.count - 1].text += String(span.text.unicodeScalars[..<split])
                span.text = String(span.text.unicodeScalars[split...])
            }
        }
        if !span.text.isEmpty { spans.append(span) }
    }

    /// Each link's text and address, in order.
    var links: [MarkdownLink] {
        var links: [MarkdownLink] = []
        var previous: String?
        var word = ""
        // The links with text in the current word.
        var inWord: [Int] = []
        func endWord() {
            for index in inWord where links[index].isMisleading(besides: word[...]) {
                links[index].isInMisleadingAddress = true
            }
            word = ""
            inWord = []
        }
        for span in spans {
            defer { previous = span.link }
            if let address = span.link {
                if address == previous {
                    links[links.count - 1].text += span.text
                } else {
                    links.append(MarkdownLink(text: span.text, address: address))
                }
            }
            for (index, piece) in span.text.split(omittingEmptySubsequences: false, whereSeparator: MarkdownLink.endsWord)
                .enumerated() {
                if index > 0 { endWord() }
                word += piece
                if span.link != nil, !piece.isEmpty, inWord.last != links.count - 1 { inWord.append(links.count - 1) }
            }
        }
        endWord()
        return links
    }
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
        /// From MDX. A component's content comes after it, in a `component` container.
        case component(MarkdownComponent)
        /// What a notebook's code cell gave.
        case output(NotebookOutput)
    }

    enum Container: Hashable, Sendable {
        case quote
        case item(Item)
        /// A quote that GitHub shows as an alert. Its first block carries the label.
        case alert(MarkdownAlert, isStart: Bool)
        /// A footnote, at the end of the document. Its first block carries the number.
        case note(number: Int, isStart: Bool)
        /// The inside of a component.
        case component
        /// A notebook's code cell, with its number if it was run.
        case cell(count: Int?)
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
        case .component(let component): return component.plain
        case .output(let output): return output.plain
        case .rule: return ""
        case .table(let table):
            return table.rows.map { $0.map(\.plain).joined(separator: " ") }.joined(separator: "\n")
        }
    }

    /// The language a fence names: `js {1,3}` is js. In braces, as R Markdown and Quarto write code that
    /// they run, it keeps its options, which say whether the code runs and shows: `{r, eval=FALSE}`.
    static func codeLanguage(_ info: String) -> String? {
        let info = info.trimmingCharacters(in: .whitespaces)
        return info.hasPrefix("{") ? info : info.split(separator: " ").first.map(String.init)
    }

    /// The block's distinct links, in order.
    var links: [MarkdownLink] {
        let texts: [MarkdownText]
        switch content {
        case .heading(_, let text), .paragraph(let text): texts = [text]
        case .table(let table): texts = table.rows.flatMap { $0 }
        case .code, .html, .rule, .component, .output: texts = []
        }
        var seen = Set<MarkdownLink>()
        return texts.flatMap(\.links).filter { seen.insert($0).inserted }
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
                // Adding a footnote renumbers the ones after it, which isn't a change to them.
                add(span.note.map { "[^\($0)]" } ?? span.text)
                add((span.note == nil ? "" : "note ") + "\(span.style.rawValue)")
                add(span.link.map { "l" + $0 } ?? "")
                add(span.image.map { "i" + $0 } ?? "")
                if let picture = span.picture { add(picture) }
                if let formula = span.formula { add((formula.isDisplay ? "display formula " : "formula ") + formula.source) }
            }
        }
        for container in containers {
            switch container {
            case .quote: add("quote")
            case .component: add("component")
            case .cell: add("cell")
            case .note(_, let isStart): add(isStart ? "note start" : "note")
            // Another kind is one change, on the block with the label.
            case .alert(let alert, let isStart): add(isStart ? "alert \(alert.rawValue)" : "alert")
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
        case .output(let output): add("output"); add("\(output.fingerprint)")
        case .component(let component):
            add("component"); add(component.name)
            for property in component.properties {
                add(property.name)
                add(property.value.map { "=" + $0 } ?? "")
            }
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

extension MarkdownBlock {
    /// Its text, by paragraph or table cell.
    private var texts: [MarkdownText] {
        switch content {
        case .heading(_, let text), .paragraph(let text): [text]
        case .table(let table): table.rows.flatMap { $0 }
        case .code, .html, .rule, .component, .output: []
        }
    }

    /// Where its images are.
    var images: [String] { texts.flatMap { $0.spans.compactMap(\.image) } }

    /// The distinct formulas in its text, in order.
    var formulas: [MarkdownFormula] {
        var seen = Set<MarkdownFormula>()
        return texts.flatMap { $0.spans.compactMap(\.formula) }.filter { seen.insert($0).inserted }
    }

    /// Notes which picture each image shows, so that a replaced one is a change.
    func showing(_ pictures: [ExactText: MarkdownPicture]) -> MarkdownBlock {
        func showing(_ text: MarkdownText) -> MarkdownText {
            guard text.spans.contains(where: { $0.image != nil }) else { return text }
            var text = text
            for index in text.spans.indices {
                text.spans[index].picture = text.spans[index].image.flatMap { pictures[ExactText($0)]?.id }
            }
            return text
        }
        var block = self
        switch content {
        case .heading(let level, let text): block.content = .heading(level: level, showing(text))
        case .paragraph(let text): block.content = .paragraph(showing(text))
        case .table(var table):
            table.rows = table.rows.map { $0.map(showing) }
            block.content = .table(table)
        case .code, .html, .rule, .component, .output: break
        }
        return block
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
