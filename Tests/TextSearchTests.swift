import Testing
import Foundation
@testable import Differentialis

@Suite("Find and Go to Line")
struct TextSearchTests {
    @Test("finds every non-overlapping occurrence, case-insensitively by default")
    func caseInsensitiveRanges() {
        #expect(TextSearch.ranges(of: "ab", in: "Ab xAB ab", caseSensitive: false) == [0..<2, 4..<6, 7..<9])
        #expect(TextSearch.ranges(of: "aa", in: "aaaa", caseSensitive: false) == [0..<2, 2..<4])
        #expect(TextSearch.ranges(of: "ab", in: "Ab xAB ab", caseSensitive: true) == [7..<9])
    }

    @Test("an empty query or line matches nothing")
    func emptyInputs() {
        #expect(TextSearch.ranges(of: "", in: "text", caseSensitive: false).isEmpty)
        #expect(TextSearch.ranges(of: "x", in: "", caseSensitive: false).isEmpty)
        #expect(TextSearch.matches(of: "", in: LineDiff.document("a", "b").allRows, options: .init()).isEmpty)
    }

    @Test("ranges count Characters, so matches after emoji and combining marks line up with the drawn text")
    func characterOffsets() {
        #expect(TextSearch.ranges(of: "ok", in: "👍🏽 ok", caseSensitive: false) == [2..<4])
        #expect(TextSearch.ranges(of: "x", in: "e\u{301}x🇫🇷x", caseSensitive: false) == [1..<2, 3..<4])
        // A decomposed é is one Character, not an "e" with something after it.
        #expect(TextSearch.ranges(of: "e", in: "e\u{301}", caseSensitive: false).isEmpty)
    }

    @Test("diff matches come in display order, A before B within a row")
    func diffMatchOrder() {
        let rows = LineDiff.document("let value = 1\nkeep\n", "let value = 2\nkeep\nvalue\n").allRows
        let matches = TextSearch.matches(of: "value", in: rows, options: .init())
        #expect(matches.map(\.side) == [.left, .right, .right])
        #expect(matches.map(\.range) == [4..<9, 4..<9, 0..<5])
        // The first two matches are the two halves of the one modified row.
        #expect(matches[0].rowID == matches[1].rowID)
        #expect(matches[2].rowID != matches[0].rowID)
    }

    @Test("the unified layout searches an unchanged row once, as it draws it")
    func unifiedSearchesContextOnce() {
        let rows = LineDiff.document("same x\nold x\n", "same x\nnew x\n").allRows
        let split = TextSearch.matches(of: "same", in: rows, options: .init())
        let unified = TextSearch.matches(of: "same", in: rows, options: .init(), unified: true)
        #expect(split.map(\.side) == [.left, .right])
        #expect(unified.map(\.side) == [.left])
        // Changed rows still show both sides in unified.
        #expect(TextSearch.matches(of: "x", in: rows, options: .init(), unified: true).count == 3)
    }

    @Test("unified searches both spellings of a row matched only by ignoring case")
    func unifiedSearchesIgnoredRowsBothSides() {
        let rows = LineDiff.document("Foo\nend A\n", "foo\nend B\n",
                                     options: LineMatchOptions(ignoreCase: true)).allRows
        let matches = TextSearch.matches(of: "foo", in: rows, options: .init(), unified: true)
        #expect(matches.map(\.side) == [.left, .right])
    }

    @Test("changed lines only skips unchanged context on both sides")
    func changedOnly() {
        let rows = LineDiff.document("same x\nold x\n", "same x\nnew x\n").allRows
        let all = TextSearch.matches(of: "x", in: rows, options: .init())
        let changed = TextSearch.matches(of: "x", in: rows, options: .init(changedLinesOnly: true))
        #expect(all.count == 4)
        #expect(changed.count == 2)
        #expect(Set(changed.map(\.rowID)).count == 1)
    }

