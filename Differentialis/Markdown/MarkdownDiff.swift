import Foundation

/// What to highlight in one side of a changed block. Ranges are `Character` offsets.
struct MarkdownMarks: Equatable, Sendable {
    /// In the block's text or code.
    var text: [Range<Int>] = []
    /// In a table's cells, by row and column.
    var cells: [Cell: [Range<Int>]] = [:]
    /// A table's rows that only this side has.
    var rows: Set<Int> = []
    /// Cells of a table's columns that only this side has.
    var wholeCells: Set<Cell> = []
    /// The checkbox was ticked or cleared.
    var checkbox = false

    struct Cell: Hashable, Sendable {
        var row: Int
        var column: Int
    }

    func isWhole(_ cell: Cell) -> Bool { rows.contains(cell.row) || wholeCells.contains(cell) }

    var changedRows: Set<Int> { rows.union(cells.keys.map(\.row)).union(wholeCells.map(\.row)) }
}

struct MarkdownDiffRow: Identifiable, Sendable {
    let id = UUID()
    var kind: DiffRow.Kind
    var left: MarkdownBlock?
    var right: MarkdownBlock?
    var leftMarks = MarkdownMarks()
    var rightMarks = MarkdownMarks()
    /// A changed row's two versions written as one, for tracked changes in the unified layout.
    /// Nil when they don't combine, which leaves showing one after the other.
    var woven: MarkdownWoven?
}

/// Two Markdown documents lined up block by block.
struct MarkdownDiff: Sendable {
    var rows: [MarkdownDiffRow] = []
    var stats = DiffStats()
    /// The first row of each run of changes, for Next and Previous Change.
    var changeIDs: [UUID] = []

    init(_ a: [MarkdownBlock], _ b: [MarkdownBlock]) {
        var removed: [Int] = [], added: [Int] = []

        func flush() {
            Self.align(removed, added, score: MarkdownSimilarity(a, b, removed, added).score) { i, j in
                switch (i, j) {
                case let (i?, j?):
                    let marks = Self.marks(a[i], b[j])
                    rows.append(MarkdownDiffRow(kind: .modified, left: a[i], right: b[j],
                                                leftMarks: marks.left, rightMarks: marks.right,
                                                woven: MarkdownWoven(a[i], b[j], marks)))
                    stats.modifications += 1
                case let (i?, nil):
                    rows.append(MarkdownDiffRow(kind: .deleted, left: a[i]))
                    stats.deletions += 1
                case let (nil, j?):
                    rows.append(MarkdownDiffRow(kind: .inserted, right: b[j]))
                    stats.insertions += 1
                case (nil, nil): break
                }
            }
            removed = []
            added = []
        }

        for edit in myersDiff(a.map(\.key), b.map(\.key)) {
            switch edit {
            case .equal(let i, let j):
                flush()
                // The one place an item's number counts: where its list starts from.
                let renumbered = zip(Self.listStarts(a[i]), Self.listStarts(b[j]))
                    .contains { $0 != nil && $1 != nil && $0 != $1 }
                rows.append(MarkdownDiffRow(kind: renumbered ? .modified : .equal, left: a[i], right: b[j],
                                            woven: renumbered ? MarkdownWoven(block: b[j]) : nil))
                if renumbered { stats.modifications += 1 }
            case .delete(let i): removed.append(i)
            case .insert(let j): added.append(j)
            }
        }
        flush()
        for (index, row) in rows.enumerated() where row.kind.isChange {
            if index == 0 || !rows[index - 1].kind.isChange { changeIDs.append(row.id) }
        }
    }

    /// The first number of each list that starts at this block, by nesting level. Compared only where
    /// both sides start a list, so an item moved down its list isn't a change.
    private static func listStarts(_ block: MarkdownBlock) -> [Int?] {
        block.containers.map { container in
            guard case .item(let item) = container, item.isStart, item.startsList else { return nil }
            return item.number
        }
    }

    // MARK: - Pairing

    /// Largest number of comparisons for finding the best pairs; beyond it each removed block takes the
    /// first good match among the next few.
    private static let maximumComparisons = 2_500
    private static let pairingWindow = 8

