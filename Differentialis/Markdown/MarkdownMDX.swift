import Foundation

/// Takes the code out of an MDX document, so that what is left is Markdown. Each piece of code leaves a
/// marker paragraph behind, and `restore` puts it back into the blocks read from the Markdown. One pass
/// over the whole document keeps link definitions, lists, and quotes working around the code.
///
/// This reads MDX and never evaluates it: a document can come from anyone's repository.
struct MarkdownMDX: Sendable {
    enum Piece: Hashable, Sendable {
        /// An `import`, an `export`, or an `{expression}` on lines of its own.
        case code(String)
        /// A lowercase tag, which stands for HTML.
        case html(String)
        case component(MarkdownComponent)
        /// A component whose content follows, up to its `end`.
        case start(MarkdownComponent)
        case end
    }

    /// Components inside components, past which the document is refused.
    static let maximumDepth = 100

    private(set) var markdown = ""
    private(set) var pieces: [Piece] = []
    private(set) var isTooDeep = false
    private var marker = ""

    init(_ text: String) {
        // Random, so that a document can't hold it.
        repeat { marker = "mdx" + String(UInt64.random(in: .min ... .max), radix: 36) + "x" } while text.contains(marker)
        var reader = Reader(text)
        reader.read()
        isTooDeep = reader.isTooDeep
        pieces = reader.pieces
        markdown = reader.output.map { line in
            switch line {
            case .text(let text): text
            // Blank lines on both sides make it a paragraph of its own.
            case .piece(let index, let indent): "\n\(indent)\(marker)\(index)\n"
            }
        }.joined(separator: "\n")
    }

    /// Quotes, list items, and components around one block, past which they are left out.
    private static let maximumContainers = 12

    /// Puts the pieces back where their markers are.
    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard !pieces.isEmpty else { return blocks.map(Self.markingExpressions) }
        var result: [MarkdownBlock] = []
        // How many quotes and list items are around each component that is still open.
        var open: [Int] = []
        func add(_ block: MarkdownBlock) {
            var block = block
            for (added, depth) in open.enumerated() where block.containers.count < Self.maximumContainers {
                block.containers.insert(.component, at: min(depth + added, block.containers.count))
            }
            result.append(block)
        }
        for block in blocks {
            guard let pieces = pieces(block) else {
                add(Self.markingExpressions(block))
                continue
            }
            for piece in pieces {
                var block = block
                switch piece {
                case .code(let code): block.content = .code(language: "jsx", code)
                case .html(let html): block.content = .html(html)
                case .component(let component), .start(let component): block.content = .component(component)
                case .end:
                    if !open.isEmpty { open.removeLast() }
                    continue
                }
                add(block)
                if case .start = piece { open.append(block.containers.count) }
            }
        }
        return result
    }

    /// The pieces whose markers are all a block holds. Markers indented like code come as one block.
    private func pieces(_ block: MarkdownBlock) -> [Piece]? {
        let text: String
        switch block.content {
        case .paragraph(let paragraph): text = paragraph.plain
        case .code(nil, let code): text = code
        default: return nil
        }
        guard text.utf8.starts(with: marker.utf8) || text.first?.isWhitespace == true else { return nil }
        var found: [Piece] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            guard word.hasPrefix(marker), let index = Int(word.dropFirst(marker.count)),
                  pieces.indices.contains(index) else { return nil }
            found.append(pieces[index])
        }
        return found.isEmpty ? nil : found
    }

    // MARK: - Expressions in text

    /// Shows `{expressions}` within a paragraph as code.
    static func markingExpressions(_ block: MarkdownBlock) -> MarkdownBlock {
        var block = block
        switch block.content {
        case .heading(let level, let text): block.content = .heading(level: level, markingExpressions(text))
        case .paragraph(let text): block.content = .paragraph(markingExpressions(text))
        case .table(var table):
            table.rows = table.rows.map { $0.map(markingExpressions) }
            block.content = .table(table)
        default: break
        }
        return block
    }

    private static func markingExpressions(_ text: MarkdownText) -> MarkdownText {
        guard text.spans.contains(where: { $0.text.contains("{") }) else { return text }
        var result = MarkdownText()
        for span in text.spans {
            guard span.text.contains("{"), span.image == nil, span.style.isDisjoint(with: [.code, .html]) else {
                result.append(span)
                continue
            }
            let bytes = Array(span.text.utf8)
            var scanner = MDXScanner(bytes)
            var index = 0, plain = 0
            func add(_ range: Range<Int>, isCode: Bool) {
                guard !range.isEmpty else { return }
                var piece = span
                piece.text = String(decoding: bytes[range], as: UTF8.self)
                if isCode { piece.style.insert(.code) }
                result.append(piece)
            }
            while index < bytes.count {
                if bytes[index] == UInt8(ascii: "{"), let end = scanner.endOfBraces(index) {
                    add(plain..<index, isCode: false)
                    add(index..<end, isCode: true)
                    index = end
                    plain = end
                } else {
                    index += 1
                }
            }
            add(plain..<bytes.count, isCode: false)
        }
        return result
    }
}