    @Test("rows hidden in a collapsed gap are still searched")
    func searchesCollapsedRows() {
        let context = (1...40).map { "line \($0)" }
        let a = (context + ["end A"]).joined(separator: "\n")
        let b = (context + ["end B"]).joined(separator: "\n")
        let document = LineDiff.document(a, b)
        #expect(document.sections.contains { if case .gap = $0 { true } else { false } })
        let matches = TextSearch.matches(of: "line 5", in: document.allRows, options: .init())
        // "line 5" appears in line 5 and lines 50+ don't exist, so one row, both sides.
        #expect(matches.count == 2)
        let hidden = document.sections.flatMap { section -> [UUID] in
            if case .gap(_, _, let rows) = section { return rows.map(\.id) } else { return [] }
        }
        #expect(hidden.contains(matches[0].rowID))
    }

    @Test("after Take Both on an NFC/NFD conflict, a right-side line follows the left lines")
    func takeBothKeepsDistinctNormalizations() throws {
        var hunks = ThreeWayMerge.merge(base: "x", left: "caf\u{E9}", right: "cafe\u{301}")
        let conflict = try #require(hunks.firstIndex { $0.isConflict })
        let anchor = TextSearch.ReviewAnchor(hunk: hunks[conflict].id, part: .right, line: 0)
        hunks[conflict].choose(.takeBoth)
        #expect(hunks[conflict].chosen.count == 2)
        #expect(TextSearch.reviewPosition(of: anchor, in: hunks) == 1)
    }

    @Test("after an auto-merge, a Left or Right line maps to the same merged line")
    func autoMergeKeepsLinePositions() throws {
        var hunks = ThreeWayMerge.merge(base: "a b c\nd e f", left: "A b c\nD e f", right: "a b C\nd e F")
        let conflict = try #require(hunks.firstIndex { $0.isConflict })
        let anchor = TextSearch.ReviewAnchor(hunk: hunks[conflict].id, part: .right, line: 1)
        hunks[conflict].choose(.autoMerged)
        #expect(hunks[conflict].chosen == ["A b C", "D e F"])
        #expect(TextSearch.reviewPosition(of: anchor, in: hunks) == 1)
    }

    @Test("searches past the limit keep exactly the limit and say there are more")
    func truncatesAtLimit() {
        let over = Array(0...TextSearch.matchLimit)   // limit + 1, as views search
        let (kept, hasMore) = TextSearch.truncated(over)
        #expect(kept.count == TextSearch.matchLimit && hasMore)
        let exact = TextSearch.truncated(Array(0..<TextSearch.matchLimit))
        #expect(exact.matches.count == TextSearch.matchLimit && !exact.hasMore)
    }

