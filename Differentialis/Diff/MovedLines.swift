import Foundation

extension DiffRow {
    /// Where a deleted or inserted line went: it belongs to a block of lines that moved rather
    /// than being removed in one place and written anew in another. Views tint the line and its
    /// character highlights show only what changed against `counterpart`.
    struct Move: Hashable, Sendable {
        /// Which moved block, numbered from 0 in A's line order. Both ends share the number.
        var block: Int
        /// The paired line on the other side (B's for a deleted row, A's for an inserted one).
        var counterpart: Int
        /// The whole block's line span on the other side, for the "moved to / from" label.
        var otherLines: ClosedRange<Int>
        /// The first moved row of its block on this side, which carries the label.
        var startsBlock: Bool
    }
}

/// Finds code that moved: a run of deleted lines that reappears, perhaps edited, as a run of
/// inserted lines in another change. A pass over `LineDiff.rows` output that annotates rows
/// (`DiffRow.move` and the character highlights of the paired lines). Rows keep their order and
/// line numbers, and deleted and inserted rows keep their kind. A `.modified` row whose line moved
/// away (or arrived from elsewhere) is split into the deletion and insertion it really is, since
/// its two sides were only paired for being alike: moving `greet` down and writing `greetAll` in
/// its place is a move plus a new line, not an edit of `greet`.
///
/// Lines match by their comparison key with edge whitespace ignored, so a re-indented block still
/// counts as moved; a pair whose text differs then gets character highlights against its partner,
/// as a modified row would. A block must have at least `minimumLines` non-blank paired lines, at
/// least half of them (and two or more) unchanged, and `minimumAlphanumerics` letters and digits
/// among its unchanged lines, so runs of braces or `end` don't count as a move. Both ends must be
/// in different changes (runs of change rows): lines rewritten in place are edits, not moves.
enum MovedLines {
    /// The `UserDefaults` key of Highlight Moved Lines (default on).
    static let storageKey = "textDetectMoves"
    static let minimumLines = 3
    static let minimumAlphanumerics = 20
    /// Two changed lines pair inside a moved block when they are at least this alike.
    static let pairSimilarity = 0.5
    /// Unpaired lines allowed between two paired ones before a block splits (per side).
    static let maximumGap = 2
    /// How many of the following inserted lines a changed line is compared with, looking for its
    /// edited partner. A partner further away would split the move anyway (`maximumGap`).
    static let pairingWindow = maximumGap + 3
    /// Past this many changed lines the pass is skipped: it is a convenience, and such diffs are
    /// mostly wholesale rewrites anyway.
    static let maximumLines = 20_000
    /// The most line-diff work, in (lines on both sides)² summed over the block pairs compared,
    /// one call spends. Myers costs up to that per pair; past the budget the rest stay unmatched.
    static let workBudget = 40_000_000
    /// Search rounds at most (see `annotate`).
    static let maximumRounds = 4

    private enum Side { case left, right }

    /// One changed line taking part in the search.
    private struct Line {
        var row: Int
        var number: Int
        var text: String
        /// The match key (edge whitespace ignored); empty for a blank line.
        var key: String
        /// Which run of change rows the line is in.
        var run: Int
        var isBlank: Bool { key.isEmpty }
    }

    /// A paired line inside a candidate move: indices into the two blocks.
    private struct Pair {
        var left: Int
        var right: Int
        var exact: Bool
    }

    private struct Candidate {
        var leftBlock: Int
        var rightBlock: Int
        var pairs: [Pair]
        var score: Int
        var exact: Int
    }

    private struct Annotation {
        var move: DiffRow.Move
        var highlights: [Range<Int>]
    }

