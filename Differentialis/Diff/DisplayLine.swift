import Foundation

/// How one line of a text diff is drawn: tabs expanded to the next tab stop, and with invisibles
/// on, spaces and tabs swapped for visible marks. The source text is never changed; this is only
/// what's shown, so copy actions keep reading the original line.
///
/// Highlights, syntax tokens, and Find matches are Character offsets into the source line; `map`
/// moves them onto the displayed text.
struct DisplayLine: Equatable, Sendable {
    /// Drawn for a space when invisibles are shown.
    static let spaceMark: Character = "·"
    /// Drawn at the start of a tab's expansion when invisibles are shown.
    static let tabMark: Character = "→"

    /// The tab widths offered in Settings, in spaces.
    static let tabWidths = [2, 4, 8]
    static let defaultTabWidth = 4

    /// The text to draw.
    let text: String
    /// Display offset of each source Character, plus one entry past the end. Empty when the two
    /// line up one to one (no tabs).
    private let offsets: [Int]
    /// Display ranges holding the marks for spaces and tabs (empty with invisibles off).
    let marks: [Range<Int>]
    /// Display ranges holding marks for trailing whitespace, drawn stronger than other marks.
    let trailingMarks: [Range<Int>]

    /// - Parameters:
    ///   - tabWidth: Columns between tab stops; values under 1 are treated as 1.
    ///   - showInvisibles: Draw spaces as `·` and tabs as `→` (padded to the tab stop).
    init(_ line: String, tabWidth: Int, showInvisibles: Bool) {
        let width = max(1, tabWidth)
        // Fast path: nothing to expand or mark.
        guard line.contains(where: { $0 == "\t" || (showInvisibles && $0 == " ") }) else {
            text = line
            offsets = []
            marks = []
            trailingMarks = []
            return
        }
        // By Character: `contains("\t")` searches for a string, which misses a tab followed by a
        // combining mark.
        let hasTabs = line.contains { $0 == "\t" }
        // Where trailing whitespace starts, in source Characters.
        var trailingStart = line.count
        for character in line.reversed() {
            guard character == " " || character == "\t" else { break }
            trailingStart -= 1
        }

        var output = ""
        var offsets: [Int] = []
        var marks: [Range<Int>] = []
        var trailing: [Range<Int>] = []
        if hasTabs { offsets.reserveCapacity(line.count + 1) }
        var column = 0
        var afterTab = false
        for (index, character) in line.enumerated() {
            // A combining mark right after a tab joins the expansion's last column when drawn, so
            // it takes no column of its own.
            if afterTab, character != "\t", character != " ", "\(Self.spaceMark)\(character)".count == 1 { column -= 1 }
            afterTab = character == "\t"
            if hasTabs { offsets.append(column) }
            switch character {
            case "\t":
                let span = width - column % width
                if showInvisibles {
                    output.append(Self.tabMark)
                    output.append(String(repeating: " ", count: span - 1))
                    if index >= trailingStart { trailing.append(column..<column + span) } else { marks.append(column..<column + span) }
                } else {
                    output.append(String(repeating: " ", count: span))
                }
                column += span
            case " " where showInvisibles:
                output.append(Self.spaceMark)
                if index >= trailingStart { trailing.append(column..<column + 1) } else { marks.append(column..<column + 1) }
                column += 1
            default:
                output.append(character)
                column += 1
            }
        }
        if hasTabs { offsets.append(column) }
        text = output
        self.offsets = offsets
        self.marks = Self.merged(marks)
        trailingMarks = Self.merged(trailing)
    }

    /// Source and display offsets are the same (no tabs to expand), so ranges need no mapping.
    var isOneToOne: Bool { offsets.isEmpty }

    /// The display range for a source range, clamped to the line.
    func map(_ range: Range<Int>) -> Range<Int> {
        guard !offsets.isEmpty else { return range }
        let last = offsets.count - 1
        let lower = offsets[min(max(range.lowerBound, 0), last)]
        let upper = offsets[min(max(range.upperBound, 0), last)]
        return lower..<max(lower, upper)
    }

    func map(_ ranges: [Range<Int>]) -> [Range<Int>] {
        offsets.isEmpty ? ranges : ranges.map(map)
    }

    /// Joins touching ranges, so a run of marks is painted in one go.
    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges {
            if let last = result.last, last.upperBound == range.lowerBound {
                result[result.count - 1] = last.lowerBound..<range.upperBound
            } else {
                result.append(range)
            }
        }
        return result
    }
}

/// How a line ends, for the line-ending badges drawn with invisibles on.
enum LineEnding: String, Sendable {
    case lf = "LF"
    case crlf = "CRLF"
    case cr = "CR"

    /// Each line's ending, one entry per line of `LineDiff.split(text)`; nil for a last line with
    /// no terminator (including the one line of an empty text).
    static func endings(in text: String) -> [LineEnding?] {
        var result: [LineEnding?] = []
        var pendingCR = false
        var lineHasContent = false
        for byte in text.utf8 {
            if pendingCR {
                pendingCR = false
                if byte == 0x0A {
                    result.append(.crlf)
                    lineHasContent = false
                    continue
                }
                result.append(.cr)
                lineHasContent = false
            }
            switch byte {
            case 0x0D: pendingCR = true
            case 0x0A:
                result.append(.lf)
                lineHasContent = false
            default: lineHasContent = true
            }
        }
        if pendingCR {
            result.append(.cr)
        } else if lineHasContent || result.isEmpty {
            // Text after the last terminator, or an empty text: one more line, unterminated.
            result.append(nil)
        }
        return result
    }

    /// The badge for a line shown once for both sides: one ending when they agree, else "A → B".
    static func label(_ a: LineEnding?, _ b: LineEnding?) -> String? {
        if a == b { return a?.rawValue }
        return "\(a?.rawValue ?? "none") → \(b?.rawValue ?? "none")"
    }

    /// The badge for a unified line drawn once: both endings when it holds both sides' text
    /// (so "CRLF → LF" when only the ending changed), else the ending of the side it shows.
    static func label(left: LineEnding?, right: LineEnding?, hasLeft: Bool, hasRight: Bool) -> String? {
        if hasLeft && hasRight { return label(left, right) }
        if hasLeft { return left?.rawValue }
        return hasRight ? right?.rawValue : nil
    }
}
