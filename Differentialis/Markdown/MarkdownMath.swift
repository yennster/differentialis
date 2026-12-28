import Foundation

/// A formula as its document writes it.
struct MarkdownFormula: Hashable, Sendable {
    var source: String
    /// Set large, on a line of its own.
    var isDisplay: Bool
}

/// Takes formulas out of a document's source before it is read as Markdown, which would see emphasis and
/// escapes in them. They are written as on GitHub: `$x$`, `` $`x`$ ``, and `$$x$$`, which can go over
/// several lines. `restore` turns the markers left in their place back into formulas.
struct MarkdownMath: Sendable {
    private(set) var markdown: String
    private var markers: MarkdownMarkers
    private var formulas: [MarkdownFormula] = []
    /// A link's label holds a `$`, and has to stay the same where the link is used.
    private var hasLabels = false

    /// Longer formulas stay as they are written, and so do those past the count.
    private static let maximumInline = 1_000
    private static let maximumDisplay = 10_000
    private static let maximumLines = 200
    private static let maximumFormulas = 10_000

    init(_ text: String) {
        markers = MarkdownMarkers(for: text)
        markdown = text
        guard text.utf8.contains(Self.dollar) else { return }
        let lines = LineDiff.split(text).map { Array($0.utf8) }
        hasLabels = lines.contains { Self.label($0)?.contains(Self.dollar) == true }
        var fence = MarkdownFence()
        var result: [String] = []
        var index = 0
        /// A `$$` alone on its line opened nothing, so the next one like it is its end.
        var isUnopened = false
        while index < lines.count {
            fence.begin(lines[index][...])
            let wasOpen = fence.isOpen
            fence.read(lines[index][...])
            var line = lines[index]
            if !wasOpen, !fence.isOpen, line.contains(Self.dollar), Self.label(line) == nil {
                var done: [UInt8] = []
                let prefix = Prefix(line[...])
                let isIndentedCode = prefix.isPlain && prefix.column >= fence.itemColumn + 4
                // Goes on with what follows a formula that ends on a later line.
                while true {
                    let (text, open) = marked(line)
                    done += text
                    guard let open else { break }
                    let after = line[(open + 2)...]
                    let isFirst = done.count == prefix.column
                    let isAlone = isFirst && after.allSatisfy(Self.isSpace)
                    let isEnd = isAlone && isUnopened && index > 0 && !lines[index - 1].allSatisfy(Self.isSpace)
                    if isAlone { isUnopened = false }
                    if formulas.count < Self.maximumFormulas, !isEnd, !isIndentedCode, isFirst || after.allSatisfy(Self.isSpace),
                       isFirst || !line.contains(UInt8(ascii: "|")),
                       let (formula, last, end) = Self.display(lines, from: index, after: after, prefix,
                                                               isAlone: isAlone) {
                        var source = Array(line[open...])
                        for next in (index + 1)...last { source += [0x0A] + (next == last ? lines[next][..<end] : lines[next][...]) }
                        formulas.append(MarkdownFormula(source: formula, isDisplay: true))
                        done += markers.add(String(decoding: source, as: UTF8.self)).utf8
                        line = Array(lines[last][end...])
                        index = last
                    } else {
                        if isAlone { isUnopened = !isEnd }
                        done += line[open..<(open + 2)]
                        line = Array(line[(open + 2)...])
                    }
                }
                line = done
            }
            result.append(String(decoding: line, as: UTF8.self))
            index += 1
        }
        if !formulas.isEmpty { markdown = result.joined(separator: "\n") }
    }

