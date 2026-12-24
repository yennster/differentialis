import Foundation

enum WhitespacePolicy: String, CaseIterable, Hashable {
    case significant
    case trimEdges
    case ignoreAll

    var label: String {
        switch self {
        case .significant: return "Compare Exactly"
        case .trimEdges: return "Ignore Edge Whitespace"
        case .ignoreAll: return "Ignore All Whitespace"
        }
    }

    fileprivate func comparisonKey(for line: String) -> String {
        switch self {
        case .significant:
            return line
        case .trimEdges:
            return line.trimmingCharacters(in: .whitespaces)
        case .ignoreAll:
            return String(line.filter { !$0.isWhitespace })
        }
    }
}

/// How lines are matched against each other: which differences count as changes. Ignored
/// differences change only the comparison keys and row classification; every line is still shown
/// with its original text, so nothing is hidden silently.
struct LineMatchOptions: Hashable, Sendable {
    var whitespace: WhitespacePolicy = .significant
    /// Lines that differ only in letter case match. Matched lines keep both spellings and are
    /// marked `isIgnored` when their text differs, so views can dim them.
    var ignoreCase = false
    /// Lines that are empty or whitespace-only never count as insertions or deletions. They still
    /// appear, as ignored rows, so the line numbers on each side stay continuous.
    var ignoreBlankLines = false
    /// Text filters (Settings ▸ Text Filters): text they match is left out of each line's key and
    /// of a changed line's highlights. A non-blank line the filters leave blank (a comment-only
    /// line) is treated like an ignored blank line, whatever `ignoreBlankLines` says.
    var filters: TextFilterSet = .empty

    static let exact = LineMatchOptions()

    var isExact: Bool { self == .exact }

    /// The active relaxations as a lowercase phrase, e.g. "ignoring case and blank lines".
    var ignoredSummary: String? {
        var parts: [String] = []
        switch whitespace {
        case .significant: break
        case .trimEdges: parts.append("edge whitespace")
        case .ignoreAll: parts.append("all whitespace")
        }
        if ignoreCase { parts.append("case") }
        if ignoreBlankLines { parts.append("blank lines") }
        switch filters.names.count {
        case 0: break
        case 1, 2: parts.append(contentsOf: filters.names)
        case let count: parts.append("\(count) text filters")
        }
        guard !parts.isEmpty else { return nil }
        let list = parts.count == 1 ? parts[0]
            : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        return "ignoring " + list
    }

    func comparisonKey(for line: String) -> String {
        key(forFiltered: filters.filtered(line) ?? line)
    }

    /// The key of a line the filters have already been applied to.
    fileprivate func key(forFiltered line: String) -> String {
        let key = whitespace.comparisonKey(for: line)
        // Case folding, not just lowercasing: "STRASSE" matches "straße", "ΟΔΟΣ" matches "οδος".
        return ignoreCase ? key.folding(options: .caseInsensitive, locale: nil) : key
    }

    static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    /// Whether `line` takes no part in the alignment: a blank line with blank lines ignored, or a
    /// line the filters leave blank. Such lines are woven back in as dimmed, unchanged rows.
    func ignoresLine(_ line: String) -> Bool {
        ignoresLine(line, filtered: filters.filtered(line))
    }

    /// `ignoresLine` for a line whose `filters.filtered` result is already known.
    fileprivate func ignoresLine(_ line: String, filtered: String?) -> Bool {
        if Self.isBlank(line) { return ignoreBlankLines }
        return filtered.map(Self.isBlank) ?? false
    }

    /// Whether some lines may be left out of the alignment at all.
    fileprivate var skipsLines: Bool { ignoreBlankLines || !filters.isEmpty }
}

enum LineDiff {
    /// Number of unchanged context lines kept around each change before collapsing.
    static let context = 3
    /// Collapse a run of equal lines only when it is longer than this.
    static let collapseThreshold = context * 2 + 1

    /// The lines of `text`, without their LF, CRLF or CR endings. The final newline every
    /// well-formed text file ends with doesn't start another line, so the diff has no phantom blank
    /// row at the end of the file. An empty input is one empty line.
    ///
    /// Reads bytes, as `TwoWayMerge.lineSpans` and `LineEnding.endings` do, so all three find the
    /// same lines: matching strings can miss a line break followed by a combining mark.
    static func split(_ text: String) -> [String] {
        var text = text
        text.makeContiguousUTF8()
        let bytes = text.utf8
        var lines: [String] = []
        var start = bytes.startIndex
        var index = start
        while index < bytes.endIndex {
            let byte = bytes[index]
            var next = bytes.index(after: index)
            if byte == 0x0A || byte == 0x0D {
                lines.append(String(text[start..<index]))
                if byte == 0x0D, next < bytes.endIndex, bytes[next] == 0x0A { next = bytes.index(after: next) }
                start = next
            }
            index = next
        }
        if start < bytes.endIndex || lines.isEmpty { lines.append(String(text[start...])) }
        return lines
    }

