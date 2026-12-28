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

    /// Longer formulas stay as they are written.
    private static let maximumInline = 1_000
    private static let maximumDisplay = 10_000
    private static let maximumLines = 200

    init(_ text: String) {
        markers = MarkdownMarkers(for: text)
        markdown = text
        guard text.utf8.contains(UInt8(ascii: "$")) else { return }
        var fence = MarkdownFence()
        let lines = LineDiff.split(text)
        var result: [String] = []
        var index = 0
        /// No `$$` closes one opened before this line.
        var unclosed = 0
        while index < lines.count {
            let line = lines[index]
            let bytes = Array(line.utf8)
            fence.begin(bytes[...])
            let wasOpen = fence.isOpen
            fence.read(bytes[...])
            guard !wasOpen, !fence.isOpen else {
                result.append(line)
                index += 1
                continue
            }
            if index >= unclosed, let start = Self.displayStart(bytes) {
                switch Self.display(lines, from: index, start: start) {
                case .success(let (formula, end)):
                    let source = lines[index...end].joined(separator: "\n")
                    formulas.append(MarkdownFormula(source: formula, isDisplay: true))
                    result.append(String(decoding: bytes[..<start], as: UTF8.self)
                        + markers.add(String(source.utf8.dropFirst(start)) ?? source))
                    index = end + 1
                    continue
                case .failure(let none): unclosed = none.before
                }
            }
            result.append(marked(bytes))
            index += 1
        }
        if !formulas.isEmpty { markdown = result.joined(separator: "\n") }
    }

    private struct Unclosed: Error { var before: Int }

    /// Where a line's opening `$$` is, if the line starts with it. Four spaces in, it is code.
    private static func displayStart(_ line: [UInt8]) -> Int? {
        let start = line.prefix { $0 == 0x20 }.count
        return start < 4 && line[start...].starts(with: "$$".utf8) ? start : nil
    }

    /// A formula that starts a line and ends one. A blank line ends the paragraph, so none goes past it.
    private static func display(_ lines: [String], from first: Int, start: Int) -> Result<(String, Int), Unclosed> {
        var content: [UInt8] = []
        var index = first
        while index < min(lines.count, first + maximumLines), content.count <= maximumDisplay {
            var line = Array(lines[index].utf8)
            if index == first { line.removeFirst(start + 2) } else {
                if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { break }
                content.append(0x0A)
            }
            if let end = dollars(line) {
                // Text after the end makes the formula part of a line, which `marked` reads.
                guard line[(end + 2)...].allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { return .failure(Unclosed(before: index)) }
                content += line[..<end]
                let formula = String(decoding: content, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return formula.isEmpty ? .failure(Unclosed(before: index)) : .success((formula, index))
            }
            content += line
            index += 1
        }
        return .failure(Unclosed(before: index))
    }

    /// The first `$$` that isn't escaped.
    private static func dollars(_ line: [UInt8]) -> Int? {
        var index = 0
        while index + 1 < line.count {
            if line[index] == UInt8(ascii: "\\") { index += 2; continue }
            if line[index] == UInt8(ascii: "$"), line[index + 1] == UInt8(ascii: "$") { return index }
            index += 1
        }
        return nil
    }

    /// The line with a marker for each formula in it, outside code.
    private mutating func marked(_ line: [UInt8]) -> String {
        let dollar = UInt8(ascii: "$"), tick = UInt8(ascii: "`")
        guard line.contains(dollar) else { return String(decoding: line, as: UTF8.self) }
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
        /// Part of a word or a number, so a `$` beside it is a price or a variable. Letters beyond ASCII count.
        func isWord(_ byte: UInt8) -> Bool {
            byte >= 0x80 || (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
        }
        let columns = line.count { $0 == UInt8(ascii: "|") }
        var result: [UInt8] = []
        var index = 0
        /// Runs of backticks that nothing closes, by length.
        var openTicks = Set<Int>()
        while index < line.count {
            let byte = line[index]
            if byte == UInt8(ascii: "\\"), index + 1 < line.count {
                result += line[index...(index + 1)]
                index += 2
                continue
            }
            if byte == tick {
                let count = line[index...].prefix { $0 == tick }.count
                var end = index + count
                if !openTicks.contains(count) {
                    var run = 0, next = end
                    while next < line.count {
                        run = line[next] == tick ? run + 1 : 0
                        next += 1
                        if run == count, next == line.count || line[next] != tick { end = next; break }
                    }
                    if end == index + count { openTicks.insert(count) }
                }
                result += line[index..<end]
                index = end
                continue
            }
            guard byte == dollar else {
                result.append(byte)
                index += 1
                continue
            }
            let width = line[index...].prefix { $0 == dollar }.count
            let start = index + width
            guard width <= 2, start < line.count, index == 0 || !isWord(line[index - 1]) else {
                result += line[index..<start]
                index = start
                continue
            }
            let hasTicks = width == 1 && line[start] == tick
            // The next `$` is the only one that can close it.
            var close = hasTicks ? start + 1 : start
            while close < line.count, close - start <= Self.maximumInline, line[close] != dollar {
                close += line[close] == UInt8(ascii: "\\") && !hasTicks ? 2 : 1
            }
            let end = close + width
            var formula = line[start..<max(start, min(close, line.count))]
            var isFormula = end <= line.count && close - start <= Self.maximumInline && line[close..<end].allSatisfy { $0 == dollar }
                && (end == line.count || !isWord(line[end]) && line[end] != dollar)
            if hasTicks {
                isFormula = isFormula && formula.count > 2 && formula.last == tick
                formula = formula.dropFirst().dropLast()
            } else if width == 1 {
                isFormula = isFormula && !formula.isEmpty && !isSpace(formula.first!) && !isSpace(formula.last!)
            }
            // In a table, a bar ends the cell, also inside a formula.
            let bars = formula.count { $0 == UInt8(ascii: "|") }
            if bars > 0, bars < columns { isFormula = false }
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
        return String(decoding: result, as: UTF8.self)
    }

    // MARK: - Putting them back

    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard !formulas.isEmpty else { return blocks }
        return blocks.map { block in
            // A formula on its own is the same as a fence of `math`.
            if case .paragraph = block.content, let only = markers.only(block), only.count == 1, formulas[only[0]].isDisplay {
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
    /// Set small enough for a line of text.
    var isInline = false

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