    /// `rows` with moved lines annotated. Rows are returned unchanged when nothing moved, and
    /// when the task running the pass is cancelled (a detached task isn't cancelled with the
    /// task that awaits it, so the work bounds are what keep the pass short).
    static func annotate(_ rows: [DiffRow], options: LineMatchOptions = .exact) -> [DiffRow] {
        var keyOptions = options
        if keyOptions.whitespace == .significant { keyOptions.whitespace = .trimEdges }
        // Each round finds the best moves among the lines still free. A pair of blocks only
        // yields moves in the same order on both sides, so blocks that swapped places as they
        // moved are found one per round, the lines taken earlier splitting the blocks.
        var usedLeft = Set<Int>(), usedRight = Set<Int>()
        var work = 0
        var moves: [(left: [Line], right: [Line], pairs: [Pair])] = []
        for _ in 0..<maximumRounds {
            let (leftBlocks, rightBlocks) = blocks(in: rows, keyOptions: keyOptions,
                                                   usedLeft: usedLeft, usedRight: usedRight)
            let total = leftBlocks.reduce(0) { $0 + $1.count } + rightBlocks.reduce(0) { $0 + $1.count }
            guard !leftBlocks.isEmpty, !rightBlocks.isEmpty, total <= maximumLines else { break }
            let found = round(leftBlocks, rightBlocks, usedLeft: &usedLeft, usedRight: &usedRight, work: &work)
            if Task.isCancelled { return rows }
            guard !found.isEmpty else { break }
            moves += found.map { (leftBlocks[$0.leftBlock], rightBlocks[$0.rightBlock], $0.pairs) }
        }
        guard !moves.isEmpty else { return rows }
        moves.sort { $0.left[$0.pairs[0].left].number < $1.left[$1.pairs[0].left].number }

        var leftAnnotations: [Int: Annotation] = [:], rightAnnotations: [Int: Annotation] = [:]
        for (blockNumber, move) in moves.enumerated() {
            let left = move.left, right = move.right
            let leftSpan = left[move.pairs.first!.left].number...left[move.pairs.last!.left].number
            let rightSpan = right[move.pairs.first!.right].number...right[move.pairs.last!.right].number
            for (offset, pair) in move.pairs.enumerated() {
                let a = left[pair.left], b = right[pair.right]
                let highlights = highlights(a.text, b.text, options: options)
                leftAnnotations[a.row] = Annotation(
                    move: DiffRow.Move(block: blockNumber, counterpart: b.number, otherLines: rightSpan,
                                       startsBlock: offset == 0),
                    highlights: highlights.left)
                rightAnnotations[b.row] = Annotation(
                    move: DiffRow.Move(block: blockNumber, counterpart: a.number, otherLines: leftSpan,
                                       startsBlock: offset == 0),
                    highlights: highlights.right)
            }
        }

        var result: [DiffRow] = []
        result.reserveCapacity(rows.count + leftAnnotations.count)
        // Consecutive split rows give all their deletions, then all their insertions, as a run of
        // changes reads (not −,+,−,+).
        var splitDeletions: [DiffRow] = [], splitInsertions: [DiffRow] = []
        func flushSplits() {
            result += splitDeletions
            result += splitInsertions
            splitDeletions.removeAll()
            splitInsertions.removeAll()
        }
        for (index, row) in rows.enumerated() {
            let left = leftAnnotations[index], right = rightAnnotations[index]
            if row.kind != .modified || (left == nil && right == nil) { flushSplits() }
            switch row.kind {
            case .deleted where left != nil:
                var row = row
                row.move = left!.move
                row.leftHighlights = left!.highlights
                result.append(row)
            case .inserted where right != nil:
                var row = row
                row.move = right!.move
                row.rightHighlights = right!.highlights
                result.append(row)
            case .modified where left != nil || right != nil:
                // Its sides were paired for being alike, but one of them moved: a deletion and an
                // insertion, in the order `LineDiff` gives an unrelated pair.
                splitDeletions.append(DiffRow(kind: .deleted, leftNumber: row.leftNumber, rightNumber: nil,
                                              leftText: row.leftText, rightText: nil,
                                              leftHighlights: left?.highlights ?? [], move: left?.move))
                splitInsertions.append(DiffRow(kind: .inserted, leftNumber: nil, rightNumber: row.rightNumber,
                                               leftText: nil, rightText: row.rightText,
                                               rightHighlights: right?.highlights ?? [], move: right?.move))
            default:
                result.append(row)
            }
        }
        flushSplits()
        return result
    }

