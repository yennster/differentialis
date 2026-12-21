import Foundation

/// The change overview ruler beside a diff or merge Review: where the changes are in the whole
/// list, which part of it is on screen, and where a click or drag on the strip should scroll to.
///
/// Pure so the position math (list items → strip offsets → items again) can be tested without a
/// view. Positions are measured in *units*: roughly one per drawn line of the list (a collapsed gap
/// is one bar, a unified modified row is two lines, a merge card counts its header and buttons).
/// Wrapped lines still count once, so the strip is a map of the list's items, not its exact pixels.
/// The viewport is measured in the same units, from the on-screen frames of the items the lazy
/// list has laid out, so a tall item that is only partly on screen counts only that part.
struct OverviewRuler: Equatable {
    /// What a stretch of the strip marks.
    /// Cases are in drawing order: where ticks overlap, a later case draws over an earlier one,
    /// so an unresolved conflict is never covered by a faint merged change.
    enum Mark: Int, Hashable, CaseIterable, Comparable {
        /// A merge change that needs nothing: merged cleanly, or a conflict already resolved.
        case merged
        case added
        case removed
        case modified
        /// A merge conflict (content or line style) that still needs a choice.
        case conflict

        static func < (lhs: Mark, rhs: Mark) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// One item of the list in display order: a row, a collapsed gap, or a merge card.
    struct Item: Equatable {
        let id: UUID
        /// Its height in units; at least 1.
        let weight: Int
        /// What it marks, or nil for unchanged context.
        let mark: Mark?

        init(id: UUID, weight: Int = 1, mark: Mark?) {
            self.id = id
            self.weight = max(1, weight)
            self.mark = mark
        }
    }

    /// A run of consecutive items with the same mark, in units.
    struct Run: Equatable {
        let mark: Mark
        let start: Int
        let end: Int
    }

    /// A rectangle on the strip, in points from its top.
    struct Span: Equatable {
        var y: Double
        var height: Double
        var maxY: Double { y + height }
    }

    struct Segment: Equatable {
        let mark: Mark
        let span: Span
    }

    /// An item the list has laid out, with its frame in the scroll view's visible coordinates.
    struct ItemFrame: Equatable {
        let id: UUID
        let minY: Double
        let maxY: Double
        /// The part of the item this frame draws, in the item's own units, when the list draws
        /// the item as several rows (a long merge card, `MergeReviewLayout`); nil for all of it.
        var units: Range<Double>? = nil
    }

    /// Where a click or drag should scroll: an item, and how far into it (0 = its top, in units of
    /// its own weight) the viewport's top should land.
    struct Target: Equatable {
        let index: Int
        let fraction: Double
    }

    private(set) var ids: [UUID] = []
    /// Each item's first unit; `starts[i] + weights[i]` is where it ends.
    private(set) var starts: [Int] = []
    private(set) var weights: [Int] = []
    private(set) var runs: [Run] = []
    private(set) var totalUnits = 0
    private var indexByID: [UUID: Int] = [:]

    /// Marks shorter than this many points are drawn this tall, so a one-line change in a long
    /// file is still visible.
    static let minimumMarkHeight = 2.0
    /// The viewport indicator is never shorter than this, so it can be grabbed.
    static let minimumViewportHeight = 12.0

    init(items: [Item]) {
        ids.reserveCapacity(items.count)
        starts.reserveCapacity(items.count)
        weights.reserveCapacity(items.count)
        indexByID.reserveCapacity(items.count)
        var unit = 0
        for (index, item) in items.enumerated() {
            ids.append(item.id)
            starts.append(unit)
            weights.append(item.weight)
            indexByID[item.id] = index
            if let mark = item.mark {
                if let last = runs.last, last.mark == mark, last.end == unit {
                    runs[runs.count - 1] = Run(mark: mark, start: last.start, end: unit + item.weight)
                } else {
                    runs.append(Run(mark: mark, start: unit, end: unit + item.weight))
                }
            }
            unit += item.weight
        }
        totalUnits = unit
    }

