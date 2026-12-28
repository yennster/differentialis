#if canImport(Darwin)
import Foundation

/// Reads Markdown with Foundation's own GitHub-flavored parser, so the app adds no parser of its own
/// for text that can come from anyone's repository. Not on Linux, whose Foundation has none.
enum MarkdownParser {
    /// Foundation takes seconds on larger files and can't be stopped once started.
    static let maximumBytes = 500_000
    /// Quotes and lists nested deeper than this are drawn at this depth.
    private static let maximumDepth = 12

    /// Quotes and lists nested deeper than this aren't read: each piece of text carries all of them.
    private static let maximumNesting = 100
    /// Foundation may follow nested emphasis one call inside another, and a background thread's own
    /// stack is small. Only the part used takes memory.
    private static let stackSize = 1 << 30
    /// Cells of one table, counting those that rows leave out.
    private static let maximumCells = 500_000

    /// Text built to be slow or to crash a parser.
    struct TooComplex: Error {}

    /// Whether quotes and lists may nest deeper than any document needs. Counts too many rather than
    /// too few: a list stays open for every line indented as far as its text.
    static func isTooDeep(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            func isSpace(_ index: Int) -> Bool { index >= bytes.count || [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) }
            func isNewline(_ index: Int) -> Bool { bytes[index] == 0x0A || bytes[index] == 0x0D }
            var index = 0
            // The open list items: how many quotes each is in, and the column its text starts at, which
            // counts from the last `>`.
            var items: [(quotes: Int, column: Int)] = []
            while index < bytes.count {
                var quotes = 0, column = 0, quoteEnd = 0
                let before = items
                func open(_ width: Int) {
                    while let last = items.last,
                          last.quotes > quotes || last.quotes == quotes && last.column > column - quoteEnd {
                        items.removeLast()
                    }
                    column += width
                    items.append((quotes, column - quoteEnd + 1))
                }
                // A line of three or more of one bullet is a rule.
                var bullet: UInt8?
                var bullets = 0
                var isRule = true
                line: while index < bytes.count {
                    let byte = bytes[index]
                    switch byte {
                    case 0x20:
                        column += 1
                        index += 1
                    case 0x09:
                        column = (column / 4 + 1) * 4
                        index += 1
                    case UInt8(ascii: ">"):
                        quotes += 1
                        column += 1
                        quoteEnd = column
                        isRule = false
                        index += 1
                    case UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+"):
                        guard isSpace(index + 1) else { isRule = false; break line }
                        open(1)
                        if byte == UInt8(ascii: "+") || bullet ?? byte != byte { isRule = false }
                        bullet = byte
                        bullets += 1
                        index += 1
                    case UInt8(ascii: "0")...UInt8(ascii: "9"):
                        isRule = false
                        var end = index
                        while end < bytes.count, end - index < 9, (0x30...0x39).contains(bytes[end]) { end += 1 }
                        guard end < bytes.count, bytes[end] == UInt8(ascii: ".") || bytes[end] == UInt8(ascii: ")"),
                              isSpace(end + 1) else { break line }
                        open(end + 1 - index)
                        index = end + 1
                    case 0x0A, 0x0D: break line
                    default:
                        isRule = false
                        break line
                    }
                }
                if isRule, bullets >= 3 { items = before } else if items.count + quotes > maximumNesting { return true }
                while index < bytes.count, !isNewline(index) { index += 1 }
                index += 1
            }
            return false
        }
    }

    /// Throws `TooComplex` rather than read a document that would take minutes or crash.
    static func blocks(_ text: String, isMDX: Bool = false) throws -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        if let matter = MarkdownFrontMatter.split(body) {
            blocks.append(MarkdownBlock(content: .code(language: "yaml", matter.yaml)))
            body = matter.body
        }
        let mdx = isMDX ? MarkdownMDX(body) : nil
        if let mdx {
            guard !mdx.isTooDeep else { throw TooComplex() }
            body = mdx.markdown
        }
        // In MDX a `$` is often JavaScript's, as in `${name}`.
        let math = isMDX ? nil : MarkdownMath(body)
        if let math { body = math.markdown }
        let notes = MarkdownFootnotes(body)
        body = notes.markdown
        guard !isTooDeep(body) else { throw TooComplex() }
        let read = try onLargeStack { [body] in
            let parsed = try AttributedString(markdown: body, options: .init(
                allowsExtendedAttributes: false, interpretedSyntax: .full,
                failurePolicy: .returnPartiallyParsedIfPossible))
            var builder = Builder()
            for run in parsed.runs {
                try builder.add(String(parsed[run.range].characters), run.presentationIntent?.components ?? [],
                                inline: run.inlinePresentationIntent ?? [], link: run.link, image: run.imageURL)
            }
            builder.finish()
            return builder.blocks
        }
        let restored = notes.restore(read)
        let noted = math?.restore(restored) ?? restored
        return blocks + (mdx?.restore(noted) ?? noted)
    }

    private static func onLargeStack(_ work: @escaping @Sendable () throws -> [MarkdownBlock]) throws -> [MarkdownBlock] {
        let box = Box(), done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try work() }
            done.signal()
        }
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        return try box.result.get()
    }

    /// Written by one thread before the semaphore, and read by the other after it.
    private final class Box: @unchecked Sendable {
        var result: Result<[MarkdownBlock], any Error> = .success([])
    }

    /// Collects runs of text into the block each belongs to.
    private struct Builder {
        var blocks: [MarkdownBlock] = []
        private var current: MarkdownBlock?
        /// The current block's text or table, apart from it so that adding to one doesn't copy it.
        private var words = MarkdownText()
        private var table: MarkdownTable?
        private var identity: Int?
        private var startedItems = Set<Int>()
        private var startedLists = Set<Int>()
        private var startedQuotes = Set<Int>()
        private var alerts: [Int: MarkdownAlert] = [:]
        /// The quote whose first block is the current one, and directly in it.
        private var newQuote: Int?
        /// How long the current paragraph's first line is, when it has more.
        private var lineEnd: Int?

        mutating func finish() {
            guard var block = current else { return }
            switch block.content {
            case .heading(let level, _): block.content = .heading(level: level, words)
            case .paragraph: block.content = .paragraph(words)
            case .table: if let table { block.content = .table(table) }
            case .code, .html, .rule, .component, .output: break
            }
            if let quote = newQuote, case .paragraph(var text) = block.content,
               let alert = MarkdownAlert.take(from: &text, lineEnd: lineEnd) {
                alerts[quote] = alert
                block.containers[block.containers.count - 1] = .alert(alert, isStart: true)
                block.content = .paragraph(text)
            }
            block.readTaskMarker()
            blocks.append(block)
            newQuote = nil
            lineEnd = nil
            current = nil
            words = MarkdownText()
            table = nil
            identity = nil
        }

        /// `components` go from the innermost block out.
        mutating func add(_ text: String, _ components: [PresentationIntent.IntentType],
                          inline: InlinePresentationIntent, link: URL?, image: URL?) throws {
            guard let leaf = components.first else {
                finish()
                blocks.append(MarkdownBlock(content: .html(Self.trimmed(text))))
                return
            }
            var owner = leaf
            if case .tableCell = leaf.kind {
                owner = components.first { if case .table = $0.kind { true } else { false } } ?? leaf
            }
            if identity != owner.identity {
                finish()
                identity = owner.identity
                let content = content(owner.kind, text)
                current = MarkdownBlock(containers: containers(components), content: content)
                if case .table(let empty) = content { table = empty }
            }
            if table == nil, lineEnd == nil, !inline.isDisjoint(with: [.softBreak, .lineBreak]) { lineEnd = words.count }
            let span = Self.span(text, inline: inline, link: link, image: image)
            if table == nil { words.append(span) } else { try add(span, components) }
        }

        private func content(_ kind: PresentationIntent.Kind, _ text: String) -> MarkdownBlock.Content {
            switch kind {
            case .header(let level): return .heading(level: level, MarkdownText())
            case .codeBlock(let language):
                return .code(language: language.flatMap(MarkdownBlock.codeLanguage), MarkdownParser.Builder.trimmed(text))
            case .thematicBreak: return .rule
            case .table(let columns):
                return .table(MarkdownTable(alignments: columns.map {
                    switch $0.alignment {
                    case .center: .center
                    case .right: .right
                    default: .left
                    }
                }, rows: []))
            default: return .paragraph(MarkdownText())
            }
        }

        private mutating func containers(_ components: [PresentationIntent.IntentType]) -> [MarkdownBlock.Container] {
            var containers: [MarkdownBlock.Container] = []
            var list: PresentationIntent.IntentType?
            for component in components.reversed() {
                switch component.kind {
                case .blockQuote:
                    let isNew = startedQuotes.insert(component.identity).inserted
                    // Not `alerts` until the quote's first block is finished.
                    containers.append(alerts[component.identity].map { .alert($0, isStart: false) } ?? .quote)
                    // GitHub makes no alert of a quote inside something else.
                    if isNew, components.count == 2 {
                        newQuote = component.identity
                    }
                case .orderedList, .unorderedList: list = component
                case .listItem(let ordinal):
                    guard let list else { continue }
                    let ordered = if case .orderedList = list.kind { true } else { false }
                    containers.append(.item(.init(
                        number: ordered ? ordinal : nil,
                        isStart: startedItems.insert(component.identity).inserted,
                        startsList: startedLists.insert(list.identity).inserted)))
                default: break
                }
                if containers.count == MarkdownParser.maximumDepth { break }
            }
            return containers
        }

        private mutating func add(_ span: MarkdownSpan, _ components: [PresentationIntent.IntentType]) throws {
            var row = 0, column = 0
            for component in components {
                switch component.kind {
                case .tableCell(let index): column = index
                case .tableRow(let index): row = index
                default: break
                }
            }
            // Empty cells and rows have no text, so the parser leaves them out.
            guard let columns = table?.alignments.count, column < columns, row >= 0 else { return }
            guard row < MarkdownParser.maximumCells / columns else { throw TooComplex() }
            while let count = table?.rows.count, count <= row {
                table?.rows.append(Array(repeating: MarkdownText(), count: columns))
            }
            table?.rows[row][column].append(span)
        }

        private static func span(_ text: String, inline: InlinePresentationIntent,
                                 link: URL?, image: URL?) -> MarkdownSpan {
            var span = MarkdownSpan(text: text, link: link?.absoluteString, image: image?.absoluteString)
            if inline.contains(.stronglyEmphasized) { span.style.insert(.bold) }
            if inline.contains(.emphasized) { span.style.insert(.italic) }
            if inline.contains(.strikethrough) { span.style.insert(.strikethrough) }
            if inline.contains(.code) { span.style.insert(.code) }
            if inline.contains(.inlineHTML) {
                let tag = text.lowercased().filter { !$0.isWhitespace }
                if tag == "<br>" || tag == "<br/>" { span.text = "\n" } else { span.style.insert(.html) }
            }
            // An image without alternative text is one placeholder character.
            if let image, text == "\u{FFFC}" { span.text = image.lastPathComponent }
            return span
        }

        fileprivate static func trimmed(_ text: String) -> String {
            text.last?.isNewline == true ? String(text.dropLast()) : text
        }
    }
}
#endif