    private static let dollar = UInt8(ascii: "$"), tick = UInt8(ascii: "`"), backslash = UInt8(ascii: "\\")

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }

    /// Part of a word or a number, so a `$` beside it is a price or a variable. Letters beyond ASCII count.
    private static func isWord(_ byte: UInt8) -> Bool {
        byte >= 0x80 || (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    /// Whether a formula can end before `rest`. `$(pwd)/$(date)` and `$.50/$.60` hold none.
    private static func canEnd(before rest: ArraySlice<UInt8>) -> Bool {
        guard let next = rest.first else { return true }
        if isWord(next) || "$({".utf8.contains(next) { return false }
        return next != UInt8(ascii: ".") || !(rest.dropFirst().first.map { (0x30...0x39).contains($0) } ?? false)
    }

    /// Where the byte is, unless it is escaped.
    private static func first(_ byte: UInt8, in text: ArraySlice<UInt8>) -> Int? {
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == byte { return index }
            index += text[index] == backslash ? 2 : 1
        }
        return nil
    }

    /// The label of a line like `[label]: address`.
    private static func label(_ line: [UInt8]) -> ArraySlice<UInt8>? {
        let rest = Prefix(line[...]).content
        // Not a footnote's.
        guard rest.first == UInt8(ascii: "["), rest.dropFirst().first != UInt8(ascii: "^"),
              let end = first(UInt8(ascii: "]"), in: rest.dropFirst()),
              rest[(end + 1)...].first == UInt8(ascii: ":") else { return nil }
        return rest[..<end]
    }

    /// The quotes and list markers a line starts with.
    private struct Prefix {
        var quotes = 0
        /// Where the text of the line's list item starts, or the line's own.
        var column = 0
        /// There are none.
        var isPlain = true
        var content: ArraySlice<UInt8>

        init(_ line: ArraySlice<UInt8>) {
            content = line.drop(while: MarkdownMath.isSpace)
            while true {
                if content.first == UInt8(ascii: ">") {
                    quotes += 1
                    content = content.dropFirst()
                } else if let width = MarkdownFence.listMarker(content), width < content.count {
                    content = content.dropFirst(width)
                } else { break }
                isPlain = false
                content = content.drop(while: MarkdownMath.isSpace)
            }
            column = content.startIndex - line.startIndex
        }
    }

    /// The end of a formula that starts in line `first`: the formula, its last line, and where it ends there.
    /// It doesn't go past anything that ends a paragraph, such as a blank line or a heading, and ends where a
    /// line starts or ends. Lines that could be a list or a table are only taken as part of it if both `$$`
    /// are alone on their lines (`isAlone` is the first one's): `$$` in text is also money or a shell's number.
    private static func display(_ lines: [[UInt8]], from first: Int, after start: ArraySlice<UInt8>, _ prefix: Prefix,
                                isAlone: Bool) -> (String, Int, Int)? {
        var content = Array(start)
        var isDoubtful = false
        for index in (first + 1)..<max(first + 1, min(lines.count, first + maximumLines)) {
            guard content.count <= maximumDisplay else { return nil }
            var rest = lines[index].drop(while: isSpace)
            for _ in 0..<prefix.quotes {
                guard rest.first == UInt8(ascii: ">") else { return nil }
                rest = rest.dropFirst().drop(while: isSpace)
            }
            guard !rest.isEmpty, !startsBlock(rest) else { return nil }
            if MarkdownFence.listMarker(rest) != nil {
                guard isAlone, rest.startIndex >= prefix.column else { return nil }
                isDoubtful = true
            } else if rest.first == UInt8(ascii: "|") || isUnderline(rest) {
                guard isAlone else { return nil }
                isDoubtful = true
            }
            content.append(0x0A)
            guard let end = dollars(rest) else {
                content += rest
                continue
            }
            let after = rest[(end + 2)...]
            let endsLine = after.allSatisfy(isSpace), startsLine = end == rest.startIndex
            let isAloneToo = isAlone && startsLine && endsLine
            // A bar after it is a table's.
            guard startsLine || endsLine, isAloneToo || !isDoubtful && !after.contains(UInt8(ascii: "|")) else { return nil }
            content += rest[..<end]
            let formula = String(decoding: content, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return formula.isEmpty || !canEnd(before: after) ? nil : (formula, index, end + 2)
        }
        return nil
    }

    /// Whether a line starts a fence, a heading, or HTML, also right after text.
    private static func startsBlock(_ line: ArraySlice<UInt8>) -> Bool {
        if line.starts(with: "```".utf8) || line.starts(with: "~~~".utf8) || line.first == UInt8(ascii: ">") { return true }
        let heading = line.prefix { $0 == UInt8(ascii: "#") }.count
        if (1...6).contains(heading), line.dropFirst(heading).first.map(isSpace) ?? true { return true }
        return line.first == UInt8(ascii: "<") && (line.dropFirst().first.map { isWord($0) || "/!?".utf8.contains($0) } ?? false)
    }

    /// Whether a line would make a heading of the text before it, or a rule.
    private static func isUnderline(_ line: ArraySlice<UInt8>) -> Bool {
        guard let first = line.first, "=-*_".utf8.contains(first) else { return false }
        return line.allSatisfy { $0 == first || isSpace($0) }
    }

    /// The first `$$` that isn't escaped.
    private static func dollars(_ line: ArraySlice<UInt8>) -> Int? {
        var index = line.startIndex
        while index + 1 < line.endIndex {
            if line[index] == backslash { index += 2; continue }
            if line[index] == dollar, line[index + 1] == dollar { return index }
            index += 1
        }
        return nil
    }

    /// The line with a marker for each formula in it, outside code, tags, and addresses. If a `$$` has no end
    /// on the line, only the line up to it, and where it is.
    private mutating func marked(_ line: [UInt8]) -> ([UInt8], open: Int?) {
        var result: [UInt8] = []
        var index = 0
        /// Runs of backticks that nothing closes, by length, and ends that the rest of the line doesn't have.
        var openTicks = Set<Int>()
        var missing = Set<UInt8>()
        let columns = line.count { $0 == UInt8(ascii: "|") }

        /// Copies the line up to and with the next `end`, if there is one.
        func copy(to end: UInt8) -> Bool {
            guard !missing.contains(end) else { return false }
            guard let last = Self.first(end, in: line[(index + 1)...]) else {
                missing.insert(end)
                return false
            }
            result += line[index...last]
            index = last + 1
            return true
        }

        while index < line.count {
            let byte = line[index]
            switch byte {
            case Self.backslash where index + 1 < line.count:
                result += line[index...(index + 1)]
                index += 2
                continue
            case Self.tick:
                let count = line[index...].prefix { $0 == Self.tick }.count
                var end = index + count
                if !openTicks.contains(count) {
                    var run = 0, next = end
                    while next < line.count {
                        run = line[next] == Self.tick ? run + 1 : 0
                        next += 1
                        if run == count, next == line.count || line[next] != Self.tick { end = next; break }
                    }
                    if end == index + count { openTicks.insert(count) }
                }
                result += line[index..<end]
                index = end
                continue
            case UInt8(ascii: "[") where hasLabels:
                if copy(to: UInt8(ascii: "]")) { continue }
            // A link's address.
            case UInt8(ascii: "(") where index > 0 && line[index - 1] == UInt8(ascii: "]"):
                if copy(to: UInt8(ascii: ")")) { continue }
            case UInt8(ascii: "<") where index + 1 < line.count && (Self.isWord(line[index + 1]) || "/!?".utf8.contains(line[index + 1])):
                if copy(to: UInt8(ascii: ">")) { continue }
            case UInt8(ascii: ":") where line[index...].starts(with: "://".utf8):
                let end = line[index...].firstIndex(where: Self.isSpace) ?? line.count
                result += line[index..<end]
                index = end
                continue
            default: break
            }
            guard byte == Self.dollar else {
                result.append(byte)
                index += 1
                continue
            }
            let width = line[index...].prefix { $0 == Self.dollar }.count
            let start = index + width
            guard width <= 2, index == 0 || !Self.isWord(line[index - 1]), formulas.count < Self.maximumFormulas else {
                result += line[index..<start]
                index = start
                continue
            }
            if width == 2, !missing.contains(Self.dollar), Self.dollars(line[start...]) == nil {
                missing.insert(Self.dollar)
                return (result, index)
            }
            let hasTicks = width == 1 && start < line.count && line[start] == Self.tick
            // The next `$` is the only one that can close it.
            var close = hasTicks ? start + 1 : start
            while close < line.count, close - start <= Self.maximumInline, line[close] != Self.dollar {
                close += line[close] == Self.backslash && !hasTicks ? 2 : 1
            }
            let end = close + width
            var formula = line[start..<max(start, min(close, line.count))]
            var isFormula = end <= line.count && close - start <= Self.maximumInline
                && line[close..<end].allSatisfy { $0 == Self.dollar } && Self.canEnd(before: line[end...])
            if hasTicks {
                isFormula = isFormula && formula.count > 2 && formula.last == Self.tick
                formula = formula.dropFirst().dropLast()
            } else if width == 1 {
                isFormula = isFormula && !formula.isEmpty && !Self.isSpace(formula.first!) && !Self.isSpace(formula.last!)
            }
            // In a table, a bar ends the cell, also inside a formula.
            let bars = formula.count { $0 == UInt8(ascii: "|") }
            if bars > 0, bars < columns || formula.allSatisfy({ $0 == UInt8(ascii: "|") || Self.isSpace($0) }) { isFormula = false }
            let source = String(decoding: formula, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard isFormula, !source.isEmpty else {
                result += line[index..<start]
                index = start
                continue
            }
            formulas.append(MarkdownFormula(source: source, isDisplay: width == 2))
            result += markers.add(String(decoding: line[index..<end], as: UTF8.self)).utf8
            index = end
        }
        return (result, nil)
    }

    // MARK: - Putting them back

    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard !formulas.isEmpty else { return blocks }
        return blocks.map { block in
            // A formula on its own is the same as a fence of `math`, unless it is a link, a description, or styled.
            if case .paragraph(let text) = block.content,
               text.spans.allSatisfy({ $0.looksLike(MarkdownSpan(text: "")) }),
               let only = markers.only(block), only.count == 1, formulas[only[0]].isDisplay {
                var block = block
                block.content = .code(language: MarkdownDrawing.Kind.math.rawValue, formulas[only[0]].source)
                return block
            }
            return markers.replacing(in: block) { marker, span in
                var span = span
                span.text = formulas[marker].source
                span.formula = formulas[marker]
                return span
            }
        }
    }
}

/// What the preview draws from a description in the document: a formula or a diagram.
struct MarkdownDrawing: Hashable, Sendable {
    /// The names their fences have.
    enum Kind: String, Hashable, Sendable {
        case math, mermaid

        /// Quarto writes `{mermaid}`.
        init?(fence language: String) {
            let name = language.lowercased()
            self.init(rawValue: name == "{mermaid}" ? "mermaid" : name)
        }
    }

    var kind: Kind
    var source: String
    /// Part of a line of text.
    var isInline = false
    /// A formula set large.
    var isDisplay = true

    /// Longer ones stay text.
    static let maximumBytes = 50_000
}

extension MarkdownBlock.Content {
    /// The drawing a fence describes.
    var drawing: MarkdownDrawing? {
        guard case .code(let language?, let source) = self, let kind = MarkdownDrawing.Kind(fence: language),
              source.utf8.count <= MarkdownDrawing.maximumBytes, !source.allSatisfy(\.isWhitespace) else { return nil }
        return MarkdownDrawing(kind: kind, source: source)
    }
}