    /// Pairs removed items with added ones, in order, where `score` gives how alike they are (nil for
    /// not at all). Calls `emit` with each pair, and each item left over, in display order.
    private static func align(_ removed: [Int], _ added: [Int], score: (Int, Int) -> Double?,
                              emit: (Int?, Int?) -> Void) {
        var pairs: [(Int, Int)] = []
        let n = removed.count, m = added.count
        if n * m <= maximumComparisons {
            var best = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
            var scores = Array(repeating: Array(repeating: nil as Double?, count: m), count: n)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    let value = score(removed[i], added[j])
                    scores[i][j] = value
                    best[i][j] = max(best[i + 1][j], best[i][j + 1], value.map { $0 + best[i + 1][j + 1] } ?? 0)
                }
            }
            var i = 0, j = 0
            while i < n, j < m {
                if let value = scores[i][j], best[i][j] == value + best[i + 1][j + 1] {
                    pairs.append((i, j))
                    i += 1
                    j += 1
                } else if best[i][j] == best[i + 1][j] {
                    i += 1
                } else {
                    j += 1
                }
            }
        } else {
            var next = 0
            for i in 0..<n {
                guard let j = (next..<min(m, next + pairingWindow)).first(where: { score(removed[i], added[$0]) != nil })
                else { continue }
                pairs.append((i, j))
                next = j + 1
            }
        }
        var i = 0, j = 0
        for (pairI, pairJ) in pairs + [(n, m)] {
            while i < pairI { emit(removed[i], nil); i += 1 }
            while j < pairJ { emit(nil, added[j]); j += 1 }
            guard pairI < n else { break }
            emit(removed[pairI], added[pairJ])
            i = pairI + 1
            j = pairJ + 1
        }
    }

    // MARK: - Highlights

    private static func marks(_ a: MarkdownBlock, _ b: MarkdownBlock) -> (left: MarkdownMarks, right: MarkdownMarks) {
        var left = MarkdownMarks(), right = MarkdownMarks()
        if checkbox(a) != checkbox(b) {
            left.checkbox = checkbox(a) != nil
            right.checkbox = checkbox(b) != nil
        }
        switch (a.content, b.content) {
        case (.heading(_, let old), .heading(_, let new)), (.heading(_, let old), .paragraph(let new)),
             (.paragraph(let old), .heading(_, let new)), (.paragraph(let old), .paragraph(let new)):
            (left.text, right.text) = textMarks(old, new)
        case (.code(_, let old), .code(_, let new)), (.html(let old), .html(let new)):
            (left.text, right.text) = codeMarks(old, new)
        case (.table(let old), .table(let new)):
            tableMarks(old, new, &left, &right)
        default: break
        }
        return (left, right)
    }

    private static func checkbox(_ block: MarkdownBlock) -> Bool? {
        guard case .item(let item)? = block.containers.last else { return nil }
        return item.isChecked
    }

    /// Changed words, and words that read the same but changed style or link.
    static func textMarks(_ a: MarkdownText, _ b: MarkdownText) -> (left: [Range<Int>], right: [Range<Int>]) {
        let aPlain = a.plain, bPlain = b.plain
        let words = charDiff(aPlain, bPlain)
        let aKept = unmarked(aPlain.count, words.left), bKept = unmarked(bPlain.count, words.right)
        guard aKept.count == bKept.count else { return (words.left, words.right) }
        let aStyles = looks(a), bStyles = looks(b)
        // A character can be made of parts of two spans, so counts may not add up.
        guard aStyles.count == aPlain.count, bStyles.count == bPlain.count else { return (words.left, words.right) }
        var left = words.left, right = words.right
        for (i, j) in zip(aKept, bKept) where aStyles[i] != bStyles[j] {
            left.append(i..<(i + 1))
            right.append(j..<(j + 1))
        }
        return (joined(left), joined(right))
    }

    private struct Look: Equatable {
        var style: MarkdownSpan.Style
        var link: String?
        var image: String?
    }

    private static func looks(_ text: MarkdownText) -> [Look] {
        text.spans.flatMap { span in
            Array(repeating: Look(style: span.style, link: span.link, image: span.image), count: span.text.count)
        }
    }

    private static func unmarked(_ count: Int, _ marked: [Range<Int>]) -> [Int] {
        var isMarked = Array(repeating: false, count: count)
        for range in marked { for index in range where index < count { isMarked[index] = true } }
        return isMarked.indices.filter { !isMarked[$0] }
    }

    static func joined(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// Line by line, as the text diff compares them.
    private static func codeMarks(_ a: String, _ b: String) -> (left: [Range<Int>], right: [Range<Int>]) {
        func starts(_ text: String) -> [Int] {
            var starts = [0]
            for (offset, character) in text.enumerated() where character.isNewline { starts.append(offset + 1) }
            return starts
        }
        let aStarts = starts(a), bStarts = starts(b)
        var left: [Range<Int>] = [], right: [Range<Int>] = []
        func mark(_ number: Int?, _ text: String?, _ highlights: [Range<Int>]?, _ starts: [Int],
                  _ ranges: inout [Range<Int>]) {
            guard let number, let text, number <= starts.count else { return }
            let start = starts[number - 1]
            ranges += (highlights ?? [0..<text.count]).map { ($0.lowerBound + start)..<($0.upperBound + start) }
        }
        for row in LineDiff.rows(a, b) where row.kind.isChange {
            let modified = row.kind == .modified
            mark(row.leftNumber, row.leftText, modified ? row.leftHighlights : nil, aStarts, &left)
            mark(row.rightNumber, row.rightText, modified ? row.rightHighlights : nil, bStarts, &right)
        }
        return (left, right)
    }

    /// How two tables' columns and rows line up, in display order. Nil where one side has none.
    struct TableAlignment {
        var columns: [(old: Int?, new: Int?)] = []
        var rows: [(old: Int?, new: Int?)] = []
    }

    static func align(_ a: MarkdownTable, _ b: MarkdownTable) -> TableAlignment {
        var result = TableAlignment()
        guard let aHeader = a.rows.first, let bHeader = b.rows.first else { return result }
        // With as many columns on both sides a header that differs was renamed, not swapped out.
        if aHeader.count == bHeader.count {
            result.columns = aHeader.indices.map { ($0, $0) }
        } else {
            for edit in myersDiff(aHeader.map { ExactText($0.plain) }, bHeader.map { ExactText($0.plain) }) {
                switch edit {
                case .equal(let i, let j): result.columns.append((i, j))
                case .delete(let i): result.columns.append((i, nil))
                case .insert(let j): result.columns.append((nil, j))
                }
            }
        }
        let columns = result.columns.compactMap { pair in
            if let old = pair.old, let new = pair.new { (old, new) } else { nil }
        }
        func key(_ row: [MarkdownText], _ columns: [Int]) -> ExactText {
            ExactText(columns.map { row[$0].plain }.joined(separator: "\u{1F}"))
        }
        let aKeys = a.rows.dropFirst().map { key($0, columns.map(\.0)) }
        let bKeys = b.rows.dropFirst().map { key($0, columns.map(\.1)) }
        result.rows = [(0, 0)]
        var removed: [Int] = [], added: [Int] = []
        func flush() {
            align(removed, added, score: { i, j in
                let same = columns.count { from, to in
                    !a.rows[i][from].plain.isEmpty && a.rows[i][from].plain.hasSameBytes(as: b.rows[j][to].plain)
                }
                return same > 0 ? Double(same) / Double(columns.count) : nil
            }, emit: { result.rows.append(($0, $1)) })
            removed = []
            added = []
        }
        for edit in myersDiff(aKeys, bKeys) {
            switch edit {
            case .equal(let i, let j):
                flush()
                result.rows.append((i + 1, j + 1))
            case .delete(let i): removed.append(i + 1)
            case .insert(let j): added.append(j + 1)
            }
        }
        flush()
        return result
    }

    private static func tableMarks(_ a: MarkdownTable, _ b: MarkdownTable,
                                   _ left: inout MarkdownMarks, _ right: inout MarkdownMarks) {
        let alignment = align(a, b)
        for row in alignment.rows {
            guard let i = row.old, let j = row.new else {
                if let i = row.old { left.rows.insert(i) }
                if let j = row.new { right.rows.insert(j) }
                continue
            }
            for column in alignment.columns {
                switch (column.old, column.new) {
                case let (from?, to?):
                    let marks = textMarks(a.rows[i][from], b.rows[j][to])
                    if !marks.left.isEmpty { left.cells[.init(row: i, column: from)] = marks.left }
                    if !marks.right.isEmpty { right.cells[.init(row: j, column: to)] = marks.right }
                case let (from?, nil): left.wholeCells.insert(.init(row: i, column: from))
                case let (nil, to?): right.wholeCells.insert(.init(row: j, column: to))
                case (nil, nil): break
                }
            }
        }
    }
}

