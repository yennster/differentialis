import Testing
import Foundation
@testable import Differentialis

@Suite("Overview ruler")
struct OverviewRulerTests {
    private typealias Item = OverviewRuler.Item
    private typealias Span = OverviewRuler.Span

    private func items(_ marks: [OverviewRuler.Mark?], weight: Int = 1) -> [Item] {
        marks.map { Item(id: UUID(), weight: weight, mark: $0) }
    }

    // MARK: Units → strip

    @Test("consecutive items with the same mark form one run; a different mark or context splits it")
    func runs() {
        let ruler = OverviewRuler(items: items([nil, .added, .added, .removed, nil, .added]))
        #expect(ruler.totalUnits == 6)
        #expect(ruler.runs == [
            .init(mark: .added, start: 1, end: 3),
            .init(mark: .removed, start: 3, end: 4),
            .init(mark: .added, start: 5, end: 6),
        ])
    }

    @Test("weights add up: an item starts where the one before it ends")
    func weights() {
        let list = [Item(id: UUID(), weight: 3, mark: nil), Item(id: UUID(), weight: 2, mark: .modified),
                    Item(id: UUID(), weight: 0, mark: nil)]
        let ruler = OverviewRuler(items: list)
        #expect(ruler.starts == [0, 3, 5])
        #expect(ruler.weights == [3, 2, 1])   // never less than one unit
        #expect(ruler.totalUnits == 6)
        #expect(ruler.runs == [.init(mark: .modified, start: 3, end: 5)])
    }

    @Test("a run's segment is proportional to its share of the list")
    func proportionalSegments() {
        // 100 units; a change at 25..<50 on a 200-point strip is 50..<100.
        var list = items(Array(repeating: nil, count: 25))
        list += items(Array(repeating: .modified, count: 25))
        list += items(Array(repeating: nil, count: 50))
        let ruler = OverviewRuler(items: list)
        #expect(ruler.segments(height: 200) == [.init(mark: .modified, span: Span(y: 50, height: 50))])
        #expect(ruler.segments(height: 0).allSatisfy { $0.span.height == 0 })
    }

    @Test("a one-line change in a long file still gets a visible mark, kept on the strip")
    func minimumMarkHeight() {
        var list = items(Array(repeating: nil, count: 9_999))
        list.append(Item(id: UUID(), mark: .added))   // the very last unit
        let ruler = OverviewRuler(items: list)
        let segments = ruler.segments(height: 500)
        #expect(segments.count == 1)
        let span = segments[0].span
        #expect(span.height == OverviewRuler.minimumMarkHeight)
        #expect(span.maxY == 500)
        #expect(span.y >= 0)

        let first = OverviewRuler(items: [Item(id: UUID(), mark: .removed)] + items(Array(repeating: nil, count: 9_999)))
        #expect(first.segments(height: 500)[0].span == Span(y: 0, height: OverviewRuler.minimumMarkHeight))
    }

    @Test("marks that would overlap on a short strip are merged into one rectangle per mark")
    func overlappingSegmentsMerge() {
        // 1,000 alternating added/context lines on a 100-point strip: every mark is under a point
        // tall and grown to the minimum, so they all touch.
        let list = items((0..<1_000).map { $0.isMultiple(of: 2) ? .added : nil })
        let ruler = OverviewRuler(items: list)
        #expect(ruler.runs.count == 500)
        let segments = ruler.segments(height: 100)
        #expect(segments.count == 1)
        #expect(segments[0].mark == .added)
        #expect(segments[0].span.y == 0)
        #expect(abs(segments[0].span.maxY - 100) < 1.5)

        // A different mark in between is never swallowed.
        let mixed = OverviewRuler(items: items([.added, .removed, .added]))
        #expect(mixed.segments(height: 300).map(\.mark) == [.added, .removed, .added])
    }

    // MARK: Viewport

    @Test("the viewport runs from the first visible item's start to the last one's end")
    func viewportFromVisibleItems() {
        let list = [Item(id: UUID(), weight: 2, mark: nil), Item(id: UUID(), weight: 3, mark: .added),
                    Item(id: UUID(), weight: 1, mark: nil), Item(id: UUID(), weight: 4, mark: nil)]
        let ruler = OverviewRuler(items: list)
        // Order doesn't matter; unknown ids (a stale row, the line-style card of another list) are skipped.
        let units = ruler.visibleUnits(visibleIDs: [list[2].id, UUID(), list[1].id])
        #expect(units == 2..<6)
        #expect(ruler.viewport(2..<6, height: 100) == Span(y: 20, height: 40))
        #expect(ruler.visibleUnits(visibleIDs: [UUID()]) == nil)
        #expect(ruler.visibleUnits(visibleIDs: [UUID]()) == nil)
    }

    @Test("a tiny viewport is grown so it can be grabbed, and stays on the strip")
    func viewportMinimumHeight() {
        let ruler = OverviewRuler(items: items(Array(repeating: nil, count: 1_000)))
        let top = ruler.viewport(0..<1, height: 200)
        #expect(top == Span(y: 0, height: OverviewRuler.minimumViewportHeight))
        let bottom = ruler.viewport(999..<1_000, height: 200)
        #expect(bottom.maxY == 200)
        #expect(bottom.height == OverviewRuler.minimumViewportHeight)
        // A whole short list on screen fills the strip.
        #expect(ruler.viewport(0..<1_000, height: 200) == Span(y: 0, height: 200))
    }

    // MARK: Strip → items

    @Test("a point on the strip maps back to the item drawn there, clamped to the ends")
    func itemAtY() {
        let list = [Item(id: UUID(), weight: 5, mark: nil), Item(id: UUID(), weight: 1, mark: .added),
                    Item(id: UUID(), weight: 4, mark: nil)]
        let ruler = OverviewRuler(items: list)   // 10 units on 100 points: 10 points per unit
        #expect(ruler.item(atY: 0, height: 100) == 0)
        #expect(ruler.item(atY: 49.9, height: 100) == 0)
        #expect(ruler.item(atY: 50, height: 100) == 1)
        #expect(ruler.item(atY: 59.9, height: 100) == 1)
        #expect(ruler.item(atY: 60, height: 100) == 2)
        #expect(ruler.item(atY: 100, height: 100) == 2)
        #expect(ruler.item(atY: -20, height: 100) == 0)
        #expect(ruler.item(atY: 400, height: 100) == 2)
        #expect(OverviewRuler(items: []).item(atY: 10, height: 100) == nil)
        #expect(ruler.item(atY: 10, height: 0) == nil)
    }

    @Test("every unit maps to the item containing it, and every mark's middle maps back to that item")
    func roundTrip() {
        let weights = [1, 3, 1, 7, 2, 1, 1, 12, 4]
        let list = weights.enumerated().map { Item(id: UUID(), weight: $1, mark: $0.isMultiple(of: 3) ? .modified : nil) }
        let ruler = OverviewRuler(items: list)
        for (index, start) in ruler.starts.enumerated() {
            for unit in start..<(start + ruler.weights[index]) {
                #expect(ruler.item(containingUnit: unit) == index)
            }
            let span = ruler.span(units: start, start + ruler.weights[index], height: 640)
            #expect(ruler.item(atY: span.y + span.height / 2, height: 640) == index)
            #expect(ruler.id(at: index) == list[index].id)
            #expect(ruler.index(of: list[index].id) == index)
        }
        #expect(ruler.id(at: weights.count) == nil)
    }

    @Test("pressing on the viewport keeps the pressed point under the pointer; elsewhere centres it")
    func grabOffset() {
        let viewport = Span(y: 40, height: 20)
        #expect(OverviewRuler.grabOffset(pressAt: 45, viewport: viewport) == 5)
        #expect(OverviewRuler.grabOffset(pressAt: 40, viewport: viewport) == 0)
        #expect(OverviewRuler.grabOffset(pressAt: 60, viewport: viewport) == 20)
        #expect(OverviewRuler.grabOffset(pressAt: 10, viewport: viewport) == 10)
        #expect(OverviewRuler.grabOffset(pressAt: 90, viewport: viewport) == 10)
        #expect(OverviewRuler.grabOffset(pressAt: 90, viewport: nil) == 0)
    }

    @Test("dragging picks the item for the viewport's new top, keeping the viewport on the strip")
    func topItemWhileDragging() {
        let ruler = OverviewRuler(items: items(Array(repeating: nil, count: 100)))   // 1 point per unit
        // Pointer at 50 holding the viewport 10 points below its top: the top is at 40.
        #expect(ruler.topItem(pointerY: 50, grabOffset: 10, viewportHeight: 20, height: 100) == 40)
        // Dragged above the strip: the first item.
        #expect(ruler.topItem(pointerY: -30, grabOffset: 10, viewportHeight: 20, height: 100) == 0)
        // Dragged past the end: the top stops where the viewport's bottom meets the strip's.
        #expect(ruler.topItem(pointerY: 500, grabOffset: 10, viewportHeight: 20, height: 100) == 80)
        // A viewport taller than the strip pins the top to the first item.
        #expect(ruler.topItem(pointerY: 50, grabOffset: 0, viewportHeight: 150, height: 100) == 0)
    }

    // MARK: Building from a diff or merge

    @Test("a diff's rows mark added, removed, and modified lines; context and ignored rows are unmarked")
    func diffMarks() {
        let a = "one\ntwo\nthree\nfour\n"
        let b = "one\nTWO!\nthree\nfive and more\nsix\n"
        let document = LineDiff.document(a, b, options: LineMatchOptions())
        let ruler = OverviewRuler.diff(sections: document.sections, expandedGaps: [], unified: false)
        let rows = document.allRows
        #expect(ruler.totalUnits == rows.count)
        for (index, row) in rows.enumerated() {
            let marked = ruler.runs.contains { $0.start <= index && index < $0.end }
            #expect(marked == row.kind.isChange)
        }

        let ignored = LineDiff.document("a\nb\n", "A\nb\n", options: LineMatchOptions(ignoreCase: true))
        let ignoredRuler = OverviewRuler.diff(sections: ignored.sections, expandedGaps: [], unified: false)
        #expect(ignoredRuler.runs.isEmpty)
        // Unified shows both spellings of a row that matches only under the options.
        let unifiedIgnored = OverviewRuler.diff(sections: ignored.sections, expandedGaps: [], unified: true)
        #expect(unifiedIgnored.totalUnits == 3)
    }

    @Test("a collapsed gap is one unit under the gap's id; expanded, it is its rows")
    func diffGaps() {
        let lines = (1...60).map { "line \($0)" }
        let a = lines.joined(separator: "\n") + "\n"
        var changed = lines
        changed[29] = "changed line"
        let b = changed.joined(separator: "\n") + "\n"
        let document = LineDiff.document(a, b, options: LineMatchOptions())
        let gaps = document.sections.compactMap { section -> (String, UUID, Int)? in
            if case .gap(let id, _, let rows) = section { return (section.id, id, rows.count) }
            return nil
        }
        #expect(gaps.count == 2)

        let collapsed = OverviewRuler.diff(sections: document.sections, expandedGaps: [], unified: false)
        let shown = document.allRows.count - gaps.reduce(0) { $0 + $1.2 } + gaps.count
        #expect(collapsed.totalUnits == shown)
        #expect(collapsed.index(of: gaps[0].1) == 0)
        #expect(collapsed.runs.count == 1)

        let expanded = OverviewRuler.diff(sections: document.sections, expandedGaps: [gaps[0].0], unified: false)
        #expect(expanded.totalUnits == shown - 1 + gaps[0].2)
        #expect(expanded.index(of: gaps[0].1) == nil)
        #expect(expanded.index(of: document.allRows[0].id) == 0)
    }

    @Test("unified layout counts a modified row as two lines")
    func unifiedWeights() {
        let document = LineDiff.document("alpha beta\n", "alpha gamma\n", options: LineMatchOptions())
        #expect(document.allRows.map(\.kind) == [.modified])
        #expect(OverviewRuler.diff(sections: document.sections, expandedGaps: [], unified: false).totalUnits == 1)
        #expect(OverviewRuler.diff(sections: document.sections, expandedGaps: [], unified: true).totalUnits == 2)
    }

    @Test("merge Review marks unresolved conflicts, then marks them merged once resolved")
    func mergeMarks() {
        let base = "a\nb\nc\nd\ne\n"
        let left = "a\nB-left\nc\nd\ne!\n"
        let right = "a\nB-right\nc\nd\ne\n"
        var hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflictIndex = try! #require(hunks.firstIndex { $0.isConflict })
        let lineStyleID = UUID()

        let ruler = OverviewRuler.merge(hunks: hunks, lineStyleConflict: false, lineStyleID: lineStyleID)
        #expect(ruler.runs.contains { $0.mark == .conflict })
        #expect(ruler.runs.contains { $0.mark == .merged })   // the left-only edit to "e"
        let conflictStart = ruler.starts[conflictIndex]
        #expect(ruler.runs.contains { $0.mark == .conflict && $0.start == conflictStart })

        hunks[conflictIndex].choose(.takeLeft)
        let resolved = OverviewRuler.merge(hunks: hunks, lineStyleConflict: false, lineStyleID: lineStyleID)
        #expect(!resolved.runs.contains { $0.mark == .conflict })

        let withStyle = OverviewRuler.merge(hunks: hunks, lineStyleConflict: true, lineStyleID: lineStyleID)
        #expect(withStyle.index(of: lineStyleID) == 0)
        #expect(withStyle.runs.first?.mark == .conflict)
        #expect(withStyle.runs.first?.start == 0)
    }
}
