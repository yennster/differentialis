import Foundation

/// How the preview marks changes. Chosen in Settings and from the preview's own header.
enum MarkdownPreviewStyle: String, CaseIterable, Sendable {
    /// The text diff's tints, change bars, and word highlights.
    case tinted
    /// Struck-through and underlined words, with a bar beside each changed block.
    case tracked
    /// An outline and a label around each changed block.
    case cards

    static let storageKey = "markdownPreviewStyle"

    var label: String {
        switch self {
        case .tinted: "Tinted Blocks"
        case .tracked: "Tracked Changes"
        case .cards: "Labeled Cards"
        }
    }
}

/// How the preview draws what isn't plain text: code, alerts, components, and notebook cells. Chosen in
/// Settings and from the preview's own header.
enum MarkdownPreviewLayout: String, CaseIterable, Sendable {
    /// As the document would look once published.
    case page
    /// Each in a card under a title.
    case cards
    /// Each beside an icon in the margin.
    case icons

    static let storageKey = "markdownPreviewLayout"

    var label: String {
        switch self {
        case .page: "Finished Page"
        case .cards: "Title Cards"
        case .icons: "Margin Icons"
        }
    }
}

/// Two versions of a block as one, holding both the removed and the added text.
struct MarkdownWoven: Sendable {
    var block: MarkdownBlock
    var removed = MarkdownMarks()
    var added = MarkdownMarks()

    init?(_ a: MarkdownBlock, _ b: MarkdownBlock, _ marks: (left: MarkdownMarks, right: MarkdownMarks)) {
        guard Self.shape(a) == Self.shape(b), !marks.left.language else { return nil }
        block = b
        added.marker = marks.right.marker
        switch (a.content, b.content) {
        case (.heading(let oldLevel, let old), .heading(let level, let new)):
            guard oldLevel == level else { return nil }
            guard let woven = Self.weave(old, new, marks.left.text, marks.right.text) else { return nil }
            block.content = .heading(level: level, woven.text)
            (removed.text, added.text) = (woven.removed, woven.added)
        case (.paragraph(let old), .paragraph(let new)):
            guard let woven = Self.weave(old, new, marks.left.text, marks.right.text) else { return nil }
            block.content = .paragraph(woven.text)
            (removed.text, added.text) = (woven.removed, woven.added)
        // Two drawings don't combine into one.
        case (.code, .code) where a.content.drawing != nil || b.content.drawing != nil: return nil
        case (.code(_, let old), .code(let language, let new)):
            let woven = Self.weaveLines(old, new)
            block.content = .code(language: language, woven.text)
            (removed.text, added.text) = (woven.removed, woven.added)
        case (.html(let old), .html(let new)):
            let woven = Self.weaveLines(old, new)
            block.content = .html(woven.text)
            (removed.text, added.text) = (woven.removed, woven.added)
        case (.table(let old), .table(let new)):
            weaveTables(old, new, marks)
        case (.rule, .rule): break
        default: return nil
        }
        added.focus = (removed.text + added.text).map(\.lowerBound).min()
    }

    /// What is around a block, apart from numbers and whether a checkbox is ticked. A change here can't
    /// be drawn in one version.
    private static func shape(_ block: MarkdownBlock) -> [String] {
        block.containers.map { container in
            let item: MarkdownBlock.Item
            switch container {
            case .quote: return "quote"
            case .component: return "component"
            case .cell: return "cell"
            case .note(_, let isStart): return "note \(isStart)"
            case .alert(let alert, let isStart): return "\(alert.rawValue) \(isStart)"
            case .item(let inner): item = inner
            }
            return "\(item.number == nil) \(item.isStart) \(item.isChecked == nil)"
        }
    }

    // MARK: - Text