    static func == (lhs: OverviewRuler, rhs: OverviewRuler) -> Bool {
        lhs.ids == rhs.ids && lhs.weights == rhs.weights && lhs.runs == rhs.runs
    }

    var isEmpty: Bool { ids.isEmpty }

    func index(of id: UUID) -> Int? { indexByID[id] }

    func id(at index: Int) -> UUID? {
        ids.indices.contains(index) ? ids[index] : nil
    }

    // MARK: - Units → strip

    /// Where units `start..<end` fall on a strip `height` points tall. A span shorter than
    /// `minimumHeight` grows around its middle and is kept on the strip.
    func span(units start: Double, _ end: Double, height: Double, minimumHeight: Double = 0) -> Span {
        guard totalUnits > 0, height > 0, height.isFinite else { return Span(y: 0, height: 0) }
        let scale = height / Double(totalUnits)
        var y = start * scale
        var h = max(0, end - start) * scale
        if h < minimumHeight {
            let grow = min(minimumHeight, height) - h
            y -= grow / 2
            h += grow
            y = min(max(0, y), height - h)
        }
        return Span(y: y, height: h)
    }

    /// The marks to draw on a strip `height` points tall. A run whose rectangle touches or
    /// overlaps the previous rectangle of the same mark is merged into it, even with other marks
    /// in between, so a long file draws at most about one rectangle per `minimumHeight` points of
    /// strip for each mark however many changes it has. They come in drawing order: by mark (see
    /// `Mark`), then top to bottom.
    func segments(height: Double, minimumHeight: Double = OverviewRuler.minimumMarkHeight) -> [Segment] {
        var result: [Segment] = []
        var lastByMark: [Mark: Int] = [:]
        for run in runs {
            let span = span(units: Double(run.start), Double(run.end), height: height, minimumHeight: minimumHeight)
            if let lastIndex = lastByMark[run.mark], span.y <= result[lastIndex].span.maxY {
                let last = result[lastIndex].span
                result[lastIndex] = Segment(mark: run.mark,
                                            span: Span(y: last.y, height: max(last.maxY, span.maxY) - last.y))
            } else {
                lastByMark[run.mark] = result.count
                result.append(Segment(mark: run.mark, span: span))
            }
        }
        // Stable: by mark, then by position.
        return result.enumerated()
            .sorted { ($0.element.mark, $0.offset) < ($1.element.mark, $1.offset) }
            .map(\.element)
    }

    /// The units on screen in a scroll view `viewportHeight` points tall, from the frames of the
    /// items the list has laid out (in the scroll view's visible coordinates, so 0 is its top).
    /// An item partly on screen counts only the part that is. Unknown ids are skipped; nil when
    /// nothing known is on screen.
    func visibleUnits(frames: [ItemFrame], viewportHeight: Double) -> Range<Double>? {
        guard viewportHeight > 0 else { return nil }
        var lower = Double.infinity, upper = -Double.infinity
        for frame in frames {
            let height = frame.maxY - frame.minY
            guard height > 0, frame.maxY > 0, frame.minY < viewportHeight,
                  let index = indexByID[frame.id] else { continue }
            let itemWeight = Double(weights[index])
            // A row of a split item spans only its part, clamped to the item.
            let part = frame.units.map { min(max($0.lowerBound, 0), itemWeight)..<min(max($0.upperBound, 0), itemWeight) }
            let start = Double(starts[index]) + (part?.lowerBound ?? 0)
            let weight = part.map { $0.upperBound - $0.lowerBound } ?? itemWeight
            let top = min(max(-frame.minY / height, 0), 1)
            let bottom = min(max((viewportHeight - frame.minY) / height, 0), 1)
            lower = min(lower, start + weight * top)
            upper = max(upper, start + weight * bottom)
        }
        guard lower < upper else { return nil }
        return lower..<upper
    }