    /// One round of the search: the best non-overlapping moves between these blocks, best first.
    /// Each accepted move claims its span on both sides, gaps included, so two moves never
    /// interleave on one side.
    private static func round(_ leftBlocks: [[Line]], _ rightBlocks: [[Line]],
                              usedLeft: inout Set<Int>, usedRight: inout Set<Int>,
                              work: inout Int) -> [Candidate] {
        // Which inserted blocks share a non-blank key with each deleted block: only those pairs
        // are worth diffing. `ExactText` keys, so NFC and NFD spellings stay different.
        var rightBlocksByKey: [ExactText: Set<Int>] = [:]
        for (index, block) in rightBlocks.enumerated() {
            for line in block where !line.isBlank {
                rightBlocksByKey[ExactText(line.key), default: []].insert(index)
            }
        }
        var candidates: [Candidate] = []
        search: for (leftIndex, leftBlock) in leftBlocks.enumerated() {
            // Where each key sits in this block, in line order.
            var leftLinesByKey: [ExactText: [Int]] = [:]
            for (index, line) in leftBlock.enumerated() where !line.isBlank {
                leftLinesByKey[ExactText(line.key), default: []].append(index)
            }
            var shared: [Int: Int] = [:]
            for key in leftLinesByKey.keys {
                for rightIndex in rightBlocksByKey[key] ?? [] { shared[rightIndex, default: 0] += 1 }
            }
            for (rightIndex, count) in shared.sorted(by: { $0.key < $1.key }) where count >= 2 {
                let rightBlock = rightBlocks[rightIndex]
                // Both ends in one change are lines rewritten in place, not moved.
                guard leftBlock[0].run != rightBlock[0].run else { continue }
                // Only the stretch of each block between its first and last shared line (and a
                // few lines either side, for edited lines at a move's ends) can hold the move.
                let (leftSlice, rightSlice) = slices(leftBlock, leftLinesByKey, rightBlock)
                let cost = (leftSlice.count + rightSlice.count) * (leftSlice.count + rightSlice.count)
                guard work + cost <= workBudget, !Task.isCancelled else { break search }
                work += cost
                candidates += segments(leftBlock, leftSlice, rightBlock, rightSlice,
                                       leftBlock: leftIndex, rightBlock: rightIndex)
            }
        }

        func start(_ candidate: Candidate) -> (Int, Int) {
            (leftBlocks[candidate.leftBlock][candidate.pairs[0].left].number,
             rightBlocks[candidate.rightBlock][candidate.pairs[0].right].number)
        }
        candidates.sort {
            ($0.score, $0.exact) != ($1.score, $1.exact) ? ($0.score, $0.exact) > ($1.score, $1.exact)
                : start($0) < start($1)
        }
        var accepted: [Candidate] = []
        for candidate in candidates {
            let left = leftBlocks[candidate.leftBlock], right = rightBlocks[candidate.rightBlock]
            let leftSpan = left[candidate.pairs.first!.left...candidate.pairs.last!.left].map(\.row)
            let rightSpan = right[candidate.pairs.first!.right...candidate.pairs.last!.right].map(\.row)
            guard leftSpan.allSatisfy({ !usedLeft.contains($0) }),
                  rightSpan.allSatisfy({ !usedRight.contains($0) }) else { continue }
            usedLeft.formUnion(leftSpan)
            usedRight.formUnion(rightSpan)
            accepted.append(candidate)
        }
        return accepted
    }

    /// The stretch of each block from its first to its last line whose key the other block has
    /// too, widened by a few lines either side. Costs a pass over the right block only.
    private static func slices(_ left: [Line], _ leftLinesByKey: [ExactText: [Int]],
                               _ right: [Line]) -> (Range<Int>, Range<Int>) {
        var leftFirst = Int.max, leftLast = -1, rightFirst = Int.max, rightLast = -1
        for (index, line) in right.enumerated() where !line.isBlank {
            guard let lines = leftLinesByKey[ExactText(line.key)] else { continue }
            leftFirst = min(leftFirst, lines[0])
            leftLast = max(leftLast, lines[lines.count - 1])
            rightFirst = min(rightFirst, index)
            rightLast = max(rightLast, index)
        }
        guard leftLast >= 0 else { return (0..<0, 0..<0) }
        let margin = maximumGap + 1
        return (max(0, leftFirst - margin)..<min(left.count, leftLast + margin + 1),
                max(0, rightFirst - margin)..<min(right.count, rightLast + margin + 1))
    }

