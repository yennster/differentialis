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
        /// An `{expression}` within text.
        case expression
        /// A lowercase tag, which stands for HTML.
        case html(String)
        case component(MarkdownComponent)
        /// A component whose content follows, up to its `end`.
        case start(MarkdownComponent)
        case end
    }

    /// Components inside components, past which the document is refused.
    static let maximumDepth = 100

    let markdown: String
    let pieces: [Piece]
    let isTooDeep: Bool
    private let markers: MarkdownMarkers

    init(_ text: String) {
        var reader = Reader(text)
        reader.read()
        isTooDeep = reader.isTooDeep
        pieces = reader.pieces
        markers = reader.markers
        markdown = reader.output.joined(separator: "\n")
    }

    /// Quotes, list items, and components around one block, past which they are left out.
    private static let maximumContainers = 12

    /// Puts the pieces back where their markers are.
    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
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
            guard let only = markers.only(block), !only.contains(where: { pieces[$0] == .expression }) else {
                add(markers.replacing(in: block) { _, span in
                    var span = span
                    span.style.insert(.code)
                    return span
                })
                continue
            }
            for index in only {
                var block = block
                switch pieces[index] {
                case .code(let code): block.content = .code(language: "jsx", code)
                case .html(let html): block.content = .html(html)
                case .component(let component), .start(let component): block.content = .component(component)
                case .end:
                    if !open.isEmpty { open.removeLast() }
                    continue
                case .expression: continue
                }
                add(block)
                if case .start = pieces[index] { open.append(block.containers.count) }
            }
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
    private mutating func endOfString(_ start: Int) -> Int? {
        var index = start + 1
        defer { budget -= index - start }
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
    private struct Open {
        /// Its closing tag, and the start of another one like it.
        var closing: [UInt8]
        var opening: [UInt8]
        var isComponent: Bool
        /// How many columns the tag itself is indented, and its least indented line of content.
        var indent: Int
        var content: Int?
    }

    var output: [String] = []
    var pieces: [MarkdownMDX.Piece] = []
    var markers: MarkdownMarkers
    var isTooDeep = false
    private var scanner: MDXScanner
    private var open: [Open] = []
    private var fence = MarkdownFence()
    /// How many columns of indentation came off the line that opened the fence. Code keeps the rest of its own.
    private var fenceIndent = 0
    /// A line that can start code: the first, or one after a blank line or other code.
    private var isFresh = true

    init(_ text: String) {
        markers = MarkdownMarkers(for: text)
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
            let end = endOfLine(index), first = skipBlanks(index)
            if first == end {
                output.append(fence.isOpen ? indentation(index..<first, without: fenceIndent) : "")
                if !fence.isOpen { isFresh = true }
                index = end + 1
                continue
            }
            // An HTML element's content goes at least as far in as the element; past that it was never closed.
            while !fence.isOpen, let last = open.last, !last.isComponent, let content = last.content, content > last.indent,
                  columns(index..<first) <= last.indent, !bytes[first...].starts(with: last.closing) { open.removeLast() }
            // Whether the fence goes on is told by the line as the fence's own indentation leaves it.
            var indent = ""
            if fence.isOpen {
                indent = indentation(index..<first, without: fenceIndent)
                fence.begin(line(indent, first..<end))
            }
            if !fence.isOpen {
                fenceIndent = extraIndent(columns(index..<first))
                indent = indentation(index..<first, without: fenceIndent)
            }
            if !fence.isOpen, has("<!--", at: first) {
                // A comment is kept as it is, whatever it holds.
                var stop = first + 4
                while stop < bytes.count, !has("-->", at: stop) { stop += 1 }
                stop = endOfLine(min(stop, bytes.count))
                output.append(indent + string(first..<stop))
                isFresh = true
                index = stop + 1
                continue
            }
            if !fence.isOpen, let next = readCode(indent: indent, line: index, first: first) {
                isFresh = true
                index = next
                continue
            }
            let wasFenced = fence.isOpen
            let stop = wasFenced ? nil : closingTag(first..<end)
            fence.read(line(indent, first..<end))
            output.append(indent + (wasFenced || fence.isOpen ? string(first..<end) : text(first..<(stop ?? end))))
            isFresh = !fence.isOpen && (wasFenced || bytes[first] == UInt8(ascii: "#"))
            if let stop, !fence.isOpen {
                close(string(stop..<end), indent: indent)
                isFresh = true
            }
            index = end + 1
        }
    }

    private func line(_ indent: String, _ rest: Range<Int>) -> ArraySlice<UInt8> {
        indent.isEmpty ? bytes[rest] : ArraySlice(Array(indent.utf8) + bytes[rest])
    }

    private static func width(_ byte: UInt8, at column: Int) -> Int { byte == 0x09 ? 4 - column % 4 : 1 }

    /// How wide spaces and tabs are, as Markdown counts them.
    private func columns(_ blanks: Range<Int>) -> Int {
        bytes[blanks].reduce(0) { $0 + Self.width($1, at: $0) }
    }

    /// What is left of a line's indentation without its first `removed` columns. Code keeps its tabs;
    /// elsewhere they become spaces, since a tab's width depends on where it is.
    private func indentation(_ blanks: Range<Int>, without removed: Int) -> String {
        guard removed > 0 else { return string(blanks) }
        var result = "", column = 0
        for byte in bytes[blanks] {
            let next = column + Self.width(byte, at: column)
            if fence.isOpen, column >= removed {
                result.unicodeScalars.append(UnicodeScalar(byte))
            } else if next > removed {
                result += String(repeating: " ", count: next - max(column, removed))
            }
            column = next
        }
        return result
    }

    /// How much of a line's indentation is due to the components around it, which in MDX doesn't make it code.
    private mutating func extraIndent(_ columns: Int) -> Int {
        guard !open.isEmpty else { return 0 }
        // The content starts as far in as its least indented line so far, or nesting would be lost.
        for index in open.indices { open[index].content = min(open[index].content ?? columns, columns) }
        return open.reduce(0) { $0 + max(0, ($1.content ?? $1.indent) - $1.indent) }
    }

    /// Text with its expressions taken out: `{a*b*c}` isn't emphasis.
    private mutating func text(_ range: Range<Int>) -> String {
        guard bytes[range].contains(UInt8(ascii: "{")) else { return string(range) }
        var result = ""
        var plain = range.lowerBound, index = range.lowerBound
        while index < range.upperBound {
            switch bytes[index] {
            case UInt8(ascii: "\\"): index += 2
            case UInt8(ascii: "`"):
                // Code, if as many backticks close it on this line.
                func run(_ start: Int) -> Int { bytes[start..<range.upperBound].prefix { $0 == UInt8(ascii: "`") }.count }
                let count = run(index)
                index += count
                var close = index
                while close < range.upperBound {
                    let length = run(close)
                    if length == count { index = close + count; break }
                    close += max(1, length)
                }
                if close >= range.upperBound {
                    // None did, so the rest of the line is left as it is rather than searched again.
                    return result + string(plain..<range.upperBound)
                }
            case UInt8(ascii: "{"):
                guard let end = scanner.endOfBraces(index), end <= range.upperBound else { index += 1; continue }
                pieces.append(.expression)
                result += string(plain..<index) + markers.add(string(index..<end))
                index = end
                plain = end
            default: index += 1
            }
        }
        return result + string(min(plain, range.upperBound)..<range.upperBound)
    }

    /// A marker as a paragraph of its own. The indentation keeps it inside the list item it was in.
    private mutating func add(_ piece: MarkdownMDX.Piece, _ source: String, indent: String) {
        pieces.append(piece)
        output += ["", indent + markers.add(source), ""]
    }

    private mutating func close(_ source: String, indent: String) {
        guard let last = open.popLast() else { return }
        let source = source.trimmingCharacters(in: .whitespaces)
        add(last.isComponent ? .end : .html(source), source, indent: indent)
    }

    /// Where the line's last tag starts, if it closes the innermost element after some text.
    private func closingTag(_ line: Range<Int>) -> Int? {
        guard let last = open.last else { return nil }
        var end = line.upperBound
        while end > line.lowerBound, [0x20, 0x09].contains(bytes[end - 1]) { end -= 1 }
        let start = end - last.closing.count
        guard start > line.lowerBound, bytes[start..<end].elementsEqual(last.closing) else { return nil }
        // `<Note>a</Note>` later in the line closes itself.
        var index = line.lowerBound
        while index + last.opening.count < start {
            if bytes[index] == UInt8(ascii: "<"), bytes[index...].starts(with: last.opening),
               !isName(bytes[index + last.opening.count]) { return nil }
            index += 1
        }
        return start
    }

    private func isName(_ byte: UInt8) -> Bool {
        byte >= 0x80 || Character(UnicodeScalar(byte)).isLetter || Character(UnicodeScalar(byte)).isNumber
            || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
    }

    /// Reads code that starts on this line and gives the start of the line after it, or nil for a line of
    /// Markdown.
    private mutating func readCode(indent: String, line: Int, first: Int) -> Int? {
        if isFresh, first == line, open.isEmpty,
           ["import ", "import{", "import\"", "import'", "export ", "export{"].contains(where: { has($0, at: first) }) {
            guard let end = scanner.endOfModule(first) else { return nil }
            let code = string(first..<end).trimmingCharacters(in: .newlines)
            add(.code(code), code, indent: indent)
            return end
        }
        if bytes[first] == UInt8(ascii: "{") {
            guard isFresh, let end = scanner.endOfBraces(first) else { return nil }
            let after = skipBlanks(end)
            guard after == bytes.count || bytes[after] == 0x0A else { return nil }
            add(.code(string(first..<end)), string(first..<end), indent: indent)
            return after + 1
        }
        guard bytes[first] == UInt8(ascii: "<"), let tag = scanner.tag(first) else { return nil }
        let after = skipBlanks(tag.end), end = endOfLine(tag.end)
        let isAlone = after >= end
        let name = tag.component.name
        let isComponent = name.isEmpty || Self.isComponent(name)
        let source = string(first..<tag.end)
        if tag.kind == .closing {
            let closing = Array("</\(name)>".utf8)
            guard isAlone, let match = open.lastIndex(where: { $0.closing == closing }) else { return nil }
            // Anything inside that was left open ends here too.
            while open.count > match + 1 {
                if open[open.count - 1].isComponent { add(.end, "", indent: indent) }
                open.removeLast()
            }
            close(source, indent: indent)
            return end + 1
        }
        guard isFresh, isComponent || isAlone else { return nil }
        if tag.kind == .whole || Self.voidElements.contains(name) {
            guard isAlone else { return nil }
            add(isComponent ? .component(tag.component) : .html(source), source, indent: indent)
            return end + 1
        }
        add(isComponent ? .start(tag.component) : .html(source), source, indent: indent)
        if open.count >= MarkdownMDX.maximumDepth {
            // HTML that is never closed only stops counting.
            guard isComponent else { return end + 1 }
            guard let html = open.lastIndex(where: { !$0.isComponent }) else { isTooDeep = true; return end + 1 }
            open.remove(at: html)
        }
        open.append(Open(closing: Array("</\(name)>".utf8), opening: Array("<\(name)".utf8), isComponent: isComponent,
                         indent: columns(line..<first)))
        guard !isAlone else { return end + 1 }
        // `<Note>Text</Note>`: the text goes on a line of its own.
        open[open.count - 1].content = columns(line..<first)
        let stop = closingTag((after - 1)..<end)
        output.append(indent + text(after..<max(after, stop ?? end)))
        isFresh = false
        if let stop { close(string(stop..<end), indent: indent) }
        return end + 1
    }

    /// Elements that have no closing tag.
    private static let voidElements: Set = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link",
                                            "meta", "param", "source", "track", "wbr"]

    /// As in JSX: a capital letter or a dot makes it a component rather than an HTML element.
    static func isComponent(_ name: String) -> Bool {
        name.contains(".") || name.first?.isUppercase == true
    }
}