    /// The viewport indicator for the units on screen, on a strip `height` points tall.
    ///
    /// Drawn to scale, unless that would be shorter than `minimumHeight`. A grown indicator is
    /// placed by how far the list is scrolled (its top travels over `height − indicator height`
    /// while the list's top travels over `total − visible` units), not around its middle, so it
    /// reaches both ends of the strip and `dragTarget` is its exact inverse.
    func viewport(_ units: Range<Double>, height: Double,
                  minimumHeight: Double = OverviewRuler.minimumViewportHeight) -> Span {
        guard totalUnits > 0, height > 0, height.isFinite else { return Span(y: 0, height: 0) }
        let scale = height / Double(totalUnits)
        let visible = max(0, units.upperBound - units.lowerBound)
        let boxHeight = min(height, max(visible * scale, minimumHeight))
        let scrollable = Double(totalUnits) - visible
        let travel = height - boxHeight
        let progress = scrollable > 0 ? min(max(units.lowerBound / scrollable, 0), 1) : 0
        return Span(y: progress * travel, height: boxHeight)
    }

    // MARK: - Strip → items

    /// The item drawn at `y` points down a strip `height` points tall (clamped to the strip).
    func item(atY y: Double, height: Double) -> Int? {
        guard !ids.isEmpty, totalUnits > 0, height > 0, y.isFinite, height.isFinite else { return nil }
        let fraction = min(max(y / height, 0), 1)
        return target(atUnit: fraction * Double(totalUnits))?.index
    }

    /// The item containing `unit` and how far into it the unit is, clamped to the list.
    func target(atUnit unit: Double) -> Target? {
        guard !ids.isEmpty, totalUnits > 0, unit.isFinite else { return nil }
        let clamped = min(max(unit, 0), Double(totalUnits))
        let whole = min(Int(clamped.rounded(.down)), totalUnits - 1)
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= whole { low = mid } else { high = mid - 1 }
        }
        let fraction = (clamped - Double(starts[low])) / Double(weights[low])
        return Target(index: low, fraction: min(max(fraction, 0), 1))
    }

    /// Where the pointer holds the viewport indicator during a drag, in points from the
    /// indicator's top. Pressing on the indicator keeps the point that was pressed under the
    /// pointer; pressing elsewhere on the strip centres the viewport on the pointer.
    static func grabOffset(pressAt y: Double, viewport: Span?) -> Double {
        guard let viewport else { return 0 }
        if y >= viewport.y && y <= viewport.maxY { return y - viewport.y }
        return viewport.height / 2
    }

    /// Where to scroll so the indicator's top sits at `pointerY − grabOffset`: the inverse of
    /// `viewport`, so a drag that hasn't moved leaves the list where it is, the top of the strip
    /// is the start of the list, and the bottom shows its end.
    func dragTarget(pointerY: Double, grabOffset: Double, viewport: Span, visible: Range<Double>,
                    height: Double) -> Target? {
        guard height > 0, pointerY.isFinite, grabOffset.isFinite else { return nil }
        let travel = height - viewport.height
        let scrollable = max(0, Double(totalUnits) - (visible.upperBound - visible.lowerBound))
        let progress = travel > 0 ? min(max((pointerY - grabOffset) / travel, 0), 1) : 0
        return target(atUnit: progress * scrollable)
    }
}

// MARK: - Building from a diff or a merge

extension OverviewRuler {
    /// A two-way diff's items as it draws them: each row (two lines for a unified row that shows
    /// both sides), and each collapsed gap as one bar identified by its gap id.
    static func diff(sections: [DiffDocument.Section], expandedGaps: Set<String>, unified: Bool) -> OverviewRuler {
        var items: [Item] = []
        for section in sections {
            switch section {
            case .rows(let rows):
                for row in rows { items.append(item(for: row, unified: unified)) }
            case .gap(let id, _, let rows):
                if expandedGaps.contains(section.id) {
                    for row in rows { items.append(item(for: row, unified: unified)) }
                } else {
                    items.append(Item(id: id, mark: nil))
                }
            }
        }
        return OverviewRuler(items: items)
    }

