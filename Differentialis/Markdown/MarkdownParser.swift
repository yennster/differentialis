#if canImport(Darwin)
import Foundation

/// Reads Markdown with Foundation's own GitHub-flavored parser, so the app adds no parser of its own
/// for text that can come from anyone's repository. Not on Linux, whose Foundation has none.
enum MarkdownParser {
    /// Foundation takes seconds on larger files and can't be stopped once started.
    static let maximumBytes = 500_000
    /// Quotes and lists nested deeper than this are drawn at this depth.
    private static let maximumDepth = 12

    static func blocks(_ text: String) throws -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        if let matter = MarkdownFrontMatter.split(body) {
            blocks.append(MarkdownBlock(content: .code(language: "yaml", matter.yaml)))
            body = matter.body
        }
        let parsed = try AttributedString(markdown: body, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible))

        var builder = Builder()
        for run in parsed.runs {
            builder.add(String(parsed[run.range].characters), run.presentationIntent?.components ?? [],
                        inline: run.inlinePresentationIntent ?? [], link: run.link, image: run.imageURL)
        }
        builder.finish()
        return blocks + builder.blocks
    }

    /// Collects runs of text into the block each belongs to.
    private struct Builder {
        var blocks: [MarkdownBlock] = []
        private var current: MarkdownBlock?
        private var identity: Int?
        private var startedItems = Set<Int>()
        private var startedLists = Set<Int>()

        mutating func finish() {
            guard var block = current else { return }
            block.readTaskMarker()
            blocks.append(block)
            current = nil
            identity = nil
        }

        /// `components` go from the innermost block out.
        mutating func add(_ text: String, _ components: [PresentationIntent.IntentType],
                          inline: InlinePresentationIntent, link: URL?, image: URL?) {
            guard let leaf = components.first else {
                finish()
                blocks.append(MarkdownBlock(content: .html(Self.trimmed(text))))
                return
            }
            let table = components.first { if case .table = $0.kind { true } else { false } }
            let owner = table ?? leaf
            if identity != owner.identity {
                finish()
                identity = owner.identity
                current = MarkdownBlock(containers: containers(components), content: content(owner.kind, text))
            }
            guard var block = current else { return }
            let span = Self.span(text, inline: inline, link: link, image: image)
            switch block.content {
            case .heading(let level, var words):
                words.spans.append(span)
                block.content = .heading(level: level, words)
            case .paragraph(var words):
                words.spans.append(span)
                block.content = .paragraph(words)
            case .table(var rows):
                Self.add(span, to: &rows, components)
                block.content = .table(rows)
            case .code, .html, .rule: break
            }
            current = block
        }

        private func content(_ kind: PresentationIntent.Kind, _ text: String) -> MarkdownBlock.Content {
            switch kind {
            case .header(let level): return .heading(level: level, MarkdownText())
            case .codeBlock(let language):
                let name = language.flatMap { $0.split(separator: " ").first.map(String.init) }
                return .code(language: name, MarkdownParser.Builder.trimmed(text))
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
                case .blockQuote: containers.append(.quote)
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

        private static func add(_ span: MarkdownSpan, to table: inout MarkdownTable,
                                _ components: [PresentationIntent.IntentType]) {
            var row = 0, column = 0
            for component in components {
                switch component.kind {
                case .tableCell(let index): column = index
                case .tableRow(let index): row = index
                default: break
                }
            }
            // Empty cells and rows have no text, so the parser leaves them out.
            let columns = table.alignments.count
            guard column < columns, row >= 0 else { return }
            while table.rows.count <= row {
                table.rows.append(Array(repeating: MarkdownText(), count: columns))
            }
            table.rows[row][column].spans.append(span)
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
