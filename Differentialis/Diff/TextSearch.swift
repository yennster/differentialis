import Foundation

/// Options for Find in a diff or merge.
struct TextSearchOptions: Hashable, Sendable {
    var caseSensitive = false
    /// Search only the lines a diff marks as changed (merge: only the hunks that changed).
    var changedLinesOnly = false
}

/// A side of a two-way diff, as Find and Go to Line see it.
enum DiffSide: Hashable, Sendable {
    case left, right
}

/// One Find match in a two-way diff: a character range in one side of one row.
struct DiffSearchMatch: Hashable, Sendable {
    let rowID: UUID
    let side: DiffSide
    /// Character offsets into that side's text, the same coordinates as the row's change highlights.
    let range: Range<Int>
    /// The row's index in the rows searched, for ordering matches against a position in the diff.
    let position: Int
}

/// Which lines of a merge hunk a match is in. Mirrors what merge Review shows for the hunk:
/// the chosen lines, or the Left and Right columns of an unresolved conflict, with Base between
/// them when Show Base is on.
enum MergeSearchPart: Hashable, Sendable {
    case chosen, left, base, right
}

/// One Find match in merge Review.
struct MergeSearchMatch: Hashable, Sendable {
    let hunkID: UUID
    let part: MergeSearchPart
    /// 0-based index into that part's lines.
    let line: Int
    let range: Range<Int>
    /// The line's position among every line Review draws (see `reviewLinePositions`), for
    /// ordering matches against a place in the merge finer than a whole hunk.
    let position: Int
}

/// Pure Find and Go to Line logic, shared by the text diff, unified view, and merge.
enum TextSearch {
    /// Find stops collecting after this many matches, so a one-letter query on a huge file can't
    /// build millions of highlights. The count then reads "10,000+".
    static let matchLimit = 10_000

    /// The first `matchLimit` of `found`, and whether there were more. Views search for one more
    /// than the limit so they can tell; keeping that extra match would make it reachable, and
    /// both it and the last real match would read "10,000 of 10,000+".
    static func truncated<Match>(_ found: [Match]) -> (matches: [Match], hasMore: Bool) {
        found.count > matchLimit ? (Array(found.prefix(matchLimit)), true) : (found, false)
    }

    /// The Find bar's count: "", "No matches", "3 matches", "2 of 3", or "2 of 10,000+".
    static func countLabel(query: String, matchCount: Int, hasMore: Bool, currentIndex: Int?) -> String {
        if query.isEmpty { return "" }
        if matchCount == 0 { return "No matches" }
        let total = hasMore ? "\(matchCount.formatted())+" : matchCount.formatted()
        if let currentIndex { return "\((currentIndex + 1).formatted()) of \(total)" }
        return "\(total) match\(matchCount == 1 && !hasMore ? "" : "es")"
    }

    /// Character-offset ranges of every non-overlapping occurrence of `query` in `text`, in order.
    /// Offsets count Swift `Character`s, like the diff's change highlights, so a match after an
    /// emoji or a combining sequence lands where it is drawn.
    static func ranges(of query: String, in text: String, caseSensitive: Bool) -> [Range<Int>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var result: [Range<Int>] = []
        var searchStart = text.startIndex
        var offset = 0  // Character offset of `searchStart`.
        while searchStart < text.endIndex,
              let found = text.range(of: query, options: options, range: searchStart..<text.endIndex) {
            let lower = offset + text.distance(from: searchStart, to: found.lowerBound)
            let length = text.distance(from: found.lowerBound, to: found.upperBound)
            if length > 0 { result.append(lower..<(lower + length)) }
            // Always move forward, even if a match rounds to no whole characters.
            let next = length > 0 ? found.upperBound : text.index(after: found.lowerBound)
            offset = lower + text.distance(from: found.lowerBound, to: next)
            searchStart = next
        }
        return result
    }

