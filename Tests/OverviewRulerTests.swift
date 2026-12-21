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

        // Far apart on a tall strip, a different mark in between is never swallowed.
        let mixed = OverviewRuler(items: items([.added, .removed, .added]))
        let spans = mixed.segments(height: 300)
        #expect(spans.map(\.mark) == [.added, .added, .removed])   // drawing order: by mark
        #expect(spans.map(\.span.y) == [0, 200, 100])
    }

    @Test("interleaved marks in a huge file still draw a bounded number of rectangles")
    func interleavedSegmentsAreBounded() {
        let cycle: [OverviewRuler.Mark?] = [.added, .removed, nil, .modified]
        let list = items((0..<100_000).map { cycle[$0 % cycle.count] })
        let ruler = OverviewRuler(items: list)
        #expect(ruler.runs.count == 75_000)
        let segments = ruler.segments(height: 800)
        // At most one rectangle per minimum mark height of strip for each of the three marks.
        #expect(segments.count <= 3 * Int(800 / OverviewRuler.minimumMarkHeight))
        #expect(Set(segments.map(\.mark)) == [.added, .removed, .modified])
    }

    // MARK: Viewport

    private func frame(_ item: Item, _ minY: Double, _ maxY: Double) -> OverviewRuler.ItemFrame {
        OverviewRuler.ItemFrame(id: item.id, minY: minY, maxY: maxY)
    }

    @Test("the viewport covers the on-screen part of each laid-out item, partly visible ones in part")
    func viewportFromFrames() throws {
        let list = [Item(id: UUID(), weight: 2, mark: nil), Item(id: UUID(), weight: 4, mark: .added),
                    Item(id: UUID(), weight: 1, mark: nil), Item(id: UUID(), weight: 3, mark: nil)]
        let ruler = OverviewRuler(items: list)
        // A 100-point scroll view showing the bottom half of item 1 and the top third of item 3;
        // item 0 is laid out above the top and an unknown id is skipped.
        let frames = [frame(list[0], -140, -100), frame(list[1], -40, 40), frame(list[2], 40, 70),
                      frame(list[3], 70, 160), OverviewRuler.ItemFrame(id: UUID(), minY: 0, maxY: 100)]
        let units = try #require(ruler.visibleUnits(frames: frames, viewportHeight: 100))
        #expect(abs(units.lowerBound - 4) < 1e-9)   // item 1 starts at 2, half of its 4 hidden
        #expect(abs(units.upperBound - 8) < 1e-9)   // item 3 starts at 7, a third of its 3 shown
        #expect(ruler.visibleUnits(frames: [frame(list[0], -50, -10)], viewportHeight: 100) == nil)
        #expect(ruler.visibleUnits(frames: [], viewportHeight: 100) == nil)
        #expect(ruler.visibleUnits(frames: frames, viewportHeight: 0) == nil)
    }

    @Test("one long merge card partly on screen gives a viewport of just that part")
    func viewportInsideOneTallItem() throws {
        let card = Item(id: UUID(), weight: 2_000, mark: nil)
        let ruler = OverviewRuler(items: [card])
        // 50 of its 2,000 lines on screen, 500 lines down (10 points a line).
        let units = try #require(ruler.visibleUnits(frames: [frame(card, -5_000, 15_000)], viewportHeight: 500))
        #expect(abs(units.lowerBound - 500) < 1e-9)
        #expect(abs(units.upperBound - 550) < 1e-9)
    }

    @Test("the viewport is to scale when it is tall enough")
    func viewportToScale() {
        let ruler = OverviewRuler(items: items(Array(repeating: nil, count: 10)))
        #expect(ruler.viewport(2..<6, height: 100) == Span(y: 20, height: 40))
        // A whole short list on screen fills the strip.
        #expect(ruler.viewport(0..<10, height: 100) == Span(y: 0, height: 100))
    }

    @Test("a tiny viewport is grown so it can be grabbed, and reaches both ends of the strip")
    func viewportMinimumHeight() {
        let ruler = OverviewRuler(items: items(Array(repeating: nil, count: 100_000)))
        #expect(ruler.viewport(0..<50, height: 800) == Span(y: 0, height: OverviewRuler.minimumViewportHeight))
        let bottom = ruler.viewport(99_950..<100_000, height: 800)
        #expect(bottom.height == OverviewRuler.minimumViewportHeight)
        #expect(abs(bottom.maxY - 800) < 1e-9)
        let middle = ruler.viewport(50_000..<50_050, height: 800)
        #expect(middle.y > 390 && middle.maxY < 410)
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
        #expect(ruler.item(atY: .nan, height: 100) == nil)
    }

    @Test("every unit maps to the item containing it, and every mark's middle maps back to that item")
    func roundTrip() {
        let weights = [1, 3, 1, 7, 2, 1, 1, 12, 4]
        let list = weights.enumerated().map { Item(id: UUID(), weight: $1, mark: $0.isMultiple(of: 3) ? .modified : nil) }
        let ruler = OverviewRuler(items: list)
        for (index, start) in ruler.starts.enumerated() {
            for unit in start..<(start + ruler.weights[index]) {
                #expect(ruler.target(atUnit: Double(unit))?.index == index)
            }
            let span = ruler.span(units: Double(start), Double(start + ruler.weights[index]), height: 640)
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

    @Test("dragging maps the box's top back to the list's top, the exact inverse of drawing it")
    func dragTargetInvertsViewport() throws {
        // To scale: 100 units on a 100-point strip.
        let small = OverviewRuler(items: items(Array(repeating: nil, count: 100)))
        let box = small.viewport(40..<60, height: 100)
        #expect(small.dragTarget(pointerY: 50, grabOffset: 10, viewport: box, visible: 40..<60, height: 100)
                == .init(index: 40, fraction: 0))
        #expect(small.dragTarget(pointerY: -30, grabOffset: 10, viewport: box, visible: 40..<60, height: 100)?.index == 0)
        // Past the end the top stops where the list's end is on screen.
        #expect(small.dragTarget(pointerY: 500, grabOffset: 10, viewport: box, visible: 40..<60, height: 100)?.index == 80)

        // Grown: 100k rows, 50 on screen, an 800-point strip.
        let big = OverviewRuler(items: items(Array(repeating: nil, count: 100_000)))
        for start in [0.0, 12_345, 50_000, 99_950] {
            let visible = start..<(start + 50)
            let grown = big.viewport(visible, height: 800)
            // Pressing the middle of the box and not moving stays where the list is.
            let grab = OverviewRuler.grabOffset(pressAt: grown.y + grown.height / 2, viewport: grown)
            let stay = try #require(big.dragTarget(pointerY: grown.y + grab, grabOffset: grab, viewport: grown,
                                                    visible: visible, height: 800))
            #expect(abs(Double(stay.index) - start) <= 1)
        }
        let box50 = big.viewport(50_000..<50_050, height: 800)
        let end = try #require(big.dragTarget(pointerY: 10_000, grabOffset: 6, viewport: box50,
                                               visible: 50_000..<50_050, height: 800))
        #expect(end.index == 99_950)   // the last 50 rows fill the screen
        #expect(big.dragTarget(pointerY: .nan, grabOffset: 0, viewport: box50, visible: 0..<50, height: 800) == nil)
    }

    @Test("a fraction into a tall item survives the round trip from unit to target")
    func targetFraction() {
        let list = [Item(id: UUID(), weight: 3, mark: nil), Item(id: UUID(), weight: 10, mark: nil)]
        let ruler = OverviewRuler(items: list)
        #expect(ruler.target(atUnit: 8) == .init(index: 1, fraction: 0.5))
        #expect(ruler.target(atUnit: 13) == .init(index: 1, fraction: 1))
        #expect(ruler.target(atUnit: -4) == .init(index: 0, fraction: 0))
        #expect(ruler.target(atUnit: .infinity) == nil)
        #expect(OverviewRuler(items: []).target(atUnit: 0) == nil)
    }

    // MARK: Building from a diff or merge

    @Test("a diff's rows mark added, removed, and modified lines; context and ignored rows are unmarked")
    func diffMarks() {
        let a = "one\ntwo\nthree\nfour\n"
        let b = "one\nTWO!\nthree\nfive and more\nsix\n"
        let document = LineDiff.document(a, b, options: LineMatchOptions())
        let ruler = OverviewRuler.diff(sections: document.sections, expandedGaps: [], unified: false)
        let rows = document.allRows
        // Five lines: too short to fold a gap, so every row is one unit, in order.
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
    func mergeMarks() throws {
        let base = "a\nb\nc\nd\ne\n"
        let left = "a\nB-left\nc\nd\ne!\n"
        let right = "a\nB-right\nc\nd\ne\n"
        var hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflictIndex = try #require(hunks.firstIndex { $0.isConflict })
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

extension OverviewRulerTests {
    @Test("a merge card's fraction maps to the line drawn there, below its header")
    func mergeLines() {
        var unchanged = MergeHunk(resolution: .unchanged, baseLines: [], leftLines: [], rightLines: [],
                                  chosen: (0..<100).map { "line \($0)" }, resolved: false)
        #expect(OverviewRuler.mergeLine(in: unchanged, fraction: 0) == nil)   // the card's top
        #expect(OverviewRuler.mergeLine(in: unchanged, fraction: 0.5)?.line == 50)
        #expect(OverviewRuler.mergeLine(in: unchanged, fraction: 1)?.line == 99)
        #expect(OverviewRuler.mergeLine(in: unchanged, fraction: 0.5)?.part == .chosen)

        let conflict = MergeHunk(resolution: .conflict, baseLines: ["b"], leftLines: ["l1", "l2"],
                                 rightLines: (0..<7).map { "r\($0)" }, chosen: [], resolved: false)
        // Weight 2 (header) + 7 (taller column) + 1 (buttons) = 10; the right column is taller.
        #expect(OverviewRuler.mergeLine(in: conflict, fraction: 0.15) == nil)
        let mid = OverviewRuler.mergeLine(in: conflict, fraction: 0.5)
        #expect(mid?.part == .right)
        #expect(mid?.line == 3)
        #expect(OverviewRuler.mergeLine(in: conflict, fraction: 1)?.line == 6)

        unchanged.chosen = []
        #expect(OverviewRuler.mergeLine(in: unchanged, fraction: 0.5) == nil)
    }
}

extension OverviewRulerTests {
    @Test("overlapping ticks draw conflicts last, so a faint merged change never covers one")
    func drawingOrder() {
        let cycle: [OverviewRuler.Mark?] = [.conflict, .merged, nil]
        let ruler = OverviewRuler(items: items((0..<3_000).map { cycle[$0 % cycle.count] }))
        let marks = ruler.segments(height: 400).map(\.mark)
        #expect(marks == [.merged, .conflict])

        // Far apart on a tall strip: by mark, then top to bottom.
        let sparse = OverviewRuler(items: items([.conflict, nil, .added, nil, .conflict, nil, .merged]))
        let segments = sparse.segments(height: 700)
        #expect(segments.map(\.mark) == [.merged, .added, .conflict, .conflict])
        #expect(segments[2].span.y < segments[3].span.y)
    }

    @Test("an unresolved conflict with both sides empty still counts its (empty) line")
    func emptyConflictWeight() {
        let hunk = MergeHunk(resolution: .conflict, baseLines: ["x"], leftLines: [], rightLines: [],
                             chosen: [], resolved: false)
        let ruler = OverviewRuler.merge(hunks: [hunk], lineStyleConflict: false, lineStyleID: UUID())
        #expect(ruler.totalUnits == OverviewRuler.mergeConflictHeaderLines + 1 + OverviewRuler.mergeConflictFooterLines)
    }
}

extension OverviewRulerTests {
    @Test("a row that draws part of an item counts only that part toward the viewport")
    func viewportFromSplitItem() throws {
        let before = Item(id: UUID(), weight: 10, mark: nil)
        let card = Item(id: UUID(), weight: 1_000, mark: .merged)
        let ruler = OverviewRuler(items: [before, card])
        // Rows of the card covering its units 100..<150 and 150..<200, 10 points a unit, the
        // first one half scrolled off the top.
        let frames = [OverviewRuler.ItemFrame(id: card.id, minY: -250, maxY: 250, units: 100..<150),
                      OverviewRuler.ItemFrame(id: card.id, minY: 250, maxY: 750, units: 150..<200)]
        let units = try #require(ruler.visibleUnits(frames: frames, viewportHeight: 600))
        #expect(abs(units.lowerBound - 135) < 1e-9)   // 10 + 100 + 25
        #expect(abs(units.upperBound - 195) < 1e-9)   // 10 + 150 + 35
    }

    @Test("merge Review splits long hunks into rows that cover the ruler's units exactly")
    func mergeReviewRows() {
        let unchanged = MergeHunk(resolution: .unchanged, baseLines: [], leftLines: [], rightLines: [],
                                  chosen: (0..<120).map { "u\($0)" }, resolved: false)
        let conflict = MergeHunk(resolution: .conflict, baseLines: ["b"], leftLines: (0..<90).map { "l\($0)" },
                                 rightLines: ["r"], chosen: [], resolved: false)
        let resolved = MergeHunk(resolution: .takeLeft, baseLines: [], leftLines: [], rightLines: [],
                                 chosen: (0..<101).map { "t\($0)" }, resolved: true)
        let short = MergeHunk(resolution: .takeRight, baseLines: ["x"], leftLines: [], rightLines: [],
                              chosen: [], resolved: true)
        let hunks = [unchanged, conflict, resolved, short]
        let rows = MergeReviewLayout.rows(hunks, chunkLines: 50)

        #expect(rows.map(\.hunkIndex) == [0, 0, 0, 1, 2, 2, 2, 3])
        #expect(Set(rows.map(\.id)).count == rows.count)
        // Each hunk's first row is the hunk's own id, so scrolling to a hunk finds its top.
        for (index, hunk) in hunks.enumerated() {
            #expect(rows.first { $0.hunkIndex == index }?.id == hunk.id)
        }
        // Lines tile `chosen`; a conflict draws its columns whole.
        #expect(rows.filter { $0.hunkIndex == 0 }.map(\.lines) == [0..<50, 50..<100, 100..<120])
        #expect(rows.filter { $0.hunkIndex == 2 }.map(\.lines) == [0..<50, 50..<100, 100..<101])
        #expect(rows[3].units == nil && rows[3].isFirst && rows[3].isLast)
        #expect(rows[7].units == nil && rows[7].lines == 0..<0)
        #expect(rows.filter { $0.hunkIndex == 2 }.map(\.isFirst) == [true, false, false])
        #expect(rows.filter { $0.hunkIndex == 2 }.map(\.isLast) == [false, false, true])

        // A split hunk's rows tile its ruler item, the header counted in the first.
        let ruler = OverviewRuler.merge(hunks: hunks, lineStyleConflict: false, lineStyleID: UUID())
        for index in [0, 2] {
            let parts = rows.filter { $0.hunkIndex == index }.compactMap(\.units)
            #expect(parts.first?.lowerBound == 0)
            #expect(parts.last?.upperBound == Double(ruler.weights[index]))
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        }

        // A line's row, for scrolling it into the lazy list.
        #expect(MergeReviewLayout.rowID(hunk: unchanged.id, part: .chosen, line: 0, chunkLines: 50) == unchanged.id)
        #expect(MergeReviewLayout.rowID(hunk: unchanged.id, part: .chosen, line: 49, chunkLines: 50) == unchanged.id)
        #expect(MergeReviewLayout.rowID(hunk: unchanged.id, part: .chosen, line: 50, chunkLines: 50) == rows[1].id)
        #expect(MergeReviewLayout.rowID(hunk: unchanged.id, part: .chosen, line: 119, chunkLines: 50) == rows[2].id)
        #expect(MergeReviewLayout.rowID(hunk: conflict.id, part: .left, line: 80, chunkLines: 50) == conflict.id)
        // Stable across calls, so a row keeps its identity from one render to the next.
        #expect(MergeReviewLayout.rows(hunks, chunkLines: 50) == rows)
    }

    @Test("a 10,000-line merge with one conflict is a few hundred rows, none longer than a chunk")
    func largeMergeRows() {
        var base = (0..<10_000).map { "line \($0)" }
        var left = base, right = base
        left[5_000] = "left"
        right[5_000] = "right"
        base.append("")
        left.append("")
        right.append("")
        let hunks = ThreeWayMerge.merge(base: base.joined(separator: "\n"), left: left.joined(separator: "\n"),
                                        right: right.joined(separator: "\n"))
        #expect(hunks.contains { $0.isConflict })
        let rows = MergeReviewLayout.rows(hunks)
        #expect(rows.allSatisfy { $0.lines.count <= MergeReviewLayout.chunkLines })
        #expect(rows.count <= 10_000 / MergeReviewLayout.chunkLines + 2 * hunks.count)
        #expect(rows.reduce(0) { $0 + $1.lines.count } == hunks.filter { !($0.isConflict && !$0.resolved) }
                    .reduce(0) { $0 + $1.chosen.count })
    }

    @Test("with Show Base, a conflict card is as tall as its tallest column, Base included")
    func mergeWithBase() {
        let conflict = MergeHunk(resolution: .conflict, baseLines: (0..<9).map { "b\($0)" },
                                 leftLines: ["l1", "l2"], rightLines: (0..<7).map { "r\($0)" },
                                 chosen: [], resolved: false)
        let id = UUID()
        let header = OverviewRuler.mergeConflictHeaderLines, footer = OverviewRuler.mergeConflictFooterLines
        #expect(OverviewRuler.merge(hunks: [conflict], lineStyleConflict: false, lineStyleID: id).totalUnits
                    == header + 7 + footer)
        #expect(OverviewRuler.merge(hunks: [conflict], lineStyleConflict: false, lineStyleID: id,
                                    showBase: true).totalUnits == header + 9 + footer)

        // Weight 2 + 9 + 1 = 12: the middle of the card is a Base line.
        let mid = OverviewRuler.mergeLine(in: conflict, fraction: 0.5, showBase: true)
        #expect(mid?.part == .base)
        #expect(mid?.line == 4)
        #expect(OverviewRuler.mergeLine(in: conflict, fraction: 0.5)?.part == .right)

        // A shorter Base leaves the taller side as the target.
        var shortBase = conflict
        shortBase.baseLines = ["b"]
        #expect(OverviewRuler.mergeLine(in: shortBase, fraction: 0.5, showBase: true)?.part == .right)
    }
}