/// Finds where a piece of JavaScript or a tag ends, without understanding either: only strings, comments,
/// and brackets matter. Works on UTF-8 bytes; every byte it looks for is ASCII.
struct MDXScanner {
    let bytes: [UInt8]
    /// Bytes left to look at. Braces that never close would otherwise be read again from each of them.
    private var budget: Int

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        budget = bytes.count * 8 + 1_000
    }

    private static let brackets: [UInt8: UInt8] = [
        UInt8(ascii: "{"): UInt8(ascii: "}"), UInt8(ascii: "("): UInt8(ascii: ")"), UInt8(ascii: "["): UInt8(ascii: "]"),
    ]

    /// Just past the `}` that closes the `{` at `start`.
    mutating func endOfBraces(_ start: Int) -> Int? {
        var expected: [UInt8] = []
        return scan(from: start, &expected, until: { _, expected in expected.isEmpty })
    }

    /// The end of the `import` or `export` that starts at `start`: the first blank line outside any
    /// brackets, or nil if a bracket never closes.
    mutating func endOfModule(_ start: Int) -> Int? {
        var expected: [UInt8] = []
        let bytes = bytes
        if let end = scan(from: start, &expected, until: { index, expected in
            expected.isEmpty && Self.isBlankLine(bytes, after: index)
        }) { return end }
        return expected.isEmpty && budget > 0 ? bytes.count : nil
    }

    /// Whether the byte before `index` ends a line and only blanks follow on the next.
    private static func isBlankLine(_ bytes: [UInt8], after index: Int) -> Bool {
        guard index > 0, bytes[index - 1] == 0x0A else { return false }
        var index = index
        while index < bytes.count, [0x20, 0x09, 0x0D].contains(bytes[index]) { index += 1 }
        return index == bytes.count || bytes[index] == 0x0A
    }

    private mutating func scan(from start: Int, _ expected: inout [UInt8], until isEnd: (Int, [UInt8]) -> Bool) -> Int? {
        var index = start
        // The braces that `${` opened inside a template string, by how many brackets were open.
        var templates: [Int] = []
        var isTemplate = false
        while index < bytes.count {
            let before = index
            defer { budget -= max(1, index - before) }
            guard budget > 0 else { return nil }
            let byte = bytes[index]
            if isTemplate {
                switch byte {
                case UInt8(ascii: "\\"): index += 2
                case UInt8(ascii: "`"):
                    isTemplate = false
                    index += 1
                case UInt8(ascii: "$") where index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "{"):
                    templates.append(expected.count)
                    expected.append(UInt8(ascii: "}"))
                    isTemplate = false
                    index += 2
                default: index += 1
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "'"): index = endOfString(index) ?? index + 1
            case UInt8(ascii: "`"):
                isTemplate = true
                index += 1
            case UInt8(ascii: "/") where index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "*"):
                index += 2
                while index < bytes.count, !(bytes[index] == UInt8(ascii: "*") && index + 1 < bytes.count
                                             && bytes[index + 1] == UInt8(ascii: "/")) { index += 1 }
                index = min(bytes.count, index + 2)
            // An address has slashes too, after a colon.
            case UInt8(ascii: "/") where index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "/")
                && (index == start || bytes[index - 1] != UInt8(ascii: ":")):
                while index < bytes.count, bytes[index] != 0x0A { index += 1 }
            default:
                if let close = Self.brackets[byte] {
                    expected.append(close)
                } else if byte == expected.last {
                    expected.removeLast()
                    if templates.last == expected.count {
                        templates.removeLast()
                        isTemplate = true
                    }
                }
                index += 1
            }
            if !isTemplate, isEnd(index, expected) { return index }
        }
        return nil
    }

    /// Nil for an apostrophe, as in the text of a tag: a string ends on its own line.
    private func endOfString(_ start: Int) -> Int? {
        var index = start + 1
        while index < bytes.count, bytes[index] != 0x0A {
            if bytes[index] == UInt8(ascii: "\\") { index += 2; continue }
            if bytes[index] == bytes[start] { return index + 1 }
            index += 1
        }
        return nil
    }

    // MARK: - Tags

    struct Tag {
        enum Kind { case opening, closing, whole }
        var kind: Kind
        var component: MarkdownComponent
        var end: Int
    }

    private func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }

    private func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "$"), UInt8(ascii: "-"),
             UInt8(ascii: "."), UInt8(ascii: ":"): true
        default: byte >= 0x80
        }
    }

    private func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// The tag that starts at `start`, or nil when it isn't one, such as `<https://a.example>`.
    mutating func tag(_ start: Int) -> Tag? {
        let from = budget
        var index = start + 1
        defer { budget = min(budget, from - (index - start)) }
        guard budget > 0 else { return nil }
        func skipSpaces() { while index < bytes.count, isSpace(bytes[index]) { index += 1 } }
        func name() -> String? {
            let first = index
            while index < bytes.count, isNameByte(bytes[index]) { index += 1 }
            return first < index ? string(first..<index) : nil
        }
        func has(_ character: UInt8) -> Bool { index < bytes.count && bytes[index] == character }

        let isClosing = has(UInt8(ascii: "/"))
        if isClosing { index += 1 }
        if index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index])
            || bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: ".") { return nil }
        var component = MarkdownComponent(name: name() ?? "")
        if component.name.hasSuffix(":") { return nil }
        if component.name.isEmpty || isClosing {
            skipSpaces()
            guard has(UInt8(ascii: ">")) else { return nil }
            index += 1
            return Tag(kind: isClosing ? .closing : .opening, component: component, end: index)
        }
        while true {
            let before = index
            skipSpaces()
            guard index < bytes.count else { return nil }
            if has(UInt8(ascii: ">")) {
                index += 1
                return Tag(kind: .opening, component: component, end: index)
            }
            if has(UInt8(ascii: "/")) {
                index += 1
                skipSpaces()
                guard has(UInt8(ascii: ">")) else { return nil }
                index += 1
                return Tag(kind: .whole, component: component, end: index)
            }
            if has(UInt8(ascii: "{")) {
                guard let end = endOfBraces(index) else { return nil }
                component.properties.append(.init(name: "", value: string(index..<end)))
                index = end
                continue
            }
            guard before < index, let property = name() else { return nil }
            let afterName = index
            skipSpaces()
            guard has(UInt8(ascii: "=")) else {
                index = afterName
                component.properties.append(.init(name: property))
                continue
            }
            index += 1
            skipSpaces()
            guard index < bytes.count else { return nil }
            let first = index
            switch bytes[index] {
            case UInt8(ascii: "{"):
                guard let end = endOfBraces(index) else { return nil }
                index = end
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                // Unlike a string in code, this can go over lines and has no escapes.
                index += 1
                while index < bytes.count, bytes[index] != bytes[first] { index += 1 }
                guard index < bytes.count else { return nil }
                index += 1
            default: return nil
            }
            component.properties.append(.init(name: property, value: string(first..<index)))
        }
    }
}

