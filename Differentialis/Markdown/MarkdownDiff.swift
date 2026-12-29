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
    /// The list item's bullet, number, or checkbox is another one.
    var marker = false
    /// The code's language is another one.
    var language = false
    /// Where the first change in the text is, on whichever side has it. All before it is the same on
    /// both, so both sides of a long block can draw the same part.
    var focus: Int?
    /// The same for a table's cells.
    var cellFocus: [Cell: Int] = [:]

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
        var numbering = MarkdownNumbering(a, b)
        let letters = MarkdownSimilarity.Budget()

        func add(_ i: Int?, _ j: Int?, isEqual: Bool = false) {
            let isRenumbered = numbering.isRenumbered(i, j)
            switch (i, j) {
            case let (i?, j?):
                var row = MarkdownDiffRow(kind: isEqual && !isRenumbered ? .equal : .modified, left: a[i], right: b[j])
                // Whoever asked for a cancelled diff doesn't read it.
                if !isEqual, !Task.isCancelled {
                    (row.leftMarks, row.rightMarks) = Self.marks(a[i], b[j])
                    if !isRenumbered { row.woven = MarkdownWoven(a[i], b[j], (row.leftMarks, row.rightMarks)) }
                }
                if isRenumbered {
                    row.leftMarks.marker = true
                    row.rightMarks.marker = true
                }
                if row.kind.isChange { stats.modifications += 1 }
                rows.append(row)
            case let (i?, nil):
                rows.append(MarkdownDiffRow(kind: .deleted, left: a[i]))
                stats.deletions += 1
            case let (nil, j?):
                rows.append(MarkdownDiffRow(kind: .inserted, right: b[j]))
                stats.insertions += 1
            case (nil, nil): break
            }
        }

        func flush() {
            Self.align(removed, added, score: MarkdownSimilarity(a, b, removed, added, letters).score) { add($0, $1) }
            removed = []
            added = []
        }

        for edit in myersDiff(a.map(\.key), b.map(\.key)) {
            switch edit {
            case .equal(let i, let j):
                flush()
                add(i, j, isEqual: true)
            case .delete(let i): removed.append(i)
            case .insert(let j): added.append(j)
            }
        }
        flush()
        for (index, row) in rows.enumerated() where row.kind.isChange {
            if index == 0 || !rows[index - 1].kind.isChange { changeIDs.append(row.id) }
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
        if marker(a) != marker(b) {
            left.marker = true
            right.marker = true
        }
        switch (a.content, b.content) {
        case (.heading(_, let old), .heading(_, let new)), (.heading(_, let old), .paragraph(let new)),
             (.paragraph(let old), .heading(_, let new)), (.paragraph(let old), .paragraph(let new)):
            (left.text, right.text) = textMarks(old, new)
        case (.code(let oldLanguage, let old), .code(let newLanguage, let new)):
            left.language = oldLanguage != newLanguage
            right.language = left.language
            (left.text, right.text) = codeMarks(old, new)
        case (.html(let old), .html(let new)):
            (left.text, right.text) = codeMarks(old, new)
        case (.output(let old), .output(let new)):
            (left.text, right.text) = codeMarks(old.plain, new.plain)
            // A redrawn picture has the same name, so the name is what to mark.
            if left.text.isEmpty, right.text.isEmpty {
                left.text = [old.hiddenRange]
                right.text = [new.hiddenRange]
            }
        case (.component(let old), .component(let new)):
            (left.text, right.text) = MarkdownComponent.marks(old, new)
        case (.table(let old), .table(let new)):
            tableMarks(old, new, &left, &right)
        default: break
        }
        left.focus = (left.text + right.text).map(\.lowerBound).min()
        right.focus = left.focus
        return (left, right)
    }

    /// What kind of marker a list item starts with, whatever its number, or an alert's label.
    private static func marker(_ block: MarkdownBlock) -> String? {
        if case .alert(let alert, isStart: true)? = block.containers.last { return alert.rawValue }
        guard case .item(let item)? = block.containers.last, item.isStart else { return nil }
        if let isChecked = item.isChecked { return isChecked ? "checked" : "unchecked" }
        return item.number == nil ? "bullet" : "number"
    }

    /// Changed words, and words that read the same but changed style or link.
    static func textMarks(_ a: MarkdownText, _ b: MarkdownText) -> (left: [Range<Int>], right: [Range<Int>]) {
        // Not `charDiff`, which leaves long lines unmarked: a paragraph is often one long line.
        let aText = a.characters.map(ExactCharacter.init), bText = b.characters.map(ExactCharacter.init)
        let words = WordDiff.highlights(aText, bText)
        let aKept = unmarked(aText.count, words.left), bKept = unmarked(bText.count, words.right)
        // A highlight can take in the space or symbol beside it on one side only.
        let oldKept = aKept.map { aText[$0] }, newKept = bKept.map { bText[$0] }
        let same: [(Int, Int)] = oldKept == newKept ? Array(zip(aKept, bKept)) : myersDiff(oldKept, newKept).compactMap {
            if case .equal(let i, let j) = $0 { (aKept[i], bKept[j]) } else { nil }
        }
        let aStyles = looks(a), bStyles = looks(b)
        var left = words.left, right = words.right
        for (i, j) in same where aStyles[i] != bStyles[j] {
            left.append(i..<(i + 1))
            right.append(j..<(j + 1))
        }
        return (joined(left), joined(right))
    }

    private struct Look: Equatable {
        var style: MarkdownSpan.Style
        var link: String?
        var image: String?
        var picture: String?
        var note: String?
        /// Whole, so that one changed symbol marks all of a formula: it is drawn as one.
        var formula: MarkdownFormula?
    }

    private static func looks(_ text: MarkdownText) -> [Look] {
        text.spans.flatMap { span in
            Array(repeating: Look(style: span.style, link: span.link, image: span.image, picture: span.picture, note: span.note,
                                  formula: span.formula), count: span.text.count)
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
        let aStarts = lineStarts(a), bStarts = lineStarts(b)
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

    /// The `Character` offset of each line, for the lines `LineDiff.split` finds.
    static func lineStarts(_ text: String) -> [Int] {
        var starts = [0]
        for (offset, character) in text.enumerated() where character == "\n" || character == "\r" || character == "\r\n" {
            starts.append(offset + 1)
        }
        return starts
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
                    guard let focus = (marks.left + marks.right).map(\.lowerBound).min() else { continue }
                    let old = MarkdownMarks.Cell(row: i, column: from), new = MarkdownMarks.Cell(row: j, column: to)
                    if !marks.left.isEmpty { left.cells[old] = marks.left }
                    if !marks.right.isEmpty { right.cells[new] = marks.right }
                    left.cellFocus[old] = focus
                    right.cellFocus[new] = focus
                case let (from?, nil): left.wholeCells.insert(.init(row: i, column: from))
                case let (nil, to?): right.wholeCells.insert(.init(row: j, column: to))
                case (nil, nil): break
                }
            }
        }
    }
}