    /// Runs of changed lines on each side: deleted rows and the left of modified rows, inserted
    /// rows and the right of modified rows. A run continues across ignored one-sided rows; any
    /// unchanged row with both sides ends it (a new `run`), and a line already in a move ends its
    /// side's block.
    private static func blocks(in rows: [DiffRow], keyOptions: LineMatchOptions,
                               usedLeft: Set<Int>, usedRight: Set<Int>) -> ([[Line]], [[Line]]) {
        var left: [[Line]] = [], right: [[Line]] = []
        var currentLeft: [Line] = [], currentRight: [Line] = []
        var run = 0
        func flush(_ side: Side) {
            switch side {
            case .left: if !currentLeft.isEmpty { left.append(currentLeft); currentLeft = [] }
            case .right: if !currentRight.isEmpty { right.append(currentRight); currentRight = [] }
            }
        }
        func add(_ side: Side, _ index: Int, _ number: Int?, _ text: String?) {
            guard let number, let text else { return }
            guard !(side == .left ? usedLeft : usedRight).contains(index) else { flush(side); return }
            let key = keyOptions.ignoresLine(text) ? "" : keyOptions.comparisonKey(for: text)
            let line = Line(row: index, number: number, text: text,
                            key: LineMatchOptions.isBlank(key) ? "" : key, run: run)
            if side == .left { currentLeft.append(line) } else { currentRight.append(line) }
        }
        for (index, row) in rows.enumerated() {
            switch row.kind {
            case .deleted:
                add(.left, index, row.leftNumber, row.leftText)
            case .inserted:
                add(.right, index, row.rightNumber, row.rightText)
            case .modified:
                add(.left, index, row.leftNumber, row.leftText)
                add(.right, index, row.rightNumber, row.rightText)
            case .equal where row.leftText == nil || row.rightText == nil:
                continue
            case .equal:
                flush(.left)
                flush(.right)
                run += 1
            }
        }
        flush(.left)
        flush(.right)
        return (left, right)
    }