    private static func item(for row: DiffRow, unified: Bool) -> Item {
        let mark: Mark?
        switch row.kind {
        case .equal: mark = nil
        case .inserted: mark = .added
        case .deleted: mark = .removed
        case .modified: mark = .modified
        }
        var lines = 1
        if unified {
            if row.kind == .modified {
                lines = 2
            } else if row.isIgnored, let left = row.leftText, let right = row.rightText,
                      !left.hasSameBytes(as: right) {
                // A match only under the line-matching options shows both spellings. Only ignored
                // rows can differ, so the byte comparison runs for those alone.
                lines = 2
            }
        }
        return Item(id: row.id, weight: lines, mark: mark)
    }

    /// Lines a resolved or one-sided merge card draws above its chosen lines ("Took …").
    static let mergeChangeHeaderLines = 1
    /// Lines a conflict card draws above its Left and Right lines (title, column headings).
    static let mergeConflictHeaderLines = 2
    /// Lines a conflict card draws below them (the Use Both / Use Both, Right First / Use Base row).
    static let mergeConflictFooterLines = 1

    /// A merge Review's items: the line-style choice (when there is one) above the hunks, each
    /// hunk weighted by the lines its card draws. Unresolved conflicts are marked `.conflict`;
    /// other changes, resolved conflicts included, `.merged`.
    /// `showBase` counts an unresolved conflict's Base column, which can be its tallest.
    static func merge(hunks: [MergeHunk], lineStyleConflict: Bool, lineStyleID: UUID,
                      showBase: Bool = false) -> OverviewRuler {
        var items: [Item] = []
        if lineStyleConflict {
            // Title, three choices, and padding: about three lines.
            items.append(Item(id: lineStyleID, weight: 3, mark: .conflict))
        }
        for hunk in hunks {
            if hunk.resolution == .unchanged {
                items.append(Item(id: hunk.id, weight: hunk.chosen.count, mark: nil))
            } else if hunk.isConflict && !hunk.resolved {
                items.append(Item(id: hunk.id,
                                  // An empty side still draws an "(empty)" line.
                                  weight: mergeConflictHeaderLines
                                      + max(1, hunk.leftLines.count, hunk.rightLines.count,
                                            showBase ? hunk.baseLines.count : 0)
                                      + mergeConflictFooterLines,
                                  mark: .conflict))
            } else {
                items.append(Item(id: hunk.id, weight: mergeChangeHeaderLines + hunk.chosen.count, mark: .merged))
            }
        }
        return OverviewRuler(items: items)
    }

    /// The line of a merge card to scroll to for `fraction` of the way into it, so a drag through
    /// a long unchanged stretch moves line by line instead of jumping a whole card. Nil means the
    /// card's top (its header, or a card with no lines).
    static func mergeLine(in hunk: MergeHunk, fraction: Double,
                          showBase: Bool = false) -> (part: MergeSearchPart, line: Int)? {
        let lines: [String], part: MergeSearchPart, header: Int, weight: Int
        if hunk.resolution == .unchanged {
            (lines, part, header) = (hunk.chosen, .chosen, 0)
            weight = max(1, hunk.chosen.count)
        } else if hunk.isConflict && !hunk.resolved {
            // The tallest column, so every line of the card has a target.
            var columns: [(MergeSearchPart, [String])] = [(.left, hunk.leftLines), (.right, hunk.rightLines)]
            if showBase { columns.insert((.base, hunk.baseLines), at: 1) }
            let tallest = columns.max { $0.1.count < $1.1.count }!
            (lines, part, header) = (tallest.1, tallest.0, mergeConflictHeaderLines)
            weight = header + lines.count + mergeConflictFooterLines
        } else {
            (lines, part, header) = (hunk.chosen, .chosen, mergeChangeHeaderLines)
            weight = header + lines.count
        }
        guard !lines.isEmpty, fraction.isFinite else { return nil }
        let line = Int((min(max(fraction, 0), 1) * Double(weight)).rounded(.down)) - header
        guard line > 0 else { return nil }   // the card's top already shows its first line
        return (part, min(line, lines.count - 1))
    }
}