/// Tells a list whose numbers changed from one that only counts on past added or removed items.
private struct MarkdownNumbering {
    private struct Item {
        var level: Int
        var list: Int
        var number: Int
    }

    private struct ListPair: Hashable {
        var old: Int
        var new: Int
    }

    private let old: [[Item]]
    private let new: [[Item]]
    /// Items of each list that only its side has, so far.
    private var removed: [Int: Int] = [:]
    private var added: [Int: Int] = [:]
    /// How far apart two lists' numbers are, so that a change marks the first item it moves.
    private var shift: [ListPair: Int] = [:]

    init(_ a: [MarkdownBlock], _ b: [MarkdownBlock]) {
        old = Self.items(a)
        new = Self.items(b)
    }

    /// The numbered items that start at each block.
    private static func items(_ blocks: [MarkdownBlock]) -> [[Item]] {
        var lists: [Int: (id: Int, last: Int)] = [:]
        var next = 0
        return blocks.map { block in
            block.containers.enumerated().compactMap { level, container in
                guard case .item(let item) = container, item.isStart, let number = item.number else { return nil }
                // Steps with code between them are often lists of one, each counting on from the last.
                let list: Int
                if let open = lists[level], !item.startsList || number == open.last + 1 {
                    list = open.id
                } else {
                    list = next
                    next += 1
                }
                lists[level] = (list, number)
                return Item(level: level, list: list, number: number)
            }
        }
    }

    /// Call for every row, in order.
    mutating func isRenumbered(_ i: Int?, _ j: Int?) -> Bool {
        let before = i.map { old[$0] } ?? [], after = j.map { new[$0] } ?? []
        var isRenumbered = false
        for item in before {
            guard let other = after.first(where: { $0.level == item.level }) else {
                removed[item.list, default: 0] += 1
                continue
            }
            let distance = (other.number - added[other.list, default: 0]) - (item.number - removed[item.list, default: 0])
            let pair = ListPair(old: item.list, new: other.list)
            if distance != shift[pair, default: 0], item.number != other.number { isRenumbered = true }
            shift[pair] = distance
        }
        for item in after where !before.contains(where: { $0.level == item.level }) { added[item.list, default: 0] += 1 }
        return isRenumbered
    }
}

/// How alike two blocks are, to tell an edited block from one that took another's place.
private struct MarkdownSimilarity {
    private static let threshold = 0.4
    /// Words read from one block; a long one is judged by its start.
    private static let maximumWords = 1_000
    /// Text longer than this isn't compared letter by letter, which is slow.
    private static let maximumLetters = 80

    /// Letter by letter comparisons left for the whole document.
    final class Budget {
        var comparisons = 1_500
    }

    private struct Words {
        var counts: [Substring: Int] = [:]
        var total = 0
        /// The text, when it's short enough to compare its letters.
        var short: String?
    }