/// How alike two blocks are, to tell an edited block from one that took another's place.
private struct MarkdownSimilarity {
    private static let threshold = 0.4
    /// Words read from one block; a long one is judged by its start.
    private static let maximumWords = 1_000

    private struct Words {
        var counts: [Substring: Int] = [:]
        var total = 0
    }

    private let a: [MarkdownBlock]
    private let b: [MarkdownBlock]
    private let aWords: [Int: Words]
    private let bWords: [Int: Words]

    init(_ a: [MarkdownBlock], _ b: [MarkdownBlock], _ removed: [Int], _ added: [Int]) {
        self.a = a
        self.b = b
        // Nothing to pair: skip reading the words.
        let pairs = !removed.isEmpty && !added.isEmpty
        aWords = Dictionary(uniqueKeysWithValues: pairs ? removed.map { ($0, Self.words(a[$0].plain)) } : [])
        bWords = Dictionary(uniqueKeysWithValues: pairs ? added.map { ($0, Self.words(b[$0].plain)) } : [])
    }

    func score(_ i: Int, _ j: Int) -> Double? {
        guard comparable(a[i].content, b[j].content), let left = aWords[i], let right = bWords[j] else { return nil }
        if case .rule = a[i].content { return 1 }
        let total = left.total + right.total
        var shared = 0
        let (few, many) = left.counts.count <= right.counts.count ? (left, right) : (right, left)
        for (word, count) in few.counts { shared += min(count, many.counts[word] ?? 0) }
        var score = total == 0 ? 0 : 2 * Double(shared) / Double(total)
        // One edited word is all of a short heading, so compare its letters.
        if score < Self.threshold, min(left.total, right.total) <= 3, max(left.total, right.total) <= 8 {
            score = similarity(a[i].plain, b[j].plain)
            guard score >= 0.5 else { return nil }
        }
        return score >= Self.threshold ? score : nil
    }