/// Goes through a document line by line, sorting Markdown from code.
private struct Reader {
    enum Line {
        case text(String)
        case piece(Int, indent: String)
    }

    private struct Open {
        var name: String
        var isComponent: Bool
        /// How far the component itself is indented, and how far the first line of its content is.
        var indent: Int
        var content: Int?
    }

    var output: [Line] = []
    var pieces: [MarkdownMDX.Piece] = []
    var isTooDeep = false
    private var scanner: MDXScanner
    private var open: [Open] = []
    private var fence = MarkdownFence()
    /// A line that can start code: the first, or one after a blank line or other code.
    private var isFresh = true

    init(_ text: String) {
        // Line endings as one byte keep the scanning simple; Markdown reads them the same.
        scanner = MDXScanner(Array(text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").utf8))
    }

    private var bytes: [UInt8] { scanner.bytes }

    private func endOfLine(_ index: Int) -> Int {
        var index = index
        while index < bytes.count, bytes[index] != 0x0A { index += 1 }
        return index
    }

    private func skipBlanks(_ index: Int) -> Int {
        var index = index
        while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
        return index
    }

    private func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    private func has(_ word: String, at index: Int) -> Bool { bytes[index...].starts(with: word.utf8) }

    mutating func read() {
        var index = 0
        while index < bytes.count, !isTooDeep {
            let end = endOfLine(index)
            let first = skipBlanks(index)
            if first == end {
                output.append(.text(""))
                if !fence.isOpen { isFresh = true }
                index = end + 1
                continue
            }
            if !fence.isOpen, has("<!--", at: first) {
                // A comment is kept as it is, whatever it holds.
                var stop = first + 4
                while stop < bytes.count, !has("-->", at: stop) { stop += 1 }
                stop = endOfLine(min(stop, bytes.count))
                output.append(.text(string(index..<stop)))
                isFresh = true
                index = stop + 1
                continue
            }
            if !fence.isOpen, let next = readCode(line: index, first: first) {
                isFresh = true
                index = next
                continue
            }
            var stop = end
            if !fence.isOpen, let close = closingTag(first..<end) { stop = close }
            let wasFenced = fence.isOpen
            fence.read(bytes[first..<end])
            output.append(.text(dedented(index..<stop)))
            isFresh = !fence.isOpen && (wasFenced || bytes[first] == UInt8(ascii: "#"))
            if stop < end {
                add(.end, indent: index..<first)
                close()
                isFresh = true
            }
            index = end + 1
        }
    }

    /// Content of a component is usually indented, which isn't an indented code block in MDX.
    private mutating func dedented(_ line: Range<Int>) -> String {
        let first = min(skipBlanks(line.lowerBound), line.upperBound)
        guard let last = open.indices.last else { return string(line) }
        let width = first - line.lowerBound
        if open[last].content == nil { open[last].content = width }
        let extra = open.reduce(0) { $0 + max(0, ($1.content ?? $1.indent) - $1.indent) }
        return string((line.lowerBound + min(width, extra))..<line.upperBound)
    }

    private mutating func add(_ piece: MarkdownMDX.Piece, indent: Range<Int>) {
        // The indentation keeps a component inside the list item it was in.
        output.append(.piece(pieces.count, indent: dedented(indent)))
        pieces.append(piece)
    }

    private mutating func close() { if !open.isEmpty { open.removeLast() } }

    /// Where the line's last tag starts, if it closes the open component after some text.
    private mutating func closingTag(_ line: Range<Int>) -> Int? {
        guard let last = open.last, last.isComponent else { return nil }
        let tag = Array("</\(last.name)>".utf8)
        var end = line.upperBound
        while end > line.lowerBound, [0x20, 0x09].contains(bytes[end - 1]) { end -= 1 }
        guard end - tag.count > line.lowerBound, bytes[(end - tag.count)..<end].elementsEqual(tag) else { return nil }
        // `<Note>a</Note>` later in the line closes itself.
        let opening = Array("<\(last.name)".utf8)
        var index = line.lowerBound
        while index + opening.count < end - tag.count {
            if bytes[index...].starts(with: opening), !isName(bytes[index + opening.count]) { return nil }
            index += 1
        }
        return end - tag.count
    }

    private func isName(_ byte: UInt8) -> Bool {
        byte >= 0x80 || Character(UnicodeScalar(byte)).isLetter || Character(UnicodeScalar(byte)).isNumber
            || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_")
    }

    /// Reads code that starts on this line and gives the start of the line after it, or nil for a line of
    /// Markdown.
    private mutating func readCode(line: Int, first: Int) -> Int? {
        let indent = line..<first
        if isFresh, first == line, open.isEmpty,
           ["import ", "import{", "import\"", "import'", "export ", "export{"].contains(where: { has($0, at: first) }) {
            guard let end = scanner.endOfModule(first) else { return nil }
            add(.code(string(first..<end).trimmingCharacters(in: .newlines)), indent: indent)
            return end
        }
        if bytes[first] == UInt8(ascii: "{") {
            guard isFresh, let end = scanner.endOfBraces(first) else { return nil }
            let after = skipBlanks(end)
            guard after == bytes.count || bytes[after] == 0x0A else { return nil }
            add(.code(string(first..<end)), indent: indent)
            return after + 1
        }
        guard bytes[first] == UInt8(ascii: "<"), let tag = scanner.tag(first) else { return nil }
        let after = skipBlanks(tag.end), end = endOfLine(tag.end)
        let isAlone = after >= end
        let isComponent = tag.component.name.isEmpty || Self.isComponent(tag.component.name)
        switch tag.kind {
        case .closing:
            guard isAlone, let match = open.lastIndex(where: { $0.name == tag.component.name }) else { return nil }
            // Anything inside that was left open ends here too.
            while open.count > match {
                if open[open.count - 1].isComponent { add(.end, indent: indent) }
                close()
            }
            if !isComponent { add(.html(string(first..<tag.end)), indent: indent) }
            return end + 1
        case .whole:
            guard isFresh, isAlone else { return nil }
            add(isComponent ? .component(tag.component) : .html(string(first..<tag.end)), indent: indent)
            return end + 1
        case .opening:
            guard isFresh, isComponent || isAlone else { return nil }
            add(isComponent ? .start(tag.component) : .html(string(first..<tag.end)), indent: indent)
            open.append(Open(name: tag.component.name, isComponent: isComponent, indent: first - line))
            if open.count > MarkdownMDX.maximumDepth { isTooDeep = true }
            guard !isAlone else { return end + 1 }
            // `<Note>Text</Note>`: the text goes on a line of its own.
            open[open.count - 1].content = first - line
            let stop = closingTag((after - 1)..<end)
            output.append(.text(dedented(line..<first) + string(after..<max(after, stop ?? end))))
            guard stop != nil else {
                isFresh = false
                return end + 1
            }
            add(.end, indent: indent)
            close()
            return end + 1
        }
    }

    /// As in JSX: a capital letter or a dot makes it a component rather than an HTML element.
    static func isComponent(_ name: String) -> Bool {
        name.contains(".") || name.first?.isUppercase == true
    }
}