    private let a: [MarkdownBlock]
    private let b: [MarkdownBlock]
    private let aWords: [Int: Words]
    private let bWords: [Int: Words]
    private let budget: Budget

    init(_ a: [MarkdownBlock], _ b: [MarkdownBlock], _ removed: [Int], _ added: [Int], _ budget: Budget) {
        self.budget = budget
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
        if case .component(let old) = a[i].content, case .component(let new) = b[j].content {
            guard old.name.hasSameBytes(as: new.name) else { return nil }
            let same = Set(old.properties).intersection(new.properties).count
            return 0.5 + 0.5 * Double(same) / Double(max(1, old.properties.count, new.properties.count))
        }
        let total = left.total + right.total
        var shared = 0
        let (few, many) = left.counts.count <= right.counts.count ? (left, right) : (right, left)
        for (word, count) in few.counts { shared += min(count, many.counts[word] ?? 0) }
        var score = total == 0 ? 0 : 2 * Double(shared) / Double(total)
        // One edited word is all of a short heading, so compare its letters.
        if score < Self.threshold, min(left.total, right.total) <= 3, max(left.total, right.total) <= 8,
           let old = left.short, let new = right.short, budget.comparisons > 0 {
            budget.comparisons -= 1
            score = similarity(old, new)
            guard score >= 0.5 else { return nil }
        }
        return score >= Self.threshold ? score : nil
    }

    private func comparable(_ a: MarkdownBlock.Content, _ b: MarkdownBlock.Content) -> Bool {
        switch (a, b) {
        case (.heading, .heading), (.paragraph, .paragraph), (.heading, .paragraph), (.paragraph, .heading),
             (.code, .code), (.html, .html), (.rule, .rule), (.table, .table), (.component, .component),
             (.output, .output): return true
        default: return false
        }
    }

    private static func words(_ text: String) -> Words {
        var words = Words()
        if text.utf8.count <= maximumLetters * 4, text.count <= maximumLetters { words.short = text }
        func add(_ word: Substring) {
            words.counts[word, default: 0] += 1
            words.total += 1
        }
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex, words.total < maximumWords {
            let character = text[index], next = text.index(after: index)
            let standsAlone = character.isLetter && WordDiff.isWrittenWithoutSpaces(character)
            if !standsAlone, character.isLetter || character.isNumber {
                start = start ?? index
            } else {
                if let first = start { add(text[first..<index]) }
                start = nil
                if standsAlone { add(text[index..<next]) }
            }
            index = next
        }
        if let start { add(text[start..<index]) }
        return words
    }
}

/// Which part of an enormous block to draw. The preview lays a block out whole, so one with thousands
/// of table rows or a megabyte in one paragraph would hold up the window.
enum MarkdownExcerpt {
    static let maximumCharacters = 20_000
    static let maximumCells = 2_000
    static let maximumColumns = 40

    /// The characters to draw, starting near `focus`, the first change.
    static func characters(count: Int, focus: Int?, limit: Int = maximumCharacters) -> Range<Int> {
        guard count > limit else { return 0..<count }
        let start = min(max(0, (focus ?? 0) - min(200, limit / 4)), count - limit)
        return start..<(start + limit)
    }

    /// The characters to draw in each cell of a table with this many cells drawn.
    static func cellCharacters(cells: Int) -> Int { max(200, min(5_000, 200_000 / max(1, cells))) }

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

    /// The length of the text's longest word, up to a length worth keeping whole.
    static func longestWord(_ text: MarkdownText) -> Int {
        var longest = 0, length = 0
        for character in text.spans.lazy.flatMap(\.text).prefix(maximumCharacters) {
            length = character.isWhitespace || WordDiff.isWrittenWithoutSpaces(character) ? 0 : length + 1
            longest = max(longest, length)
            if longest >= 16 { break }
        }
        return longest
    }

    /// Column widths for a table given `available` width: each as wide as it wants when they all fit,
    /// else the wide ones share what the narrow ones leave. None goes below its `minimum`, the width of
    /// its longest word, unless even those don't fit.
    static func columnWidths(ideal: [Double], minimum: [Double], available: Double) -> [Double] {
        guard ideal.reduce(0, +) > available, !ideal.isEmpty else { return ideal }
        let minimum = zip(ideal, minimum).map { min($0, $1) }
        let least = minimum.reduce(0, +)
        // Then the longest words break before the shorter ones do.
        guard least < available, available > 0 else {
            guard available > 0 else { return ideal.map { _ in 0 } }
            return columnWidths(ideal: minimum, minimum: minimum.map { _ in 0 }, available: available)
        }
        // The widest a column can be for all of them to fit.
        var low = 0.0, high = max(0, available)
        func widths(_ widest: Double) -> [Double] { zip(ideal, minimum).map { max($1, min($0, widest)) } }
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if widths(middle).reduce(0, +) > available { high = middle } else { low = middle }
        }
        return widths(low)
    }
}