    private func comparable(_ a: MarkdownBlock.Content, _ b: MarkdownBlock.Content) -> Bool {
        switch (a, b) {
        case (.heading, .heading), (.paragraph, .paragraph), (.heading, .paragraph), (.paragraph, .heading),
             (.code, .code), (.html, .html), (.rule, .rule), (.table, .table): return true
        default: return false
        }
    }

    private static func words(_ text: String) -> Words {
        var words = Words()
        for word in text.split(maxSplits: maximumWords, whereSeparator: { !$0.isLetter && !$0.isNumber })
            .prefix(maximumWords) {
            words.counts[word, default: 0] += 1
            words.total += 1
        }
        return words
    }
}

/// Which part of an enormous block to draw. The preview lays a block out whole, so one with thousands
/// of table rows or a megabyte in one paragraph would hold up the window.
enum MarkdownExcerpt {
    static let maximumCharacters = 20_000
    static let maximumCells = 2_000
    static let maximumColumns = 40

    /// The characters to draw, starting near the first change.
    static func characters(count: Int, marks: [Range<Int>]) -> Range<Int> {
        guard count > maximumCharacters else { return 0..<count }
        let first = marks.map(\.lowerBound).min() ?? 0
        let start = min(max(0, first - 200), count - maximumCharacters)
        return start..<(start + maximumCharacters)
    }

    /// The table rows to draw: the header, then changed rows before others, in order.
    static func rows(_ table: MarkdownTable, changed: Set<Int>) -> [Int] {
        let columns = max(1, min(maximumColumns, table.alignments.count))
        let limit = maximumCells / columns
        guard table.rows.count > limit else { return Array(table.rows.indices) }
        var shown = Set([0])
        for row in table.rows.indices where changed.contains(row) && shown.count < limit { shown.insert(row) }
        for row in table.rows.indices where shown.count < limit { shown.insert(row) }
        return shown.sorted()
    }

    /// Column widths for a table given `available` width: each as wide as it wants when they all fit,
    /// else the wide ones share what the narrow ones leave.
    static func columnWidths(ideal: [Double], available: Double) -> [Double] {
        guard ideal.reduce(0, +) > available, !ideal.isEmpty else { return ideal }
        var widths = ideal
        var remaining = max(0, available)
        var left = ideal.count
        for index in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }) {
            widths[index] = min(ideal[index], remaining / Double(left))
            remaining -= widths[index]
            left -= 1
        }
        return widths
    }
}