    /// Both texts as one: the characters neither side marks appear once, in `b`'s style. Nil when those
    /// aren't the same characters on both sides (lines too long to compare word by word).
    static func weave(_ a: MarkdownText, _ b: MarkdownText, _ left: [Range<Int>], _ right: [Range<Int>])
        -> (text: MarkdownText, removed: [Range<Int>], added: [Range<Int>])? {
        let old = characters(a), new = characters(b)
        let isRemoved = flags(old.count, left), isAdded = flags(new.count, right)
        var result: [(character: Character, span: MarkdownSpan)] = []
        var removed: [Range<Int>] = [], added: [Range<Int>] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let start = result.count
            // A space between the old and new word, unless only part of a word changed.
            let insideWord = result.last.map { $0.character.isLetter || $0.character.isNumber } ?? false
            while i < old.count, isRemoved[i] { result.append(old[i]); i += 1 }
            let middle = result.count
            if middle > start { removed.append(start..<middle) }
            if middle > start, !insideWord, j < new.count, isAdded[j],
               !new[j].character.isWhitespace, result.last?.character.isWhitespace == false {
                result.append((" ", MarkdownSpan(text: " ")))
            }
            let next = result.count
            while j < new.count, isAdded[j] { result.append(new[j]); j += 1 }
            if result.count > next { added.append(next..<result.count) }
            while i < old.count || j < new.count {
                if i < old.count, isRemoved[i] { break }
                if j < new.count, isAdded[j] { break }
                guard i < old.count, j < new.count,
                      ExactCharacter(character: old[i].character) == ExactCharacter(character: new[j].character)
                else { return nil }
                result.append(new[j])
                i += 1
                j += 1
            }
        }
        return (text(result), removed, added)
    }

    private static func characters(_ text: MarkdownText) -> [(character: Character, span: MarkdownSpan)] {
        text.spans.flatMap { span in
            var look = span
            look.text = ""
            return span.text.map { ($0, look) }
        }
    }

    private static func flags(_ count: Int, _ ranges: [Range<Int>]) -> [Bool] {
        var flags = Array(repeating: false, count: count)
        for range in ranges { for index in range where index < count { flags[index] = true } }
        return flags
    }

    private static func text(_ characters: [(character: Character, span: MarkdownSpan)]) -> MarkdownText {
        var spans: [MarkdownSpan] = []
        for (character, look) in characters {
            if let last = spans.last, last.looksLike(look) {
                spans[spans.count - 1].text.append(character)
            } else {
                var span = look
                span.text = String(character)
                spans.append(span)
            }
        }
        return MarkdownText(spans)
    }

    // MARK: - Code

    private static func weaveLines(_ a: String, _ b: String) -> (text: String, removed: [Range<Int>], added: [Range<Int>]) {
        var lines: [String] = []
        var removed: [Range<Int>] = [], added: [Range<Int>] = []
        var offset = 0
        func add(_ line: String?, _ marks: inout [Range<Int>], marked: Bool) {
            guard let line else { return }
            if marked, !line.isEmpty { marks.append(offset..<(offset + line.count)) }
            lines.append(line)
            offset += line.count + 1
        }
        for row in LineDiff.rows(a, b) {
            if row.kind == .equal {
                add(row.rightText, &added, marked: false)
            } else {
                add(row.leftText, &removed, marked: true)
                add(row.rightText, &added, marked: true)
            }
        }
        return (lines.joined(separator: "\n"), removed, added)
    }

    // MARK: - Tables

    private mutating func weaveTables(_ a: MarkdownTable, _ b: MarkdownTable,
                                      _ marks: (left: MarkdownMarks, right: MarkdownMarks)) {
        let alignment = MarkdownDiff.align(a, b)
        var rows: [[MarkdownText]] = []
        for (index, row) in alignment.rows.enumerated() {
            if row.new == nil { removed.rows.insert(index) }
            if row.old == nil { added.rows.insert(index) }
            var cells: [MarkdownText] = []
            for (position, column) in alignment.columns.enumerated() {
                let old = row.old.flatMap { i in column.old.map { MarkdownMarks.Cell(row: i, column: $0) } }
                let new = row.new.flatMap { j in column.new.map { MarkdownMarks.Cell(row: j, column: $0) } }
                let place = MarkdownMarks.Cell(row: index, column: position)
                if column.new == nil, row.new != nil { removed.wholeCells.insert(place) }
                if column.old == nil, row.old != nil { added.wholeCells.insert(place) }
                let oldText = old.map { a.rows[$0.row][$0.column] }, newText = new.map { b.rows[$0.row][$0.column] }
                guard let old, let new, let oldText, let newText else {
                    cells.append(newText ?? oldText ?? MarkdownText())
                    continue
                }
                let woven = Self.weave(oldText, newText, marks.left.cells[old] ?? [], marks.right.cells[new] ?? [])
                    ?? Self.weave(oldText, newText, [0..<oldText.count], [0..<newText.count])
                cells.append(woven?.text ?? newText)
                if let woven, !woven.removed.isEmpty { removed.cells[place] = woven.removed }
                if let woven, !woven.added.isEmpty { added.cells[place] = woven.added }
                if let woven { added.cellFocus[place] = (woven.removed + woven.added).map(\.lowerBound).min() }
            }
            rows.append(cells)
        }
        let alignments = alignment.columns.map { column in
            column.new.map { b.alignments[$0] } ?? column.old.map { a.alignments[$0] } ?? .left
        }
        block.content = .table(MarkdownTable(alignments: alignments, rows: rows))
    }
}