    @Test("the count label never shows the same position twice at the limit")
    func countLabel() {
        let limit = TextSearch.matchLimit
        #expect(TextSearch.countLabel(query: "", matchCount: 0, hasMore: false, currentIndex: nil) == "")
        #expect(TextSearch.countLabel(query: "x", matchCount: 0, hasMore: false, currentIndex: nil) == "No matches")
        #expect(TextSearch.countLabel(query: "x", matchCount: 1, hasMore: false, currentIndex: nil) == "1 match")
        #expect(TextSearch.countLabel(query: "x", matchCount: 3, hasMore: false, currentIndex: 1) == "2 of 3")
        let total = "\(limit.formatted())+"
        #expect(TextSearch.countLabel(query: "x", matchCount: limit, hasMore: true, currentIndex: nil)
                == "\(total) matches")
        let last = TextSearch.countLabel(query: "x", matchCount: limit, hasMore: true, currentIndex: limit - 1)
        let previous = TextSearch.countLabel(query: "x", matchCount: limit, hasMore: true, currentIndex: limit - 2)
        #expect(last == "\(limit.formatted()) of \(total)")
        #expect(last != previous)
    }

    @Test("Find Next/Previous from a closed bar steps from the anchor in its direction")
    func entryIndex() {
        let positions = [2, 5, 9]
        func entry(_ anchor: Int?, _ delta: Int) -> Int? {
            TextSearch.entryIndex(of: positions, at: anchor, stepping: delta) { $0 }
        }
        #expect(entry(nil, 1) == 0 && entry(nil, -1) == 2)
        #expect(entry(5, 1) == 1)     // at or after
        #expect(entry(5, -1) == 0)    // strictly before
        #expect(entry(6, -1) == 1)
        #expect(entry(10, 1) == 0)    // wraps to the first
        #expect(entry(0, -1) == 2)    // wraps to the last
        #expect(TextSearch.entryIndex(of: [Int](), at: 3, stepping: 1) { $0 } == nil)
    }

    @Test("merge Review matches follow what Review shows for each hunk")
    func mergeMatches() {
        let base = "keep\nvalue = 0\ntail\n"
        let left = "keep\nvalue = 1\ntail\n"
        let right = "keep\nvalue = 2\ntail\n"
        var hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflictIndex = try! #require(hunks.firstIndex { $0.isConflict })

        let unresolved = TextSearch.matches(of: "value", in: hunks, options: .init())
        #expect(unresolved.map(\.part) == [.left, .right])

        let context = TextSearch.matches(of: "keep", in: hunks, options: .init())
        #expect(context.map(\.part) == [.chosen])
        #expect(TextSearch.matches(of: "keep", in: hunks, options: .init(changedLinesOnly: true)).isEmpty)

        hunks[conflictIndex].choose(.takeRight)
        let resolved = TextSearch.matches(of: "value", in: hunks, options: .init())
        #expect(resolved.count == 1)
        #expect(resolved[0].part == .chosen)
        #expect(resolved[0].hunkID == hunks[conflictIndex].id)
    }

    @Test("with Show Base, Find searches a conflict's Base column between Left and Right")
    func mergeMatchesWithBase() throws {
        let base = "keep\nvalue = 0\ntail\n"
        let left = "keep\nvalue = 1\ntail\n"
        let right = "keep\nvalue = 2\ntail\n"
        var hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflictIndex = try #require(hunks.firstIndex { $0.isConflict })

        let hidden = TextSearch.matches(of: "value", in: hunks, options: .init())
        #expect(hidden.map(\.part) == [.left, .right])
        let shown = TextSearch.matches(of: "value", in: hunks, options: .init(), showBase: true)
        #expect(shown.map(\.part) == [.left, .base, .right])
        // Positions count Base's line too, in the order the card draws the columns.
        #expect(shown.map(\.position) == [1, 2, 3])
        #expect(TextSearch.matches(of: "= 0", in: hunks, options: .init()).isEmpty)

        // The hunk after the conflict starts one line later with Base shown.
        let tail = hunks[conflictIndex + 1].id
        #expect(TextSearch.reviewLinePositions(of: hunks)[tail] == 3)
        #expect(TextSearch.reviewLinePositions(of: hunks, showBase: true)[tail] == 4)

        hunks[conflictIndex].choose(.takeBase)
        #expect(TextSearch.matches(of: "value", in: hunks, options: .init(), showBase: true).map(\.part) == [.chosen])
    }

    @Test("a Find match in Base follows its line when Base is taken, else goes to the hunk's top")
    func baseAnchorAfterResolve() throws {
        let base = "keep\nb1\nb2 value\ntail\n"
        let left = "keep\nl1\ntail\n"
        let right = "keep\nr1\nr2\ntail\n"
        var hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflictIndex = try #require(hunks.firstIndex { $0.isConflict })
        let match = try #require(TextSearch.matches(of: "value", in: hunks, options: .init(), showBase: true).first)
        #expect(match.part == .base)
        #expect(match.line == 1)
        // keep · l1 · b1 · b2 value: the match is Review's fourth line.
        #expect(match.position == 3)
        let anchor = TextSearch.reviewAnchor(for: match)
        #expect(TextSearch.reviewPosition(of: anchor, in: hunks, showBase: true) == 3)

        hunks[conflictIndex].choose(.takeBase)
        // keep · b1 · b2 value: the line it was on, not the hunk's first.
        #expect(TextSearch.reviewPosition(of: anchor, in: hunks, showBase: true) == 2)
        hunks[conflictIndex].choose(.takeRight)
        #expect(TextSearch.reviewPosition(of: anchor, in: hunks, showBase: true) == 1)
    }

    @Test("matches stop at the limit, so a one-letter search on a huge file stays bounded")
    func limit() {
        let rows = LineDiff.document(String(repeating: "aaaa\n", count: 10), "b").allRows
        #expect(TextSearch.matches(of: "a", in: rows, options: .init(), limit: 7).count == 7)
        let hunks = ThreeWayMerge.merge(base: "aaaa\naaaa\n", left: "aaaa\naaaa\n", right: "aaaa\naaaa\n")
        #expect(TextSearch.matches(of: "a", in: hunks, options: .init(), limit: 5).count == 5)
    }

    @Test("a new search starts at the first match at or after the anchor, wrapping to the first")
    func startIndex() {
        let positions = [2, 2, 5, 9]
        #expect(TextSearch.startIndex(of: positions, at: nil) { $0 } == 0)
        #expect(TextSearch.startIndex(of: positions, at: 3) { $0 } == 2)
        #expect(TextSearch.startIndex(of: positions, at: 2) { $0 } == 0)
        #expect(TextSearch.startIndex(of: positions, at: 10) { $0 } == 0)
        #expect(TextSearch.startIndex(of: [Int](), at: 1) { $0 } == nil)
    }

    @Test("merge match positions count Review lines, so two matches in one hunk are ordered apart")
    func mergePositions() {
        let base = "a\nfoo 1\nb\nc\nfoo 2\nz\n"
        let left = "a\nfoo 1\nb\nc\nfoo 2\nLEFT\n"
        let right = "a\nfoo 1\nb\nc\nfoo 2\nRIGHT\n"
        let hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        let matches = TextSearch.matches(of: "foo", in: hunks, options: .init())
        #expect(matches.count == 2)
        #expect(matches[0].hunkID == matches[1].hunkID)
        #expect(matches.map(\.position) == [1, 4])
        // A position between the two lines starts at the second match, not the hunk's first.
        #expect(TextSearch.startIndex(of: matches, at: 2) { $0.position } == 1)
        let starts = TextSearch.reviewLinePositions(of: hunks)
        #expect(starts[hunks[0].id] == 0)
        let conflict = try! #require(hunks.first { $0.isConflict })
        #expect(starts[conflict.id] == 5)
        // Skipping unchanged hunks for "changed lines only" doesn't shift later positions.
        let changed = TextSearch.matches(of: "RIGHT", in: hunks, options: .init(changedLinesOnly: true))
        #expect(changed.map(\.position) == [6])
    }

    @Test("a merge Find anchor survives resolving a hunk above it or the conflict it is in")
    func reviewAnchorSurvivesResolve() {
        let base = "x\nkeep\nfoo z\n"
        let left = "foo a\nL2\nL3\nL4\nL5\nkeep\nfoo z\n"
        let right = "R1\nfoo b\nR3\nR4\nR5\nkeep\nfoo z\n"
        let original = ThreeWayMerge.merge(base: base, left: left, right: right)
        let conflict = try! #require(original.firstIndex { $0.isConflict })
        let before = TextSearch.matches(of: "foo", in: original, options: .init())
        let fooB = try! #require(before.firstIndex { $0.part == .right })
        let fooZ = try! #require(before.firstIndex { $0.part == .chosen })

        func current(after resolution: MergeResolution, anchoredAt index: Int) -> String? {
            var hunks = original
            hunks[conflict].choose(resolution)
            let matches = TextSearch.matches(of: "foo", in: hunks, options: .init())
            let anchor = TextSearch.reviewAnchor(for: before[index])
            guard let start = TextSearch.startIndex(of: matches, at: TextSearch.reviewPosition(of: anchor, in: hunks),
                                                    position: { $0.position }) else { return nil }
            let match = matches[start]
            let hunk = hunks.first { $0.id == match.hunkID }!
            let lines = TextSearch.reviewParts(of: hunk).first { $0.part == match.part }!.lines
            return lines[match.line]
        }
        // A match in the resolved conflict stays current when its side is kept…
        #expect(current(after: .takeRight, anchoredAt: fooB) == "foo b")
        #expect(current(after: .takeBoth, anchoredAt: fooB) == "foo b")
        let fooA = try! #require(before.firstIndex { $0.part == .left })
        #expect(current(after: .takeBothRightFirst, anchoredAt: fooB) == "foo b")
        #expect(current(after: .takeBothRightFirst, anchoredAt: fooA) == "foo a")
        // …and a match below the conflict stays current although the conflict now draws fewer lines.
        #expect(current(after: .takeRight, anchoredAt: fooZ) == "foo z")
        #expect(current(after: .takeLeft, anchoredAt: fooZ) == "foo z")
        #expect(TextSearch.reviewPosition(of: .init(hunk: UUID(), part: .chosen, line: 0), in: original) == nil)
    }

    @Test("stepping wraps at both ends and starts at the first or last match")
    func stepping() {
        #expect(TextSearch.step(from: nil, by: 1, count: 3) == 0)
        #expect(TextSearch.step(from: nil, by: -1, count: 3) == 2)
        #expect(TextSearch.step(from: 2, by: 1, count: 3) == 0)
        #expect(TextSearch.step(from: 0, by: -1, count: 3) == 2)
        #expect(TextSearch.step(from: 1, by: 1, count: 3) == 2)
        #expect(TextSearch.step(from: 0, by: 1, count: 0) == nil)
    }

    @Test("Go to Line finds the row for a line on either side, clamping out-of-range lines")
    func goToLineRows() {
        // A: a b c d   B: a x b d e  →  rows: a, +x, b, -c, d, +e
        let rows = LineDiff.document("a\nb\nc\nd\n", "a\nx\nb\nd\ne\n").allRows
        func text(_ id: UUID?, _ side: DiffSide) -> String? {
            guard let row = rows.first(where: { $0.id == id }) else { return nil }
            return side == .left ? row.leftText : row.rightText
        }
        #expect(text(TextSearch.row(forLine: 3, side: .left, in: rows), .left) == "c")
        #expect(text(TextSearch.row(forLine: 2, side: .right, in: rows), .right) == "x")
        #expect(text(TextSearch.row(forLine: 5, side: .right, in: rows), .right) == "e")
        #expect(text(TextSearch.row(forLine: 99, side: .left, in: rows), .left) == "d")
        #expect(text(TextSearch.row(forLine: 0, side: .left, in: rows), .left) == "a")
        #expect(TextSearch.row(forLine: 1, side: .left, in: []) == nil)
    }

    @Test("Go to Line selects a whole line without its terminator, for LF, CRLF, and CR")
    func goToLineUTF16() {
        let text = "one\r\ntwo\nthree\rfour"
        #expect(TextSearch.utf16Range(ofLine: 1, in: text) == NSRange(location: 0, length: 3))
        #expect(TextSearch.utf16Range(ofLine: 2, in: text) == NSRange(location: 5, length: 3))
        #expect(TextSearch.utf16Range(ofLine: 3, in: text) == NSRange(location: 9, length: 5))
        #expect(TextSearch.utf16Range(ofLine: 4, in: text) == NSRange(location: 15, length: 4))
        #expect(TextSearch.utf16Range(ofLine: 9, in: text) == NSRange(location: 15, length: 4))
        #expect(TextSearch.utf16Range(ofLine: 0, in: text) == NSRange(location: 0, length: 3))
    }

    @Test("Go to Line counts UTF-16 units and treats a final newline as ending the last line")
    func goToLineEdges() {
        #expect(TextSearch.utf16Range(ofLine: 2, in: "😀\nb\n") == NSRange(location: 3, length: 1))
        #expect(TextSearch.utf16Range(ofLine: 5, in: "a\nb\n") == NSRange(location: 2, length: 1))
        #expect(TextSearch.utf16Range(ofLine: 1, in: "") == NSRange(location: 0, length: 0))
        #expect(TextSearch.utf16Range(ofLine: 2, in: "a\n\nc") == NSRange(location: 2, length: 0))
    }
}