    /// Every match in `rows`, in display order: row by row, the left (A) text before the right (B).
    /// Split and unified layouts both draw a modified row's A line before its B line. The unified
    /// layout draws an unchanged row with identical sides once, from A, so its B text is not
    /// searched there; a row matched only under the line-matching options shows, and searches, both.
    static func matches(of query: String, in rows: [DiffRow], options: TextSearchOptions,
                        unified: Bool = false, limit: Int = matchLimit) -> [DiffSearchMatch] {
        guard !query.isEmpty else { return [] }
        var result: [DiffSearchMatch] = []
        for (position, row) in rows.enumerated() {
            if result.count >= limit { break }
            if options.changedLinesOnly && !row.kind.isChange { continue }
            if let text = row.leftText {
                for range in ranges(of: query, in: text, caseSensitive: options.caseSensitive) {
                    result.append(DiffSearchMatch(rowID: row.id, side: .left, range: range, position: position))
                }
            }
            // Unified draws an unchanged row once when both sides read the same.
            if let text = row.rightText, !(unified && row.kind == .equal
                                                 && row.leftText?.hasSameBytes(as: text) == true) {
                for range in ranges(of: query, in: text, caseSensitive: options.caseSensitive) {
                    result.append(DiffSearchMatch(rowID: row.id, side: .right, range: range, position: position))
                }
            }
        }
        return Array(result.prefix(limit))
    }

    /// The lines merge Review shows for a hunk, with the part each belongs to, in the order the
    /// card draws them. `showBase` adds an unresolved conflict's Base column between its sides.
    static func reviewParts(of hunk: MergeHunk, showBase: Bool = false)
        -> [(part: MergeSearchPart, lines: [String])] {
        if hunk.isConflict && !hunk.resolved {
            return showBase ? [(.left, hunk.leftLines), (.base, hunk.baseLines), (.right, hunk.rightLines)]
                            : [(.left, hunk.leftLines), (.right, hunk.rightLines)]
        }
        return [(.chosen, hunk.chosen)]
    }

