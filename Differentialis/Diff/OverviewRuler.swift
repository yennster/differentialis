import Foundation

/// The change overview ruler beside a diff or merge Review: where the changes are in the whole
/// list, which part of it is on screen, and where a click or drag on the strip should scroll to.
///
/// Pure so the position math (list items → strip offsets → items again) can be tested without a
/// view. Positions are measured in *units*: roughly one per drawn line of the list (a collapsed gap
/// is one bar, a unified modified row is two lines, a merge card counts its header and buttons).
/// Wrapped lines still count once, so the strip is a map of the list's items, not its exact pixels,
/// and the viewport indicator is measured the same way, from which items are on screen.
struct OverviewRuler: Equatable {
    /// What a stretch of the strip marks.
    enum Mark: Hashable {
        case added
        case removed
        case modified
        /// A merge conflict (content or line style) that still needs a choice.
        case conflict
        /// A merge change that needs nothing: merged cleanly, or a conflict already resolved.
        case merged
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

    private(set) var ids: [UUID] = []
    /// Each item's first unit; `starts[i] + weights[i]` is where it ends.
    private(set) var starts: [Int] = []
    private(set) var weights: [Int] = []
    private(set) var runs: [Run] = []
    private(set) var totalUnits = 0
    private var indexByID: [UUID: Int] = [:]

    /// Marks shorter than this many points are drawn this tall, so a one-line change in a long
    /// file is still visible and clickable.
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

    // MARK: - Units → strip

    /// Where units `start..<end` fall on a strip `height` points tall.
    func span(units start: Int, _ end: Int, height: Double, minimumHeight: Double = 0) -> Span {
        guard totalUnits > 0, height > 0 else { return Span(y: 0, height: 0) }
        let scale = height / Double(totalUnits)
        var y = Double(start) * scale
        var h = Double(max(0, end - start)) * scale
        if h < minimumHeight {
            // Grow around the middle, then keep it on the strip.
            let grow = min(minimumHeight, height) - h
            y -= grow / 2
            h += grow
            y = min(max(0, y), height - h)
        }
        return Span(y: y, height: h)
    }

    /// The marks to draw on a strip `height` points tall. Runs whose drawn rectangles touch or
    /// overlap (common in a long file) are merged, so the strip draws at most about one rectangle
    /// per point of height per mark however many changes the file has.
    func segments(height: Double, minimumHeight: Double = OverviewRuler.minimumMarkHeight) -> [Segment] {
        var result: [Segment] = []
        for run in runs {
            let span = span(units: run.start, run.end, height: height, minimumHeight: minimumHeight)
            if let lastIndex = result.indices.last, result[lastIndex].mark == run.mark,
               span.y <= result[lastIndex].span.maxY {
                let last = result[lastIndex].span
                result[lastIndex] = Segment(mark: run.mark,
                                            span: Span(y: last.y, height: max(last.maxY, span.maxY) - last.y))
            } else {
                result.append(Segment(mark: run.mark, span: span))
            }
        }
        return result
    }

    /// The units covered by the visible items, from the first visible one's start to the last
    /// one's end. Unknown ids are skipped; nil when none are known.
    func visibleUnits<IDs: Sequence>(visibleIDs: IDs) -> Range<Int>? where IDs.Element == UUID {
        var first = Int.max, last = Int.min
        for id in visibleIDs {
            guard let index = indexByID[id] else { continue }
            first = min(first, index)
            last = max(last, index)
        }
        guard first <= last else { return nil }
        return starts[first]..<(starts[last] + weights[last])
    }

    /// The viewport indicator for the visible items on a strip `height` points tall.
    func viewport(_ units: Range<Int>, height: Double,
                  minimumHeight: Double = OverviewRuler.minimumViewportHeight) -> Span {
        span(units: units.lowerBound, units.upperBound, height: height, minimumHeight: minimumHeight)
    }

    // MARK: - Strip → items

    /// The item drawn at `y` points down a strip `height` points tall (clamped to the strip).
    func item(atY y: Double, height: Double) -> Int? {
        guard !ids.isEmpty, totalUnits > 0, height > 0 else { return nil }
        let fraction = min(max(y / height, 0), 1)
        let unit = min(Int((fraction * Double(totalUnits)).rounded(.down)), totalUnits - 1)
        return item(containingUnit: unit)
    }

    /// The item that contains `unit` (binary search over the item starts).
    func item(containingUnit unit: Int) -> Int? {
        guard !ids.isEmpty else { return nil }
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= unit { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// Where the pointer holds the viewport indicator during a drag, in points from the
    /// indicator's top. Pressing on the indicator keeps the point that was pressed under the
    /// pointer; pressing elsewhere on the strip centres the viewport on the pointer.
    static func grabOffset(pressAt y: Double, viewport: Span?) -> Double {
        guard let viewport else { return 0 }
        if y >= viewport.y && y <= viewport.maxY { return y - viewport.y }
        return viewport.height / 2
    }

    /// The item to scroll to the top of the list so the viewport indicator's top sits at
    /// `pointerY − grabOffset`. When the viewport would run past the end of the strip, the item
    /// that keeps it on the strip, so a drag to the bottom shows the end of the list.
    func topItem(pointerY: Double, grabOffset: Double, viewportHeight: Double, height: Double) -> Int? {
        guard height > 0 else { return nil }
        let top = min(max(pointerY - grabOffset, 0), max(0, height - viewportHeight))
        return item(atY: top, height: height)
    }

    func id(at index: Int) -> UUID? {
        ids.indices.contains(index) ? ids[index] : nil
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
            } else if row.kind == .equal, let left = row.leftText, let right = row.rightText,
                      !left.hasSameBytes(as: right) {
                // A match only under the line-matching options shows both spellings.
                lines = 2
            }
        }
        return Item(id: row.id, weight: lines, mark: mark)
    }

    /// A merge Review's items: the line-style choice (when there is one) above the hunks, each
    /// hunk weighted by the lines its card draws. Unresolved conflicts are marked `.conflict`;
    /// other changes, resolved conflicts included, `.merged`.
    static func merge(hunks: [MergeHunk], lineStyleConflict: Bool, lineStyleID: UUID) -> OverviewRuler {
        var items: [Item] = []
        if lineStyleConflict {
            // Title, three choices, and padding: about three lines.
            items.append(Item(id: lineStyleID, weight: 3, mark: .conflict))
        }
        for hunk in hunks {
            if hunk.resolution == .unchanged {
                items.append(Item(id: hunk.id, weight: hunk.chosen.count, mark: nil))
            } else if hunk.isConflict && !hunk.resolved {
                // Title, column headers, the taller side's lines, and the button row.
                items.append(Item(id: hunk.id, weight: max(hunk.leftLines.count, hunk.rightLines.count) + 3,
                                  mark: .conflict))
            } else {
                // The "Took …" header, then the chosen lines.
                items.append(Item(id: hunk.id, weight: hunk.chosen.count + 1, mark: .merged))
            }
        }
        return OverviewRuler(items: items)
    }
}