    /// Build aligned side-by-side rows from two texts.
    static func rows(_ aText: String, _ bText: String,
                     whitespace: WhitespacePolicy = .significant) -> [DiffRow] {
        rows(aText, bText, options: LineMatchOptions(whitespace: whitespace))
    }

    /// Build aligned side-by-side rows from two texts, matching lines as `options` describes.
    /// Set `leftAbsent` / `rightAbsent` when a side represents a missing file (`.empty`) so it
    /// yields no lines instead of a phantom blank line 1. A 0-byte file opposite an absent side
    /// (an empty file added or deleted) yields no lines either; elsewhere `""` stays one empty
    /// line, which pasted-text editing relies on.
    static func rows(_ aText: String, _ bText: String, options: LineMatchOptions,
                     leftAbsent: Bool = false, rightAbsent: Bool = false) -> [DiffRow] {
        let a = leftAbsent || (rightAbsent && aText.isEmpty) ? [] : split(aText)
        let b = rightAbsent || (leftAbsent && bText.isEmpty) ? [] : split(bText)
        // Skipped lines (blank ones when ignored, or ones the filters leave blank) take no part in
        // the alignment at all: Myers runs on the remaining lines only, so they can never pull
        // content out of alignment. They are woven back in afterwards (see `flushPending`).
        // Each line with the filters applied, run once per line (nil where nothing matched).
        let aFiltered = options.filters.isEmpty ? [] : a.map { options.filters.filtered($0) }
        let bFiltered = options.filters.isEmpty ? [] : b.map { options.filters.filtered($0) }
        func filtered(_ lines: [String], _ filtered: [String?], _ index: Int) -> String {
            filtered.isEmpty ? lines[index] : filtered[index] ?? lines[index]
        }
        // Skipped: blank with blank lines ignored, or left blank by the filters.
        func skipped(_ lines: [String], _ filtered: [String?], _ index: Int) -> Bool {
            options.ignoresLine(lines[index], filtered: filtered.isEmpty ? nil : filtered[index])
        }
        let aSkipped = options.skipsLines ? a.indices.map { skipped(a, aFiltered, $0) } : []
        let bSkipped = options.skipsLines ? b.indices.map { skipped(b, bFiltered, $0) } : []
        let aLines = options.skipsLines ? a.indices.filter { !aSkipped[$0] } : Array(a.indices)
        let bLines = options.skipsLines ? b.indices.filter { !bSkipped[$0] } : Array(b.indices)
        // Keys compare by bytes, so canonically equivalent but differently encoded lines (NFC vs
        // NFD) are a change, as they are to git and to Copy as Patch.
        let matched = myersDiff(aLines.map { ExactText(options.key(forFiltered: filtered(a, aFiltered, $0))) },
                              bLines.map { ExactText(options.key(forFiltered: filtered(b, bFiltered, $0))) })
        // Line blocks up with the code's structure, comparing the lines as they are shown: a block
        // only slides past exact copies, so relaxed matching keeps its best pairs.
        let edits = ChangeSlider.slide(matched, aLines.map { ExactText(a[$0]) }, bLines.map { ExactText(b[$0]) },
                                       gapAbove: { inA, index in
                                           let lines = inA ? aLines : bLines
                                           return index < lines.count
                                               && lines[index] > (index > 0 ? lines[index - 1] + 1 : 0)
                                       },
                                       text: { $0.text[...] })

        var rows: [DiffRow] = []
        var pendingDeletes: [(Int, String)] = []
        var pendingInserts: [(Int, String)] = []

        // With case ignored, compare characters case-insensitively too, so an edit that also
        // changes case only highlights the real change. Lowercasing can change the character
        // count (rarely), which would misalign the ranges; fall back to the exact diff then.
        // Text the filters match is never highlighted: only the rest of the line changed.
        func characterDiff(_ left: String, _ right: String) -> CharDiffResult {
            var result = caseAwareCharacterDiff(left, right)
            if !options.filters.isEmpty {
                result.left = TextFilterSet.subtracting(options.filters.characterRanges(in: left), from: result.left)
                result.right = TextFilterSet.subtracting(options.filters.characterRanges(in: right), from: result.right)
            }
            return result
        }
        func caseAwareCharacterDiff(_ left: String, _ right: String) -> CharDiffResult {
            guard options.ignoreCase else { return charDiff(left, right) }
            let lowerLeft = left.lowercased(), lowerRight = right.lowercased()
            guard lowerLeft.count == left.count, lowerRight.count == right.count else {
                return charDiff(left, right)
            }
            return charDiff(lowerLeft, lowerRight)
        }

        /// An unchanged row. It is marked ignored when the two sides' text differs (a match
        /// only under the options) or when only one side has the line (an ignored blank line).
        func equalRow(left: (Int, String)?, right: (Int, String)?) -> DiffRow {
            DiffRow(kind: .equal, leftNumber: left.map { $0.0 + 1 }, rightNumber: right.map { $0.0 + 1 },
                    leftText: left?.1, rightText: right?.1,
                    isIgnored: left == nil || right == nil
                        || !(left!.1.hasSameBytes(as: right!.1)))
        }

        func appendChangeRows() {
            let count = max(pendingDeletes.count, pendingInserts.count)
            for i in 0..<count {
                let del = i < pendingDeletes.count ? pendingDeletes[i] : nil
                let ins = i < pendingInserts.count ? pendingInserts[i] : nil
                switch (del, ins) {
                case let (d?, n?):
                    // One char diff yields both the similarity gate and the highlight ranges.
                    let cd = characterDiff(d.1, n.1)
                    // Filtered text doesn't count toward how alike the lines are either: a line
                    // that is mostly a UUID plus a small edit is still a modification.
                    let leftFiltered = aFiltered.isEmpty ? nil : aFiltered[d.0]
                    let rightFiltered = bFiltered.isEmpty ? nil : bFiltered[n.0]
                    let similarity = leftFiltered == nil && rightFiltered == nil ? cd.similarity
                        : caseAwareCharacterDiff(leftFiltered ?? d.1, rightFiltered ?? n.1).similarity
                    // A case-only edit has a zero case-sensitive LCS score but is still an obvious
                    // line modification rather than an unrelated delete/insert pair.
                    let similar = similarity > 0.25 || d.1.caseInsensitiveCompare(n.1) == .orderedSame
                    if similar {
                        rows.append(DiffRow(kind: .modified,
                                            leftNumber: d.0 + 1, rightNumber: n.0 + 1,
                                            leftText: d.1, rightText: n.1,
                                            leftHighlights: cd.left,
                                            rightHighlights: cd.right))
                    } else {
                        // Unrelated lines only happen to be adjacent in the edit script. Keeping
                        // them as separate rows avoids presenting a semantic replacement where
                        // there is no useful correspondence between the two sides.
                        rows.append(DiffRow(kind: .deleted,
                                            leftNumber: d.0 + 1, rightNumber: nil,
                                            leftText: d.1, rightText: nil))
                        rows.append(DiffRow(kind: .inserted,
                                            leftNumber: nil, rightNumber: n.0 + 1,
                                            leftText: nil, rightText: n.1))
                    }
                case let (d?, nil):
                    rows.append(DiffRow(kind: .deleted,
                                        leftNumber: d.0 + 1, rightNumber: nil,
                                        leftText: d.1, rightText: nil))
                case let (nil, n?):
                    rows.append(DiffRow(kind: .inserted,
                                        leftNumber: nil, rightNumber: n.0 + 1,
                                        leftText: nil, rightText: n.1))
                case (nil, nil):
                    break
                }
            }
            pendingDeletes.removeAll(keepingCapacity: true)
            pendingInserts.removeAll(keepingCapacity: true)
        }

        func flushPending() {
            guard options.skipsLines else {
                appendChangeRows()
                return
            }
            // Skipped lines (blank, or left blank by the filters) leave the change run and become
            // unchanged rows. The remaining lines pair up as usual; each skipped row is then placed
            // before the first change row that comes after it on its side, so line numbers stay in
            // order in both columns. Skipped lines due on both sides at once share a row; leftovers
            // get a dimmed one-sided row.
            let blankDeletes = pendingDeletes.filter { aSkipped[$0.0] }
            let blankInserts = pendingInserts.filter { bSkipped[$0.0] }
            guard !blankDeletes.isEmpty || !blankInserts.isEmpty else {
                appendChangeRows()
                return
            }
            pendingDeletes.removeAll { aSkipped[$0.0] }
            pendingInserts.removeAll { bSkipped[$0.0] }
            let start = rows.count
            appendChangeRows()
            let changeRows = Array(rows[start...])
            rows.removeSubrange(start...)

            var nextDelete = 0, nextInsert = 0
            func emitBlanks(beforeLeft left: Int?, beforeRight right: Int?) {
                while true {
                    let leftDue = nextDelete < blankDeletes.count
                        && left.map({ blankDeletes[nextDelete].0 < $0 - 1 }) ?? false
                    let rightDue = nextInsert < blankInserts.count
                        && right.map({ blankInserts[nextInsert].0 < $0 - 1 }) ?? false
                    guard leftDue || rightDue else { return }
                    rows.append(equalRow(left: leftDue ? blankDeletes[nextDelete] : nil,
                                         right: rightDue ? blankInserts[nextInsert] : nil))
                    if leftDue { nextDelete += 1 }
                    if rightDue { nextInsert += 1 }
                }
            }
            for row in changeRows {
                emitBlanks(beforeLeft: row.leftNumber, beforeRight: row.rightNumber)
                rows.append(row)
            }
            emitBlanks(beforeLeft: .max, beforeRight: .max)
        }

        // Lines skipped by the alignment (blank lines, when ignored) join the pending run once
        // the edit script passes them, keeping each pending list in line order.
        var nextA = 0, nextB = 0
        func catchUp(a upToA: Int, b upToB: Int) {
            while nextA < upToA { pendingDeletes.append((nextA, a[nextA])); nextA += 1 }
            while nextB < upToB { pendingInserts.append((nextB, b[nextB])); nextB += 1 }
        }

        for edit in edits {
            switch edit {
            case let .equal(fi, fj):
                let i = aLines[fi], j = bLines[fj]
                catchUp(a: i, b: j)
                flushPending()
                rows.append(equalRow(left: (i, a[i]), right: (j, b[j])))
                nextA = i + 1
                nextB = j + 1
            case let .delete(fi):
                let i = aLines[fi]
                catchUp(a: i, b: nextB)
                pendingDeletes.append((i, a[i]))
                nextA = i + 1
            case let .insert(fj):
                let j = bLines[fj]
                catchUp(a: nextA, b: j)
                pendingInserts.append((j, b[j]))
                nextB = j + 1
            }
        }
        catchUp(a: a.count, b: b.count)
        flushPending()
        return rows
    }