    /// Where each hunk's first line falls among every line merge Review draws, by hunk ID: the
    /// positions `MergeSearchMatch.position` counts in.
    static func reviewLinePositions(of hunks: [MergeHunk], showBase: Bool = false) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        var position = 0
        for hunk in hunks {
            result[hunk.id] = position
            position += reviewParts(of: hunk, showBase: showBase).reduce(0) { $0 + $1.lines.count }
        }
        return result
    }

    /// A place in merge Review that survives resolving hunks: the match's hunk, part, and line.
    /// An absolute position would shift whenever a hunk above changes how many lines it draws,
    /// and resolving the match's own conflict changes which part its line is drawn in.
    struct ReviewAnchor: Hashable, Sendable {
        let hunk: UUID
        let part: MergeSearchPart
        let line: Int
    }

    static func reviewAnchor(for match: MergeSearchMatch) -> ReviewAnchor {
        ReviewAnchor(hunk: match.hunkID, part: match.part, line: match.line)
    }

    /// Where an anchor now falls among Review's lines; nil when its hunk is gone. A line from a
    /// conflict column follows its text into the resolved hunk when the choice kept it (Take Left,
    /// Take Right, either Take Both, Auto-Merge, or Take Base for a line in Show Base's column), and otherwise falls back to the hunk's first line.
    static func reviewPosition(of anchor: ReviewAnchor, in hunks: [MergeHunk], showBase: Bool = false) -> Int? {
        var position = 0
        for hunk in hunks {
            let parts = reviewParts(of: hunk, showBase: showBase)
            let count = parts.reduce(0) { $0 + $1.lines.count }
            guard hunk.id == anchor.hunk else {
                position += count
                continue
            }
            var offset = 0
            if let index = parts.firstIndex(where: { $0.part == anchor.part }) {
                offset = parts[..<index].reduce(0) { $0 + $1.lines.count } + anchor.line
            } else if parts.first?.part == .chosen {
                switch (hunk.resolution, anchor.part) {
                case (.takeLeft, .left), (.takeRight, .right), (.takeBoth, .left), (.takeBothRightFirst, .right),
                     // An auto-merge has as many lines as each side, line for line.
                     (.autoMerged, .left), (.autoMerged, .right), (.takeBase, .base):
                    offset = anchor.line
                case (.takeBoth, .right):
                    // Identical sides are taken once.
                    offset = ExactText.equal(hunk.leftLines, hunk.rightLines) ? anchor.line : hunk.leftLines.count + anchor.line
                case (.takeBothRightFirst, .left):
                    offset = ExactText.equal(hunk.leftLines, hunk.rightLines) ? anchor.line : hunk.rightLines.count + anchor.line
                default:
                    offset = 0
                }
            }
            return position + min(offset, max(count - 1, 0))
        }
        return nil
    }

    /// Every match in merge Review, in display order. "Changed lines only" skips unchanged context.
    /// `showBase` searches the Base column of unresolved conflicts too, as Review then draws it.
    static func matches(of query: String, in hunks: [MergeHunk], options: TextSearchOptions,
                        showBase: Bool = false, limit: Int = matchLimit) -> [MergeSearchMatch] {
        guard !query.isEmpty else { return [] }
        var result: [MergeSearchMatch] = []
        var position = 0
        for hunk in hunks {
            if result.count >= limit { break }
            let parts = reviewParts(of: hunk, showBase: showBase)
            if options.changedLinesOnly && !hunk.isChange {
                position += parts.reduce(0) { $0 + $1.lines.count }
                continue
            }
            for (part, lines) in parts {
                for (index, line) in lines.enumerated() {
                    defer { position += 1 }
                    guard result.count < limit else { continue }
                    for range in ranges(of: query, in: line, caseSensitive: options.caseSensitive) {
                        result.append(MergeSearchMatch(hunkID: hunk.id, part: part, line: index, range: range,
                                                       position: position))
                    }
                }
            }
        }
        return Array(result.prefix(limit))
    }

    /// Where Find starts after a search: the first match at or after `anchor` (a position in
    /// display order, such as the row of the previous current match or of the change being
    /// viewed), wrapping to the first match; nil when there are none. `position` gives each
    /// match's display position.
    static func startIndex<Match>(of matches: [Match], at anchor: Int?, position: (Match) -> Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let anchor else { return 0 }
        return matches.firstIndex { position($0) >= anchor } ?? 0
    }

    /// The match Next (`delta` > 0) or Previous goes to from `anchor` when no match is current:
    /// the first at or after it, or the last before it, wrapping around. With no anchor, the first
    /// or the last match. Used when Find Next/Previous runs while Find was closed, so the matches
    /// only arrive after the search the step itself started.
    static func entryIndex<Match>(of matches: [Match], at anchor: Int?, stepping delta: Int,
                                  position: (Match) -> Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let anchor else { return delta >= 0 ? 0 : matches.count - 1 }
        let atOrAfter = matches.firstIndex { position($0) >= anchor }
        if delta >= 0 { return atOrAfter ?? 0 }
        return ((atOrAfter ?? matches.count) - 1 + matches.count) % matches.count
    }

    /// The match index after stepping `delta` (1 next, -1 previous) from `current` in `count`
    /// matches, wrapping around. With no current match, next goes to the first and previous to
    /// the last.
    static func step(from current: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta >= 0 ? 0 : count - 1 }
        return ((current + delta) % count + count) % count
    }

    /// The row showing 1-based `line` of one side. A line past the end goes to that side's last
    /// line and a line before 1 to its first; nil only when no row has a line on that side.
    static func row(forLine line: Int, side: DiffSide, in rows: [DiffRow]) -> UUID? {
        var last: UUID?
        for row in rows {
            guard let number = side == .left ? row.leftNumber : row.rightNumber else { continue }
            if number >= line { return row.id }
            last = row.id
        }
        return last
    }

    /// The UTF-16 range of 1-based `line` in `text`, without its terminator, for selecting it in
    /// an `NSTextView`. LF, CRLF, and CR all end a line. A line past the end clamps to the last
    /// line and a line before 1 to the first.
    static func utf16Range(ofLine line: Int, in text: String) -> NSRange {
        let units = Array(text.utf16)
        var starts = [0]
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x0D, index + 1 < units.count, units[index + 1] == 0x0A {
                index += 2
                starts.append(index)
            } else if unit == 0x0A || unit == 0x0D {
                index += 1
                starts.append(index)
            } else {
                index += 1
            }
        }
        // A final terminator ends the last line; it doesn't start an empty one.
        if starts.count > 1, starts.last == units.count { starts.removeLast() }
        let target = min(max(line, 1), starts.count) - 1
        let start = starts[target]
        var end = target + 1 < starts.count ? starts[target + 1] : units.count
        // Drop the terminator.
        if end > start, units[end - 1] == 0x0A { end -= 1 }
        if end > start, units[end - 1] == 0x0D { end -= 1 }
        return NSRange(location: start, length: end - start)
    }
}