    /// The qualifying moves between one deleted and one inserted block, looking only at the given
    /// slices of each. Pairs index the whole blocks.
    private static func segments(_ left: [Line], _ leftSlice: Range<Int>, _ right: [Line], _ rightSlice: Range<Int>,
                                 leftBlock: Int, rightBlock: Int) -> [Candidate] {
        let edits = myersDiff(left[leftSlice].map { ExactText($0.key) }, right[rightSlice].map { ExactText($0.key) })
        var pairs: [Pair] = []
        var deletes: [Int] = [], inserts: [Int] = []
        // Changed lines between two unchanged ones pair up in order when alike enough. A line with
        // no partner (removed from the moved code) is skipped without using up the others. Each
        // line is compared with the next few only (`pairingWindow`). In a long stretch only the
        // lines near its ends are tried: a pair deeper in would be more than `maximumGap` lines
        // from the unchanged ones, so it could only start a run of edited pairs, never a move.
        func pairChanged() {
            let reach = maximumGap + pairingWindow
            /// Pairs `deletes[range]` in order; returns the next free insert and the position in
            /// `deletes` after the last one paired, so a later pass keeps the pairs in order.
            func pair(_ range: Range<Int>, insertsFrom start: Int) -> (next: Int, after: Int) {
                var next = start, after = range.lowerBound
                for position in range where !left[deletes[position]].isBlank && next < inserts.count {
                    let d = deletes[position]
                    let window = inserts[next..<min(inserts.count, next + pairingWindow)]
                    guard let found = window.firstIndex(where: { alike(left[d].key, right[$0].key) }) else { continue }
                    pairs.append(Pair(left: d, right: inserts[found], exact: false))
                    next = found + 1
                    after = position + 1
                }
                return (next, after)
            }
            if deletes.count <= 2 * reach && inserts.count <= 2 * reach {
                _ = pair(deletes.indices, insertsFrom: 0)
            } else {
                // The start of the stretch against its first inserts, then its end against its
                // last ones (either side may be the long one), never pairing a line twice.
                let head = pair(0..<min(deletes.count, reach), insertsFrom: 0)
                // The end works backwards from the last lines, as the head works forwards.
                var tail: [Pair] = []
                var previous = inserts.count
                for position in (max(head.after, deletes.count - reach)..<deletes.count).reversed()
                where !left[deletes[position]].isBlank && previous > head.next {
                    let d = deletes[position]
                    let window = inserts[max(head.next, previous - pairingWindow)..<previous]
                    guard let found = window.lastIndex(where: { alike(left[d].key, right[$0].key) }) else { continue }
                    tail.append(Pair(left: d, right: inserts[found], exact: false))
                    previous = found
                }
                pairs += tail.reversed()
            }
            deletes.removeAll(); inserts.removeAll()
        }
        for edit in edits {
            switch edit {
            case let .equal(i, j):
                pairChanged()
                pairs.append(Pair(left: leftSlice.lowerBound + i, right: rightSlice.lowerBound + j, exact: true))
            case let .delete(i): deletes.append(leftSlice.lowerBound + i)
            case let .insert(j): inserts.append(rightSlice.lowerBound + j)
            }
        }
        pairChanged()
        // A line repeated in a row (a closing brace) can pair with either copy, and Myers's suffix
        // trimming takes the last. Slide such a pair up onto the earlier copy, so a block's span
        // doesn't stretch over a line that isn't part of it.
        for index in pairs.indices where pairs[index].exact {
            let previous = index > 0 ? pairs[index - 1] : nil
            while pairs[index].right - 1 > max(previous?.right ?? -1, rightSlice.lowerBound - 1),
                  right[pairs[index].right - 1].key.hasSameBytes(as: right[pairs[index].right].key) {
                pairs[index].right -= 1
            }
            while pairs[index].left - 1 > max(previous?.left ?? -1, leftSlice.lowerBound - 1),
                  left[pairs[index].left - 1].key.hasSameBytes(as: left[pairs[index].left].key) {
                pairs[index].left -= 1
            }
        }

        // Split where too many unpaired lines come between two pairs; trim blank pairs off the
        // ends; keep what's big and unchanged enough to be a real move.
        var result: [Candidate] = []
        var segment: [Pair] = []
        func finish() {
            defer { segment = [] }
            while let first = segment.first, left[first.left].isBlank { segment.removeFirst() }
            while let last = segment.last, left[last.left].isBlank { segment.removeLast() }
            let content = segment.filter { !left[$0.left].isBlank }
            let unchanged = content.filter(\.exact)
            let alphanumerics = unchanged.reduce(0) {
                $0 + left[$1.left].key.unicodeScalars.filter(CharacterSet.alphanumerics.contains).count
            }
            guard content.count >= minimumLines, unchanged.count >= 2, unchanged.count * 2 >= content.count,
                  alphanumerics >= minimumAlphanumerics else { return }
            result.append(Candidate(leftBlock: leftBlock, rightBlock: rightBlock, pairs: segment,
                                    score: content.count, exact: unchanged.count))
        }
        for pair in pairs {
            if let last = segment.last,
               pair.left - last.left - 1 > maximumGap || pair.right - last.right - 1 > maximumGap {
                finish()
            }
            segment.append(pair)
        }
        finish()
        return result
    }

    /// Whether two changed lines are alike enough to pair. Lines whose lengths differ by more than
    /// the similarity threshold allows can't be, which skips most character diffs.
    private static func alike(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        let (shorter, longer) = (min(a.count, b.count), max(a.count, b.count))
        guard Double(shorter) >= Double(longer) * pairSimilarity else { return false }
        return charDiff(a, b).similarity >= pairSimilarity
    }

    /// What changed between a moved line and its partner. Nothing when they match under the
    /// line-matching options; otherwise the character diff (by case-folded characters with case
    /// ignored, as `LineDiff` does), less any text-filter matches.
    private static func highlights(_ a: String, _ b: String,
                                   options: LineMatchOptions) -> (left: [Range<Int>], right: [Range<Int>]) {
        if a.hasSameBytes(as: b) || options.comparisonKey(for: a).hasSameBytes(as: options.comparisonKey(for: b)) {
            return ([], [])
        }
        var result = charDiff(a, b)
        if options.ignoreCase {
            // Lowercasing can change the character count (rarely), which would misalign the
            // ranges; keep the exact diff then.
            let lowerA = a.lowercased(), lowerB = b.lowercased()
            if lowerA.count == a.count, lowerB.count == b.count { result = charDiff(lowerA, lowerB) }
        }
        if !options.filters.isEmpty {
            result.left = TextFilterSet.subtracting(options.filters.characterRanges(in: a), from: result.left)
            result.right = TextFilterSet.subtracting(options.filters.characterRanges(in: b), from: result.right)
        }
        return (result.left, result.right)
    }
}