    static func stats(for rows: [DiffRow]) -> DiffStats {
        var insertions = 0, deletions = 0, modifications = 0
        for row in rows {
            switch row.kind {
            case .inserted: insertions += 1
            case .deleted: deletions += 1
            case .modified: modifications += 1
            case .equal: break
            }
        }
        return DiffStats(insertions: insertions, deletions: deletions, modifications: modifications)
    }

    /// Build a full diff document with collapsible gaps and statistics.
    static func document(_ aText: String, _ bText: String,
                         whitespace: WhitespacePolicy = .significant) -> DiffDocument {
        document(aText, bText, options: LineMatchOptions(whitespace: whitespace))
    }

    /// Build a full diff document, matching lines as `options` describes. With `detectMoves`,
    /// deleted and inserted lines that are really one moved block are annotated (`MovedLines`).
    static func document(_ aText: String, _ bText: String, options: LineMatchOptions,
                         leftAbsent: Bool = false, rightAbsent: Bool = false,
                         detectMoves: Bool = false) -> DiffDocument {
        var rows = rows(aText, bText, options: options,
                        leftAbsent: leftAbsent, rightAbsent: rightAbsent)
        if detectMoves { rows = MovedLines.annotate(rows, options: options) }
        let stats = stats(for: rows)

        // Group into sections, collapsing long equal runs.
        var sections: [DiffDocument.Section] = []
        var buffer: [DiffRow] = []
        var equalRun: [DiffRow] = []

        // A run at the start of the document needs no context above its gap and a run at the end
        // none below it: there is no change on that side for the context to frame.
        func flushEqualRun(atDocumentEnd: Bool) {
            guard !equalRun.isEmpty else { return }
            if equalRun.count > collapseThreshold {
                let atDocumentStart = sections.isEmpty && buffer.isEmpty
                let leading = atDocumentStart ? 0 : context
                let trailing = atDocumentEnd ? 0 : context
                let head = Array(equalRun.prefix(leading))
                let tail = Array(equalRun.suffix(trailing))
                let hidden = Array(equalRun.dropFirst(leading).dropLast(trailing))
                buffer.append(contentsOf: head)
                if !buffer.isEmpty { sections.append(.rows(buffer)); buffer = [] }
                sections.append(.gap(id: UUID(), hiddenCount: hidden.count, rows: hidden))
                buffer.append(contentsOf: tail)
            } else {
                buffer.append(contentsOf: equalRun)
            }
            equalRun.removeAll(keepingCapacity: true)
        }

        for row in rows {
            if row.kind == .equal {
                equalRun.append(row)
            } else {
                flushEqualRun(atDocumentEnd: false)
                buffer.append(row)
            }
        }
        flushEqualRun(atDocumentEnd: true)
        if !buffer.isEmpty { sections.append(.rows(buffer)) }

        return DiffDocument(sections: sections, stats: stats, allRows: rows)
    }
}
