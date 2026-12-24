import Testing
import Foundation
@testable import Differentialis

@Suite("Myers diff")
struct MyersDiffTests {
    @Test("identical sequences produce only equals")
    func identical() {
        let edits = myersDiff(["a", "b", "c"], ["a", "b", "c"])
        #expect(edits.allSatisfy { if case .equal = $0 { return true } else { return false } })
        #expect(edits.count == 3)
    }

    @Test("insertion is detected")
    func insertion() {
        let edits = myersDiff(["a", "c"], ["a", "b", "c"])
        let inserts = edits.filter { if case .insert = $0 { return true } else { return false } }
        #expect(inserts.count == 1)
    }

    @Test("deletion is detected")
    func deletion() {
        let edits = myersDiff(["a", "b", "c"], ["a", "c"])
        let deletes = edits.filter { if case .delete = $0 { return true } else { return false } }
        #expect(deletes.count == 1)
    }

    @Test("empty inputs")
    func empties() {
        #expect(myersDiff([Int](), [Int]()).isEmpty)
        #expect(myersDiff([1, 2], []).count == 2)
        #expect(myersDiff([], [1, 2, 3]).count == 3)
    }

    /// Rebuild both sides from the edit script — the core invariant of any correct diff. Exercises
    /// the prefix/suffix trimming and band-based backtrack across many random inputs.
    private func reconstructs(_ a: [Int], _ b: [Int]) -> Bool {
        let edits = myersDiff(a, b)
        var fromA: [Int] = [], fromB: [Int] = []
        for edit in edits {
            switch edit {
            case let .equal(i, j): fromA.append(a[i]); fromB.append(b[j])
            case let .delete(i): fromA.append(a[i])
            case let .insert(j): fromB.append(b[j])
            }
        }
        return fromA == a && fromB == b
    }

    @Test("edit script reconstructs both sides (shared prefix/suffix)")
    func reconstruction() {
        #expect(reconstructs([1, 2, 3, 4, 5], [1, 2, 9, 4, 5]))       // middle change
        #expect(reconstructs([1, 2, 3], [1, 2, 3, 4, 5]))            // suffix insert
        #expect(reconstructs([0, 1, 2, 3], [1, 2, 3]))               // prefix delete
        #expect(reconstructs([1, 1, 1, 1], [1, 1]))                  // repeats
        #expect(reconstructs([], []))
        #expect(reconstructs([5], [5]))
    }

    @Test("randomized reconstruction")
    func randomizedReconstruction() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let a = (0..<Int.random(in: 0...40, using: &rng)).map { _ in Int.random(in: 0...5, using: &rng) }
            let b = (0..<Int.random(in: 0...40, using: &rng)).map { _ in Int.random(in: 0...5, using: &rng) }
            #expect(reconstructs(a, b), "failed for \(a) / \(b)")
        }
    }

    @Test("more edits than one search explores still match the unchanged lines around them")
    func overBudgetEditsStaySeparate() {
        // 2,100 edited lines need an edit distance of 4,200, past the 4,096 budget.
        let a = Array(0..<12_600)
        let b = a.map { $0 % 6 == 1 ? -$0 : $0 }
        let edits = myersDiff(a, b)
        #expect(edits.filter { if case .equal = $0 { return true } else { return false } }.count == 10_500)
        #expect(reconstructs(a, b))
    }

    @Test("over-budget inputs with repeats, moves, and few unique elements stay valid")
    func overBudgetReconstruction() {
        let a = Array(0..<6_000)
        #expect(reconstructs(a, a.reversed()))
        #expect(reconstructs(a, a.shuffled()))
        // Nothing unique to split at: a block replacement.
        #expect(reconstructs(a.map { $0 % 7 == 0 ? 0 : -1 - $0 % 40 }, a.map { $0 % 5 + 1 }))
        // Unique elements amid text that differs throughout.
        #expect(reconstructs(a.map { $0 % 1_000 == 0 ? $0 : -$0 - 1 }, a.map { $0 % 1_000 == 0 ? $0 : $0 + 10_000 }))
    }

    @Test("edits in repetitive data after an over-budget stretch stay separate")
    func overBudgetRepetitiveData() {
        // 2,250 edited lines among unique ones exceed the budget; the records after them share no
        // unique line, so their 300 edits need more than the least a part may explore.
        let unique = Array(0..<9_000)
        let records = (0..<2_000).flatMap { [-1, -10 - $0 % 50, -100 - ($0 * 7) % 50, -2] }
        var edited = unique.map { $0 % 4 == 1 ? $0 + 100_000 : $0 } + records
        for record in stride(from: 0, to: 1_800, by: 6) { edited[9_000 + record * 4 + 1] = -200 - record % 9 }
        let edits = myersDiff(unique + records, edited)
        let equal = edits.filter { if case .equal = $0 { return true } else { return false } }.count
        #expect(equal == 17_000 - 2_250 - 300)
        #expect(reconstructs(unique + records, edited))
    }

    @Test("a rewritten file with many unchanged section headers matches the headers")
    func rewrittenSections() {
        // Each section differs throughout, so its search is hopeless.
        let a = (0..<20_000).map { $0 % 1_000 == 0 ? $0 : -$0 - 1 }
        let b = (0..<20_000).map { $0 % 1_000 == 0 ? $0 : $0 + 100_000 }
        let edits = myersDiff(a, b)
        #expect(edits.filter { if case .equal = $0 { return true } else { return false } }.count == 20)
        #expect(reconstructs(a, b))
    }

    @Test("a merge with thousands of edits on one side has no conflict with a separate edit")
    func overBudgetMerge() {
        let base = (0..<8_400).map { "line \($0)" }
        var left = base
        for index in stride(from: 1, to: base.count, by: 4) { left[index] = "left \(index)" }
        var right = base
        right[4_002] = "right"
        let hunks = ThreeWayMerge.merge(base: base.joined(separator: "\n"), left: left.joined(separator: "\n"),
                                        right: right.joined(separator: "\n"))
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        var expected = left
        expected[4_002] = "right"
        #expect(ThreeWayMerge.mergedText(hunks) == expected.joined(separator: "\n"))
    }

    @Test("large dissimilar inputs stay valid and bounded")
    func largeDissimilar() {
        // Two wholly-dissimilar 20k-element sequences. Before the budget/band fix this allocated
        // gigabytes; now it degrades to a block replace and still reconstructs correctly.
        let a = (0..<20_000).map { $0 }
        let b = (0..<20_000).map { $0 + 1_000_000 }
        let edits = myersDiff(a, b)
        var fromA: [Int] = [], fromB: [Int] = []
        for edit in edits {
            switch edit {
            case let .equal(i, j): fromA.append(a[i]); fromB.append(b[j])
            case let .delete(i): fromA.append(a[i])
            case let .insert(j): fromB.append(b[j])
            }
        }
        #expect(fromA == a)
        #expect(fromB == b)
    }
}

extension MyersDiffTests {
    private func isBlockReplacement(_ edits: [Edit], _ aCount: Int, _ bCount: Int) -> Bool {
        edits.filter { if case .delete = $0 { return true } else { return false } }.count == aCount
            && edits.filter { if case .insert = $0 { return true } else { return false } }.count == bCount
    }

    @Test("a small edit in a 500k-line pair is found exactly")
    func hugeInputSmallEdit() {
        // `v` used to be sized by n + m (millions of entries here); it now spans the edit budget.
        var a = (0..<500_000).map { $0 }
        var b = a
        a[250_000] = -1
        b.insert(-2, at: 400_000)
        let edits = myersDiff(a, b)
        #expect(edits.filter { if case .equal = $0 { return false } else { return true } }.count == 3)
        #expect(edits.count == 500_002)
        // The search's working array spans the edit budget, not the inputs' length.
        #expect(myersWorkingSize(500_000, 500_001) == 2 * 4_096 + 1)
        #expect(myersWorkingSize(3, 2) == 11)
    }

    @Test("cancelling an offMainCancellable caller stops its diff; offMain work still finishes")
    func offMainCancellation() async {
        let a = Array(1...1_501)
        let b = a.map { $0.isMultiple(of: 2) ? $0 : -$0 }
        let cancellable = Task {
            while !Task.isCancelled { await Task.yield() }
            return await offMainCancellable { myersDiff(a, b) }
        }
        cancellable.cancel()
        #expect(isBlockReplacement(await cancellable.value, a.count, b.count))

        // A merge load runs on plain offMain: its diff must finish even if its caller is gone.
        let plain = Task {
            while !Task.isCancelled { await Task.yield() }
            return await offMain { myersDiff(a, b) }
        }
        plain.cancel()
        #expect(await plain.value == myersDiff(a, b))
    }

    @Test("a cancelled diff that opted in stops and degrades to a valid block replacement")
    func cancelledDiffStops() async {
        // Within the edit budget, so only the cancel can make it give up: uncancelled, every
        // other element matches.
        // The first and last elements differ, so prefix/suffix trimming leaves the whole range.
        let a = Array(1...1_501)
        let b = a.map { $0.isMultiple(of: 2) ? $0 : -$0 }
        #expect(!isBlockReplacement(myersDiff(a, b), a.count, b.count))
        let task = Task.detached {
            // Wait for the cancel so the diff starts cancelled.
            while !Task.isCancelled { await Task.yield() }
            return DiffCancellation.$enabled.withValue(true) { myersDiff(a, b) }
        }
        task.cancel()
        let edits = await task.value
        #expect(isBlockReplacement(edits, a.count, b.count))
        #expect(edits.count == a.count + b.count)
    }

    @Test("a cancelled diff that didn't opt in still runs to the minimal result")
    func cancelledDiffWithoutOptInFinishes() async {
        // A merge load keeps its result even when the view that started it goes away.
        let a = ["x", "a", "b", "c", "y"]
        let b = ["a", "b", "z", "c"]
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return myersDiff(a, b)
        }
        task.cancel()
        let edits = await task.value
        #expect(edits.filter { if case .equal = $0 { return true } else { return false } }.count == 3)
        #expect(edits == myersDiff(a, b))
    }

    @Test("an uncancelled diff inside the opt-in is unchanged")
    func optInWithoutCancel() {
        let a = (0..<200).map { $0 % 7 }
        let b = (0..<180).map { ($0 * 3) % 7 }
        let plain = myersDiff(a, b)
        let optedIn = DiffCancellation.$enabled.withValue(true) { myersDiff(a, b) }
        #expect(plain == optedIn)
    }
}

@Suite("Character diff")
struct CharDiffTests {
    @Test("combined result gives highlights and similarity in one pass")
    func combined() {
        let result = charDiff("color = red", "color = blue")
        #expect(!result.left.isEmpty)
        #expect(!result.right.isEmpty)
        #expect(result.similarity > 0.25 && result.similarity < 1)
    }

    @Test("identical strings are fully similar with no highlights")
    func identical() {
        let result = charDiff("same", "same")
        #expect(result.left.isEmpty && result.right.isEmpty)
        #expect(result.similarity == 1)
    }

    @Test("very long lines skip char diff but still score similarity")
    func longLines() {
        let a = String(repeating: "x", count: CharDiff.maxLineLength + 500)
        let b = a + "y"
        let result = charDiff(a, b)
        #expect(result.left.isEmpty && result.right.isEmpty)   // highlighting skipped
        #expect(result.similarity > 0.9)                       // but still recognized as similar
    }
}

@Suite("Line diff")
struct LineDiffTests {
    @Test("counts insertions and deletions")
    func stats() {
        let a = "one\ntwo\nthree"
        let b = "one\nTWO\nthree\nfour"
        let doc = LineDiff.document(a, b)
        #expect(!doc.isIdentical)
        #expect(doc.stats.modifications == 1)   // two -> TWO
        #expect(doc.stats.insertions == 1)      // + four
    }

    @Test("identical text reports no changes")
    func identical() {
        let doc = LineDiff.document("alpha\nbeta", "alpha\nbeta")
        #expect(doc.isIdentical)
        #expect(doc.stats.totalChanges == 0)
    }

    @Test("trailing newline does not create a phantom blank row")
    func trailingNewline() {
        // "a\nb\n" is two lines, not three — the final newline must not show as a numbered blank.
        #expect(LineDiff.split("a\nb\n") == ["a", "b"])
        #expect(LineDiff.split("a\nb") == ["a", "b"])
        #expect(LineDiff.split("") == [""])
        #expect(LineDiff.split("a\n\n") == ["a", ""])   // genuine blank line before EOF is kept
        #expect(LineDiff.split("a\r\nb\rc\n\rd\r") == ["a", "b", "c", "", "d"])
        let doc = LineDiff.document("a\nb\n", "a\nb\n")
        #expect(doc.isIdentical)
        #expect(doc.allRows.count == 2)
    }

    @Test("intra-line highlights are produced for similar lines")
    func highlights() {
        let doc = LineDiff.document("color = red", "color = blue")
        let modified = doc.allRows.first { $0.kind == .modified }
        #expect(modified != nil)
        #expect(!(modified?.rightHighlights.isEmpty ?? true))
    }

    @Test("dissimilar adjacent lines stay a deletion and insertion")
    func dissimilarLines() {
        let doc = LineDiff.document("apple", "zzzzz")
        #expect(doc.allRows.map(\.kind) == [.deleted, .inserted])
        #expect(doc.stats.deletions == 1)
        #expect(doc.stats.insertions == 1)
        #expect(doc.stats.modifications == 0)
    }

    @Test("whitespace policies ignore only the requested differences")
    func whitespacePolicies() {
        let edgeOnly = LineDiff.document("  value  ", "value", whitespace: .trimEdges)
        #expect(edgeOnly.isIdentical)
        #expect(edgeOnly.allRows.first?.leftText == "  value  ")
        #expect(edgeOnly.allRows.first?.rightText == "value")

        let internalSpacing = LineDiff.document("let value = 1", "letvalue=1",
                                                whitespace: .trimEdges)
        #expect(!internalSpacing.isIdentical)
        #expect(LineDiff.document("let value = 1", "letvalue=1",
                                  whitespace: .ignoreAll).isIdentical)
        #expect(!LineDiff.document("a b", "ab", whitespace: .significant).isIdentical)
    }

    @Test("ignore case matches lines that differ only in letter case")
    func ignoreCase() {
        let options = LineMatchOptions(ignoreCase: true)
        let doc = LineDiff.document("SELECT * FROM users\nWHERE id = 1", "select * from users\nwhere id = 1",
                                    options: options)
        #expect(doc.isIdentical)
        // The original text is still shown on both sides.
        #expect(doc.allRows.first?.leftText == "SELECT * FROM users")
        #expect(doc.allRows.first?.rightText == "select * from users")
        // A match only because case is ignored is flagged so views can dim it.
        #expect(doc.allRows.allSatisfy { $0.isIgnored })
        #expect(!LineDiff.document("same", "same", options: options).allRows[0].isIgnored)

        // Case folding, not just lowercasing.
        #expect(LineDiff.document("STRASSE", "straße", options: options).isIdentical)
        #expect(LineDiff.document("ΟΔΟΣ", "οδος", options: options).isIdentical)

        // Case is the only thing relaxed: other edits still count, and only they are highlighted.
        let changed = LineDiff.document("SELECT a\nFROM t", "select b\nfrom t", options: options)
        #expect(changed.stats.modifications == 1)
        #expect(changed.allRows.last?.kind == .equal)
        #expect(changed.allRows.first?.leftHighlights == [7..<8])
        #expect(changed.allRows.first?.rightHighlights == [7..<8])

        // It combines with the whitespace policy.
        let both = LineMatchOptions(whitespace: .ignoreAll, ignoreCase: true)
        #expect(LineDiff.document("Let  X = 1", "letx=1", options: both).isIdentical)
        #expect(!LineDiff.document("Let  X = 1", "letx=1", options: options).isIdentical)
        #expect(!LineDiff.document("Value", "value").isIdentical)
    }

    @Test("ignore blank lines keeps one-sided blank lines as dimmed, unchanged rows")
    func ignoreBlankLines() {
        let options = LineMatchOptions(ignoreBlankLines: true)
        let a = "one\ntwo\nthree"
        let b = "one\n\ntwo\n   \nthree\n\n"
        let doc = LineDiff.document(a, b, options: options)
        #expect(doc.isIdentical)
        #expect(doc.allRows.count == 6)
        let ignored = doc.allRows.filter(\.isIgnored)
        #expect(ignored.map(\.rightNumber) == [2, 4, 6])
        #expect(ignored.allSatisfy { $0.kind == .equal && $0.leftNumber == nil && $0.leftText == nil })
        #expect(ignored.map(\.rightText) == ["", "   ", ""])
        // Without the option the same blank lines are insertions.
        #expect(LineDiff.document(a, b).stats.insertions == 3)

        // A removed blank line is ignored too, and matching blank lines stay ordinary equal rows.
        let removed = LineDiff.document("a\n\nb\n\nc", "a\nb\n\nc", options: options)
        #expect(removed.isIdentical)
        #expect(removed.allRows.filter(\.isIgnored).map(\.leftNumber) == [2])
        #expect(removed.allRows.filter { !$0.isIgnored }.count == 4)
    }

    @Test("ignored blank lines never hide real changes or reorder line numbers")
    func ignoreBlankLinesWithinChanges() {
        let options = LineMatchOptions(ignoreBlankLines: true)
        // The blank line between two edited lines must not stop them pairing as modifications.
        let doc = LineDiff.document("keep\nalpha = 1\n\nbeta = 2\nend",
                                    "keep\nalpha = 10\nbeta = 20\nend", options: options)
        #expect(doc.stats.modifications == 2)
        #expect(doc.stats.insertions == 0)
        #expect(doc.stats.deletions == 0)
        let lefts = doc.allRows.compactMap(\.leftNumber)
        let rights = doc.allRows.compactMap(\.rightNumber)
        #expect(lefts == [1, 2, 3, 4, 5])
        #expect(rights == [1, 2, 3, 4])
        #expect(doc.allRows.first(where: \.isIgnored)?.leftNumber == 3)

        // Whitespace-only vs. empty is a blank-line-only change; text changes next to it still count.
        let mixed = LineDiff.document("x\n\ny = 1", "x\n  \ny = 2", options: options)
        #expect(mixed.stats.totalChanges == 1)
        #expect(mixed.stats.modifications == 1)
        // The two blank lines line up, so they share one dimmed row.
        #expect(mixed.allRows.filter(\.isIgnored).count == 1)
        #expect(mixed.allRows.compactMap(\.leftNumber) == [1, 2, 3])
        #expect(mixed.allRows.compactMap(\.rightNumber) == [1, 2, 3])

        // Hunks for copying changes skip the ignored lines.
        let rows = LineDiff.rows("a\nb", "a\n\nb", options: options)
        #expect(TwoWayMerge.hunks(in: rows).isEmpty)
    }

    @Test("blank lines never steer the alignment when they are ignored")
    func blankLinesDoNotAnchor() {
        let options = LineMatchOptions(ignoreBlankLines: true)
        // Matching the two blank lines would cost the match on "x"; ignored blank lines must not.
        let doc = LineDiff.document("x\n\n\nz", "\n\nx\nz", options: options)
        #expect(doc.isIdentical)
        #expect(doc.allRows.compactMap(\.leftNumber) == [1, 2, 3, 4])
        #expect(doc.allRows.compactMap(\.rightNumber) == [1, 2, 3, 4])
        #expect(doc.allRows.contains { $0.leftText == "x" && $0.rightText == "x" })
        // Identical blank lines still pair up as ordinary unchanged rows.
        let same = LineDiff.document("a\n\nb", "a\n\nb", options: options)
        #expect(same.allRows.count == 3)
        #expect(!same.allRows.contains { $0.isIgnored })
    }

    @Test("ignored lines keep every line exactly once and in order (randomized)")
    func randomizedIgnoredRowInvariants() {
        var rng = SeededGenerator(seed: 54)
        let vocabulary = ["", " ", "\t", "x", "X", "alpha = 1", "Alpha = 2", "z"]
        let optionSets = [LineMatchOptions(ignoreBlankLines: true),
                          LineMatchOptions(ignoreCase: true, ignoreBlankLines: true),
                          LineMatchOptions(whitespace: .ignoreAll, ignoreCase: true)]
        for _ in 0..<500 {
            let aText = (0..<Int.random(in: 1...8, using: &rng))
                .map { _ in vocabulary.randomElement(using: &rng)! }.joined(separator: "\n")
            let bText = (0..<Int.random(in: 1...8, using: &rng))
                .map { _ in vocabulary.randomElement(using: &rng)! }.joined(separator: "\n")
            let a = LineDiff.split(aText), b = LineDiff.split(bText)
            for options in optionSets {
                let rows = LineDiff.rows(aText, bText, options: options)
                #expect(rows.compactMap(\.leftNumber) == Array(1...a.count))
                #expect(rows.compactMap(\.rightNumber) == Array(1...b.count))
                #expect(rows.allSatisfy { row in
                    row.leftNumber.map { a[$0 - 1] == row.leftText } ?? (row.leftText == nil)
                })
                #expect(rows.allSatisfy { row in
                    row.rightNumber.map { b[$0 - 1] == row.rightText } ?? (row.rightText == nil)
                })
                if options.ignoreBlankLines {
                    let nonBlank = { (lines: [String]) in
                        lines.filter { !LineMatchOptions.isBlank($0) }.map(options.comparisonKey)
                    }
                    let identical = nonBlank(a) == nonBlank(b)
                    #expect(LineDiff.stats(for: rows).isIdentical == identical, "\(a) / \(b)")
                }
            }
        }
    }

    @Test("match options describe what they ignore")
    func matchOptionsSummary() {
        #expect(LineMatchOptions.exact.ignoredSummary == nil)
        #expect(LineMatchOptions.exact.isExact)
        #expect(LineMatchOptions(ignoreCase: true).ignoredSummary == "ignoring case")
        #expect(LineMatchOptions(whitespace: .trimEdges, ignoreCase: true, ignoreBlankLines: true)
            .ignoredSummary == "ignoring edge whitespace, case and blank lines")
    }

    @Test("a line starting with a combining mark is still its own line", arguments: ["\n", "\r\n", "\r"])
    func combiningMarkStartsALine(_ ending: String) {
        // String matching sees "\r\n" or "\n" joined to what follows and can miss the break.
        for mark in ["\u{301}", "\u{93F}", "\u{200D}"] {
            let text = "a" + ending + mark + "b" + ending
            #expect(ExactText.equal(LineDiff.split(text), ["a", mark + "b"]))
            #expect(TwoWayMerge.lineSpans(in: text).count == 2)
            #expect(LineEnding.endings(in: text).count == 2)
        }
    }

    @Test("a different number of lines isn't a difference in line endings")
    func formatDiagnosticsIgnoreLineCount() {
        // Ignoring blank lines, these match; both use the same ending throughout.
        #expect(textFormatDifferences("a\nb\n", "a\n\nb\n").isEmpty)
        #expect(textFormatDifferences("a\r\nb\r\n", "a\r\n\r\nb\r\n").isEmpty)
        #expect(textFormatDifferences("a", "a\n\n") == ["B has a final newline; A does not."])
        #expect(textFormatDifferences("a\nb\n", "a\r\n\r\nb\r\n") == ["Line endings: A uses LF; B uses CRLF."])
    }

    @Test("format diagnostics catch mixed line endings and final newlines")
    func textFormatDiagnostics() {
        let mixed = textFormatDifferences("a\nb\r\n", "a\r\nb\n")
        #expect(mixed.contains("Line ending sequences differ between A and B."))

        let finalOnly = textFormatDifferences("value\n", "value")
        #expect(finalOnly == ["A has a final newline; B does not."])
        #expect(textFormatDifferences("", "value\n", leftAbsent: true).isEmpty)
        #expect(textFormatDifferences("value\n", "", rightAbsent: true).isEmpty)
    }

    @Test("unchanged runs at the top and bottom collapse with no context outside the change")
    func edgeGapsCollapse() {
        let lines = (1...30).map { "line \($0)" }
        var changed = lines
        changed[14] = "line 15 edited"
        let doc = LineDiff.document(lines.joined(separator: "\n"), changed.joined(separator: "\n"))
        // gap (1-11), rows (12-18: 3 context, the change, 3 context), gap (19-30)
        #expect(doc.sections.count == 3)
        guard doc.sections.count == 3,
              case .gap(_, let topHidden, let top) = doc.sections[0],
              case .rows(let middle) = doc.sections[1],
              case .gap(_, let bottomHidden, let bottom) = doc.sections[2] else {
            Issue.record("expected gap, rows, gap; got \(doc.sections.map(\.id))")
            return
        }
        #expect(topHidden == 11 && top.first?.leftNumber == 1 && top.last?.leftNumber == 11)
        #expect(middle.map(\.leftNumber) == Array(12...18))
        #expect(middle[3].kind == .modified)
        #expect(bottomHidden == 12 && bottom.first?.leftNumber == 19 && bottom.last?.leftNumber == 30)
        #expect(doc.allRows.count == 30)
    }

    @Test("a change on the first or last line leaves a single gap on the other side")
    func oneSidedEdgeGap() {
        let lines = (1...12).map { "line \($0)" }
        var first = lines; first[0] = "edited"
        let top = LineDiff.document(lines.joined(separator: "\n"), first.joined(separator: "\n"))
        guard top.sections.count == 2, case .rows(let head) = top.sections[0],
              case .gap(_, let hidden, _) = top.sections[1] else {
            Issue.record("expected rows, gap; got \(top.sections.map(\.id))")
            return
        }
        #expect(head.map(\.leftNumber) == [1, 2, 3, 4] && hidden == 8)

        var last = lines; last[11] = "edited"
        let bottom = LineDiff.document(lines.joined(separator: "\n"), last.joined(separator: "\n"))
        guard bottom.sections.count == 2, case .gap(_, let hiddenAbove, _) = bottom.sections[0],
              case .rows(let tail) = bottom.sections[1] else {
            Issue.record("expected gap, rows; got \(bottom.sections.map(\.id))")
            return
        }
        #expect(hiddenAbove == 8 && tail.map(\.leftNumber) == [9, 10, 11, 12])
    }

    @Test("an unchanged document longer than the threshold is one gap")
    func unchangedDocumentIsOneGap() {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let doc = LineDiff.document(text, text)
        #expect(doc.isIdentical)
        guard doc.sections.count == 1, case .gap(_, let hidden, _) = doc.sections[0] else {
            Issue.record("expected one gap; got \(doc.sections.map(\.id))")
            return
        }
        #expect(hidden == 20)
    }

    @Test("short unchanged runs at the edges stay visible")
    func shortEdgeRunsStayVisible() {
        // Seven unchanged lines on each side of the change: at the threshold, nothing collapses.
        let lines = (1...15).map { "line \($0)" }
        var changed = lines; changed[7] = "edited"
        let doc = LineDiff.document(lines.joined(separator: "\n"), changed.joined(separator: "\n"))
        #expect(doc.sections.count == 1)
        #expect(doc.allRows.count == 15)
    }

    @Test("edge gaps collapse ignored blank-line rows with the rest of the unchanged run")
    func edgeGapsWithIgnoredBlankLines() {
        var options = LineMatchOptions()
        options.ignoreBlankLines = true
        let a = (1...10).map { "line \($0)" } + ["value = 1"] + (1...10).map { "tail \($0)" }
        var b = a; b[10] = "value = 2"; b.insert("", at: 2)   // a one-sided blank line in the top run
        let doc = LineDiff.document(a.joined(separator: "\n"), b.joined(separator: "\n"), options: options)
        guard case .gap(_, let topHidden, let top) = doc.sections.first,
              case .gap(_, let bottomHidden, _) = doc.sections.last else {
            Issue.record("expected gaps at both edges; got \(doc.sections.map(\.id))")
            return
        }
        #expect(top.contains { $0.isIgnored })
        #expect(topHidden == 8 && bottomHidden == 7)
        #expect(doc.stats.modifications == 1 && doc.stats.totalChanges == 1)
    }

    @Test("a long unchanged run between changes keeps context on both sides of its gap")
    func middleGapKeepsContext() {
        var a = (1...20).map { "line \($0)" }
        var b = a
        a[0] = "first A"; b[0] = "first B"
        a[19] = "last A"; b[19] = "last B"
        let doc = LineDiff.document(a.joined(separator: "\n"), b.joined(separator: "\n"))
        guard doc.sections.count == 3,
              case .rows(let head) = doc.sections[0],
              case .gap(_, let hidden, _) = doc.sections[1],
              case .rows(let tail) = doc.sections[2] else {
            Issue.record("expected rows, gap, rows; got \(doc.sections.map(\.id))")
            return
        }
        #expect(head.map(\.leftNumber) == [1, 2, 3, 4])
        #expect(hidden == 12)
        #expect(tail.map(\.leftNumber) == [17, 18, 19, 20])
    }

    @Test("NFC and NFD spellings of the same text are a change, highlighted at the accent")
    func canonicalEquivalenceIsAChange() {
        let nfc = "caf\u{E9}\nsame", nfd = "cafe\u{301}\nsame"
        let doc = LineDiff.document(nfc, nfd)
        #expect(!doc.isIdentical)
        #expect(doc.stats.modifications == 1)
        let row = doc.allRows[0]
        #expect(row.kind == .modified)
        #expect(row.leftHighlights == [3..<4] && row.rightHighlights == [3..<4])
        #expect(doc.allRows[1].kind == .equal && !doc.allRows[1].isIgnored)
        #expect(LineDiff.document(nfc, nfc).isIdentical)
    }

    @Test("absent side emits pure insertions or deletions without a phantom blank line")
    func absentSideNoPhantomLine() {
        let added = LineDiff.document("", "hello\nworld\n", options: LineMatchOptions(), leftAbsent: true)
        #expect(added.stats.insertions == 2)
        #expect(added.stats.deletions == 0)
        #expect(added.stats.modifications == 0)
        #expect(added.allRows.allSatisfy { $0.kind == .inserted && $0.leftNumber == nil })

        let leadingBlank = LineDiff.document("", "\nhello\n", options: LineMatchOptions(), leftAbsent: true)
        #expect(leadingBlank.stats.insertions == 2)
        #expect(leadingBlank.stats.deletions == 0)
        #expect(leadingBlank.allRows.allSatisfy { $0.kind == .inserted && $0.leftNumber == nil })

        let deleted = LineDiff.document("hello\nworld\n", "", options: LineMatchOptions(), rightAbsent: true)
        #expect(deleted.stats.deletions == 2)
        #expect(deleted.stats.insertions == 0)
        #expect(deleted.allRows.allSatisfy { $0.kind == .deleted && $0.rightNumber == nil })
        #expect(added.allRows.count == 2)
        #expect(deleted.allRows.count == 2)
    }

    @Test("An empty file added or deleted has no lines on either side")
    func emptyFileAgainstAbsentSide() {
        let added = LineDiff.document("", "", options: LineMatchOptions(), leftAbsent: true)
        #expect(added.allRows.isEmpty)
        let deleted = LineDiff.document("", "", options: LineMatchOptions(), rightAbsent: true)
        #expect(deleted.allRows.isEmpty)
        // A 0-byte side with no absent side is still one empty line (pasted-text editing).
        #expect(LineDiff.split("") == [""])
        #expect(ComparisonSource.empty(name: "gone.txt").isAbsent)
    }
}

/// A small deterministic generator (SplitMix64) so randomized tests reproduce exactly.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("Git parsing")
struct GitParsingTests {
    private let repo = GitRepository(url: URL(fileURLWithPath: "/tmp"))

    @Test("name-status -z handles unicode names and renames (old→new order)")
    func nameStatusZ() {
        // Exactly what `git diff --name-status -M -z` emits (verified against a scratch repo).
        let out = "M\u{0}café.txt\u{0}R100\u{0}old.txt\u{0}new name.txt\u{0}D\u{0}sub/keep.txt\u{0}"
        let files = repo.parseNameStatus(out)
        #expect(files.count == 3)
        #expect(files[0].status == .modified && files[0].path == "café.txt")
        #expect(files[1].status == .renamed && files[1].oldPath == "old.txt" && files[1].path == "new name.txt")
        #expect(files[2].status == .deleted && files[2].path == "sub/keep.txt")
    }

    @Test("raw -z records parse like name-status and flag links and submodules")
    func rawZ() {
        // What `git diff --raw -M -z` emits: a mode/object header token, then the path(s).
        let out = ":100644 100644 aaaaaaa bbbbbbb M\u{0}café.txt\u{0}"
            + ":120000 120000 ccccccc 0000000 M\u{0}logo.png\u{0}"
            + ":160000 160000 ddddddd eeeeeee M\u{0}vendor/lib\u{0}"
            + ":100644 120000 fffffff 1111111 T\u{0}was-file\u{0}"
            + ":100644 100644 2222222 3333333 R100\u{0}old.txt\u{0}new name.txt\u{0}"
        let files = repo.parseNameStatus(out)
        #expect(files.map(\.path) == ["café.txt", "logo.png", "vendor/lib", "was-file", "new name.txt"])
        #expect(files.map(\.isLinkOrSubmodule) == [false, true, true, true, false])
        #expect(files[3].status == .typeChanged)
        #expect(files[4].status == .renamed && files[4].oldPath == "old.txt")
    }

    @Test("porcelain -z handles renames (new→old order) without phantom entries")
    func porcelainZ() {
        // Exactly what `git status --porcelain -uall -z` emits.
        let out = " M café.txt\u{0}R  new name.txt\u{0}old.txt\u{0} M sub/keep.txt\u{0}?? untracked1.txt\u{0}"
        let files = repo.parsePorcelain(out)
        #expect(files.count == 4)                       // no phantom entry from the trailing old-path token
        #expect(files[0].status == .modified && files[0].path == "café.txt")
        #expect(files[1].status == .renamed && files[1].path == "new name.txt" && files[1].oldPath == "old.txt")
        #expect(files[2].status == .modified && files[2].path == "sub/keep.txt")
        #expect(files[3].status == .untracked && files[3].path == "untracked1.txt")
    }

    @Test("porcelain paths that start with a combining mark are read whole")
    func porcelainCombiningMark() {
        let files = repo.parsePorcelain("?? \u{301}a.txt\u{0} M \u{301}\u{0}")
        #expect(files.map(\.path) == ["\u{301}a.txt", "\u{301}"])
        #expect(files.map(\.status) == [.untracked, .modified])
    }

    @Test("changed-file identity is stable across reparses")
    func stableIdentity() {
        let out = "M\u{0}a.txt\u{0}"
        let first = repo.parseNameStatus(out)
        let second = repo.parseNameStatus(out)
        #expect(first[0].id == second[0].id)   // selection/scroll survive a refresh
    }
}

@Suite("Three-way merge")
struct ThreeWayMergeTests {
    @Test("non-overlapping edits merge cleanly")
    func cleanMerge() {
        let base = "line1\nline2\nline3"
        let left = "LINE1\nline2\nline3"     // changed first line
        let right = "line1\nline2\nLINE3"    // changed last line
        let hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        let merged = ThreeWayMerge.mergedText(hunks)
        #expect(merged.contains("LINE1"))
        #expect(merged.contains("LINE3"))
    }

    @Test("adjacent independent edits merge without a stable separator")
    func adjacentIndependentEdits() {
        let hunks = ThreeWayMerge.merge(base: "a\nb", left: "A\nb", right: "a\nB")
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        #expect(hunks.map(\.resolution) == [.takeLeft, .takeRight])
        #expect(ThreeWayMerge.mergedText(hunks) == "A\nB")
    }

    @Test("edits from both sides are marked when no unchanged line separates them")
    func nearbyEditsAreMarked() {
        func marks(_ base: String, _ left: String, _ right: String) -> [Bool] {
            ThreeWayMerge.merge(base: base, left: left, right: right).map { $0.nearbyPlace != nil }
        }
        #expect(marks("a\nb", "A\nb", "a\nB") == [true, true])
        // Only the two edits that touch, not the rest of a side's rewrite.
        #expect(marks("a\nb\nc\nd", "A\nB\nc\nd", "a\nb\nC\nD") == [false, true, true, false])
        // Right deletes the line after Left's edit; Right inserts at its edge.
        #expect(marks("a\nb\nc", "A\nb\nc", "a\nc") == [true, true, false])
        #expect(marks("a\nb", "A\nb", "a\nnew\nb") == [true, true, false])
        // A side's own lines in between keep two places apart.
        #expect(ThreeWayMerge.merge(base: "a\nb\nc\nd\ne", left: "A\nb\nc\nd\nE", right: "a\nB\nC\nD\ne")
            .map(\.nearbyPlace) == [1, 1, nil, 2, 2])
        // An unchanged line between them is enough.
        #expect(marks("a\nb\nc", "A\nb\nc", "a\nb\nC") == [false, false, false])
    }

    @Test("a shared edit belongs to a place only between a Left and a Right edit")
    func nearbyEditsAroundSharedEdit() {
        let one = ThreeWayMerge.merge(base: "a\nb", left: "A\nB", right: "A\nb")
        #expect(one.allSatisfy { $0.nearbyPlace == nil })

        let linked = ThreeWayMerge.merge(base: "a\nb\nc", left: "A\nB\nc", right: "a\nB\nC")
        #expect(linked.map(\.resolution) == [.takeLeft, .takeBoth, .takeRight])
        #expect(linked.map(\.nearbyPlace) == [1, 1, 1])
    }

    @Test("a shared edit and an adjacent one-sided edit merge cleanly")
    func sharedAndAdjacentEdits() {
        let hunks = ThreeWayMerge.merge(base: "a\nb", left: "A\nB", right: "A\nb")
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        #expect(ThreeWayMerge.mergedText(hunks) == "A\nB")
    }

    @Test("an insertion inside a block the other side rewrote is a conflict")
    func insertionInsideRewrittenBlock() {
        let base = "keep\na\nb\nc\nend"
        let left = "keep\nA\nB\nC\nend"        // rewrote a, b, c as one block
        let right = "keep\na\nb\nX\nc\nend"     // inserted X between b and c
        let hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        #expect(ThreeWayMerge.conflictCount(hunks) == 1)
        // The whole rewritten block is the conflict; the shared lines around it stay context.
        #expect(hunks.map(\.resolution) == [.unchanged, .conflict, .unchanged])
        #expect(hunks[1].baseLines == ["a", "b", "c"])
        #expect(hunks[1].leftLines == ["A", "B", "C"])
        #expect(hunks[1].rightLines == ["a", "b", "X", "c"])
        let swapped = ThreeWayMerge.merge(base: base, left: right, right: left)
        #expect(ThreeWayMerge.conflictCount(swapped) == 1)
    }

    @Test("an insertion at a rewritten block's edge still merges cleanly")
    func insertionAtRewrittenBlockEdge() {
        let base = "a\nb"
        let before = ThreeWayMerge.merge(base: base, left: "A\nB", right: "X\na\nb")
        #expect(ThreeWayMerge.conflictCount(before) == 0)
        #expect(ThreeWayMerge.mergedText(before) == "X\nA\nB")
        let after = ThreeWayMerge.merge(base: base, left: "A\nB", right: "a\nb\nX")
        #expect(ThreeWayMerge.conflictCount(after) == 0)
        #expect(ThreeWayMerge.mergedText(after) == "A\nB\nX")
    }

    @Test("an NFC-to-NFD edit is a change, not identical text")
    func canonicalEquivalenceMerge() {
        let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
        let oneSided = ThreeWayMerge.merge(base: nfc, left: nfd, right: nfc)
        #expect(oneSided.map(\.resolution) == [.takeLeft])
        #expect(ThreeWayMerge.mergedText(oneSided).utf8.elementsEqual(nfd.utf8))

        let conflicting = ThreeWayMerge.merge(base: "x", left: nfc, right: nfd)
        #expect(ThreeWayMerge.conflictCount(conflicting) == 1)

        var both = ThreeWayMerge.merge(base: "x", left: nfc, right: nfd)
        both[0].choose(.takeBoth)
        #expect(both[0].chosen.count == 2)   // two different byte sequences, both kept
    }

    @Test("overlapping edits produce a conflict")
    func conflict() {
        let base = "value = 1"
        let left = "value = 2"
        let right = "value = 3"
        let hunks = ThreeWayMerge.merge(base: base, left: left, right: right)
        #expect(ThreeWayMerge.conflictCount(hunks) == 1)
    }

    @Test("choosing Base keeps the hunk a re-choosable change, not unchanged context")
    func chooseBaseStaysAChange() throws {
        var hunks = ThreeWayMerge.merge(base: "a\nvalue = 1\nz", left: "a\nvalue = 2\nz",
                                        right: "a\nvalue = 3\nz")
        let found = hunks.firstIndex(where: \.isConflict)
        let index = try #require(found)
        #expect(ThreeWayMerge.conflictCount(hunks) == 1)

        hunks[index].choose(.takeBase)
        #expect(hunks[index].resolution == .takeBase)
        #expect(hunks[index].isChange)
        #expect(hunks[index].resolved)
        #expect(hunks[index].chosen == ["value = 1"])
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nvalue = 1\nz")

        // Base is not a dead end: another source can still be picked afterwards.
        hunks[index].choose(.takeRight)
        #expect(hunks[index].resolution == .takeRight)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nvalue = 3\nz")
    }

    @Test("choosing a source on a one-sided change switches lines and keeps conflicts at zero")
    func chooseOnOneSidedChange() throws {
        var hunks = ThreeWayMerge.merge(base: "a\nb", left: "a\nB", right: "a\nb")
        let found = hunks.firstIndex(where: \.isChange)
        let index = try #require(found)
        #expect(hunks[index].resolution == .takeLeft)

        hunks[index].choose(.takeBase)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nb")
        hunks[index].choose(.takeBoth)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nB\nb")
        hunks[index].choose(.takeLeft)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nB")
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
    }

    @Test("unchanged and conflict are not choices and leave a hunk untouched")
    func nonChoicesAreIgnored() {
        var hunks = ThreeWayMerge.merge(base: "value = 1", left: "value = 2", right: "value = 3")
        let before = hunks[0]
        hunks[0].choose(.unchanged)
        hunks[0].choose(.conflict)
        #expect(hunks[0] == before)
        #expect(ThreeWayMerge.conflictCount(hunks) == 1)
    }

    @Test("choosing Both on an identical edit from both sides does not duplicate it")
    func chooseBothOnSameEdit() throws {
        var hunks = ThreeWayMerge.merge(base: "a\nx", left: "a\ny", right: "a\ny")
        let found = hunks.firstIndex(where: \.isChange)
        let index = try #require(found)
        #expect(hunks[index].resolution == .takeBoth)

        hunks[index].choose(.takeBase)
        hunks[index].choose(.takeBoth)
        #expect(hunks[index].chosen == ["y"])
        #expect(ThreeWayMerge.mergedText(hunks) == "a\ny")
    }

    @Test("Both can put Right's lines before Left's, and still takes an identical edit once")
    func chooseBothRightFirst() throws {
        var hunks = ThreeWayMerge.merge(base: "a\nx\nz", left: "a\nleft\nz", right: "a\nright\nz")
        let found = hunks.firstIndex(where: \.isConflict)
        let index = try #require(found)
        hunks[index].choose(.takeBoth)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nleft\nright\nz")
        hunks[index].choose(.takeBothRightFirst)
        #expect(hunks[index].resolution == .takeBothRightFirst)
        #expect(hunks[index].resolved)
        #expect(ThreeWayMerge.mergedText(hunks) == "a\nright\nleft\nz")

        var same = ThreeWayMerge.merge(base: "a\nx", left: "a\ny", right: "a\ny")
        let sameFound = same.firstIndex(where: \.isChange)
        let sameIndex = try #require(sameFound)
        same[sameIndex].choose(.takeBothRightFirst)
        #expect(same[sameIndex].chosen == ["y"])
    }

    @Test("conflict markers carry the sides' labels on one line each")
    func conflictMarkerLabels() {
        let hunks = ThreeWayMerge.merge(base: "value = 1", left: "value = 2", right: "value = 3")
        let output = ThreeWayMerge.mergedText(hunks, labels: ("Ours", "Theirs"))
        #expect(output == "<<<<<<< Ours\nvalue = 2\n=======\nvalue = 3\n>>>>>>> Theirs")
        #expect(containsConflictMarkers(output))

        let cleaned = ThreeWayMerge.conflictMarkerLabels(left: "  my\nfile.txt\r\n", right: "\t")
        #expect(cleaned.left == "my file.txt")
        #expect(cleaned.right == "right")
        let empty = ThreeWayMerge.conflictMarkerLabels(left: "", right: " ")
        #expect(empty.left == "left")
        #expect(empty.right == "right")

        let same = ThreeWayMerge.conflictMarkerLabels(left: "notes.txt", right: "notes.txt")
        #expect(same.left == "notes.txt (left)")
        #expect(same.right == "notes.txt (right)")
        // Names that only differ in Unicode normalization look the same, so they're told apart too.
        let nfd = ThreeWayMerge.conflictMarkerLabels(left: "caf\u{00E9}", right: "cafe\u{0301}")
        #expect(nfd.left.hasSameBytes(as: "caf\u{00E9} (left)"))
        #expect(nfd.right.hasSameBytes(as: "cafe\u{0301} (right)"))
    }

    @Test("identical edits on both sides are not a conflict")
    func sameEdit() {
        let base = "x"
        let hunks = ThreeWayMerge.merge(base: base, left: "y", right: "y")
        #expect(ThreeWayMerge.conflictCount(hunks) == 0)
        #expect(ThreeWayMerge.mergedText(hunks) == "y")
    }

    @Test("unresolved conflicts are written as git-style markers, never silently dropped")
    func conflictMarkers() {
        let hunks = ThreeWayMerge.merge(base: "value = 1", left: "value = 2", right: "value = 3")
        let output = ThreeWayMerge.mergedText(hunks)
        #expect(output.contains("<<<<<<< left"))
        #expect(output.contains("value = 2"))
        #expect(output.contains("======="))
        #expect(output.contains("value = 3"))
        #expect(output.contains(">>>>>>> right"))
    }

    @Test("CRLF and final newline are preserved in merged output")
    func lineEndingPreserved() {
        let base = "a\r\nb\r\nc\r\n"
        let style = ThreeWayMerge.lineStyle(of: base)
        #expect(style.ending == "\r\n")
        #expect(style.finalNewline)
        let hunks = ThreeWayMerge.merge(base: base, left: "A\r\nb\r\nc\r\n", right: "a\r\nb\r\nC\r\n")
        let output = ThreeWayMerge.mergedText(hunks, lineEnding: style.ending, finalNewline: style.finalNewline)
        #expect(output.hasSuffix("\r\n"))
        #expect(output.contains("A\r\n"))
        #expect(!output.contains("\n\n"))   // no bare-LF lines leaked in
    }

    @Test("a file containing exactly one newline round-trips")
    func singleNewlinePreserved() {
        let hunks = ThreeWayMerge.merge(base: "\n", left: "\n", right: "\n")
        let style = ThreeWayMerge.lineStyle(of: "\n")
        #expect(ThreeWayMerge.mergedText(hunks, lineEnding: style.ending,
                                         finalNewline: style.finalNewline) == "\n")
        #expect(ThreeWayMerge.mergedText([], finalNewline: true) == "")
    }

    /// Bytes, not a String: String equality would treat "\r\n" as one Character.
    private func normalized(_ text: String, _ ending: String, _ finalNewline: Bool) -> [UInt8] {
        Array(ThreeWayMerge.normalizingLineEndings(text, to: ending, finalNewline: finalNewline).utf8)
    }

    @Test("hand-edited results are normalized to the chosen line ending")
    func normalizesLineEndings() {
        let mixed = "a\r\nb\nc\rd"
        #expect(normalized(mixed, "\r\n", false) == Array("a\r\nb\r\nc\r\nd".utf8))
        #expect(normalized(mixed, "\n", false) == Array("a\nb\nc\nd".utf8))
        #expect(normalized(mixed, "\r", false) == Array("a\rb\rc\rd".utf8))
        // CR followed by CRLF is two line breaks; LF then CR is two as well.
        #expect(normalized("a\r\r\nb\n\rc", "\r\n", false) == Array("a\r\n\r\nb\r\n\r\nc".utf8))
        // A line typed with Return in a CRLF merge.
        #expect(normalized("x\r\nlet s = \"x\"\ny\r\n", "\r\n", true)
                == Array("x\r\nlet s = \"x\"\r\ny\r\n".utf8))
        // Already-normalized text, including what mergedText produces, is unchanged.
        for text in ["", "\r\n", "a\r\nb\r\n", "a\r\nb"] {
            #expect(normalized(text, "\r\n", text.unicodeScalars.last == "\n") == Array(text.utf8))
        }
    }

    @Test("normalizing adds a missing final newline but never removes one")
    func normalizesFinalNewline() {
        #expect(normalized("a\nb", "\r\n", true) == Array("a\r\nb\r\n".utf8))
        #expect(normalized("a\nb\n", "\r\n", true) == Array("a\r\nb\r\n".utf8))
        #expect(normalized("a\nb\r", "\r\n", true) == Array("a\r\nb\r\n".utf8))
        #expect(normalized("a\nb\n", "\n", false) == Array("a\nb\n".utf8))
        #expect(normalized("a\n\n", "\r", false) == Array("a\r\r".utf8))
        #expect(normalized("a\r", "\n", false) == Array("a\n".utf8))
        #expect(normalized("", "\r\n", true).isEmpty)
        // Non-ASCII content and combining marks pass through untouched.
        #expect(normalized("e\u{301}\n👋", "\r\n", false) == Array("e\u{301}\r\n👋".utf8))
    }

    @Test("line style chooses the most frequent terminator")
    func dominantLineEnding() {
        let lfDominant = ThreeWayMerge.lineStyle(of: "a\nb\nc\r\n")
        #expect(lfDominant.ending == "\n")
        #expect(lfDominant.finalNewline)

        let crDominant = ThreeWayMerge.lineStyle(of: "a\rb\rc\n")
        #expect(crDominant.ending == "\r")
        #expect(crDominant.finalNewline)
    }

    @Test("one-sided line-ending and final-newline edits are preserved")
    func oneSidedLineStyleEdits() {
        let crlf = ThreeWayMerge.lineStyleDecision(base: "", left: "added\r\n", right: "")
        #expect(crlf.selected.ending == "\r\n")
        #expect(crlf.selected.finalNewline)
        #expect(!crlf.hasConflict)
        let added = ThreeWayMerge.merge(base: "", left: "added\r\n", right: "")
        #expect(ThreeWayMerge.mergedText(added, lineEnding: crlf.selected.ending,
                                         finalNewline: crlf.selected.finalNewline) == "added\r\n")

        let finalNewline = ThreeWayMerge.lineStyleDecision(base: "x", left: "x\n", right: "x")
        #expect(finalNewline.selected.finalNewline)
        #expect(!finalNewline.hasConflict)
        let unchangedContent = ThreeWayMerge.merge(base: "x", left: "x\n", right: "x")
        #expect(ThreeWayMerge.mergedText(unchangedContent,
                                         lineEnding: finalNewline.selected.ending,
                                         finalNewline: finalNewline.selected.finalNewline) == "x\n")
    }

    @Test("different two-sided line styles require resolution")
    func conflictingLineStyles() {
        let decision = ThreeWayMerge.lineStyleDecision(base: "x", left: "x\r\n", right: "x\r")
        #expect(decision.hasConflict)
        #expect(decision.selected == decision.left)
    }

    @Test("partial conflict markers are detected before saving, without flagging Markdown headings")
    func partialConflictMarkers() {
        #expect(containsConflictMarkers("<<<<<<< left\nvalue"))
        #expect(containsConflictMarkers("value\n>>>>>>> right"))
        #expect(containsConflictMarkers("<<<<<<<\nvalue"))
        #expect(containsConflictMarkers("value\n>>>>>>>"))
        #expect(!containsConflictMarkers("Heading\n=======\nbody"))
        #expect(!containsConflictMarkers("<<<<<<<<<< divider\nordinary text"))
        #expect(!containsConflictMarkers("ordinary text"))
    }

    @Test("choosing a 0-byte empty base or side writes empty output instead of a stray newline")
    func emptyBaseMergeWritesZeroBytes() {
        var hunks = ThreeWayMerge.merge(base: "", left: "a\n", right: "b\n")
        #expect(hunks.count == 1)
        #expect(hunks[0].isConflict)
        hunks[0].choose(.takeBase)
        #expect(ThreeWayMerge.mergedText(hunks, lineEnding: "\n", finalNewline: true) == "")

        let deletedLeft = ThreeWayMerge.merge(base: "old\n", left: "", right: "old\n")
        #expect(ThreeWayMerge.mergedText(deletedLeft, lineEnding: "\n", finalNewline: true) == "")
    }
}

@Suite("Three-way merge simple conflicts")
struct SimpleConflictTests {
    @Test("edits to different words of one line are a conflict with a word-level auto-merge")
    func differentWordsSameLine() throws {
        let hunks = ThreeWayMerge.merge(base: "keep\nlet total = price * count\nend",
                                        left: "keep\nvar total = price * count\nend",
                                        right: "keep\nlet total = price * quantity\nend")
        // Line by line it is still a conflict: nothing is applied until the person opts in.
        #expect(ThreeWayMerge.conflictCount(hunks) == 1)
        let conflict = try #require(hunks.first { $0.isConflict })
        #expect(conflict.autoMerged == ["var total = price * quantity"])
        #expect(ThreeWayMerge.mergedText(hunks).contains("<<<<<<< left"))
        // Clean hunks carry no auto-merge.
        #expect(hunks.filter { !$0.isConflict }.allSatisfy { $0.autoMerged == nil })
    }

    @Test("choosing the auto-merge resolves the hunk and it can be changed afterwards")
    func chooseAndChange() throws {
        var hunks = ThreeWayMerge.merge(base: "a b c", left: "A b c", right: "a b C")
        #expect(hunks.count == 1)
        hunks[0].choose(.autoMerged)
        #expect(hunks[0].resolution == .autoMerged)
        #expect(hunks[0].resolved)
        #expect(ThreeWayMerge.mergedText(hunks) == "A b C")
        hunks[0].choose(.takeRight)
        #expect(ThreeWayMerge.mergedText(hunks) == "a b C")
        // The auto-merge stays on offer after another choice.
        hunks[0].choose(.autoMerged)
        #expect(ThreeWayMerge.mergedText(hunks) == "A b C")
    }

    @Test("a conflict without an auto-merge can't take one")
    func noAutoMergeToTake() {
        var hunks = ThreeWayMerge.merge(base: "x = 1", left: "x = 2", right: "x = 3")
        #expect(hunks[0].autoMerged == nil)
        hunks[0].choose(.autoMerged)
        #expect(hunks[0].isConflict)
        #expect(!hunks[0].resolved)
    }

    @Test("safe cases: separate words on every line, one-sided lines, and identical edits")
    func safeCases() {
        // Several lines, each edited in different places; one line changed by one side only; and a
        // line both sides changed identically.
        #expect(ThreeWayMerge.simpleMerge(base: ["foo(a, b)", "one two", "same"],
                                          left: ["bar(a, b)", "ONE two", "SAME"],
                                          right: ["foo(a, c)", "one two", "SAME"])
                == ["bar(a, c)", "ONE two", "SAME"])
        // An identical edit shared by both sides next to a one-sided one.
        #expect(ThreeWayMerge.simpleMergeLine(base: "a b c d", left: "A b C d", right: "A b c D") == "A b C D")
        // Insertions at the two ends of the line.
        #expect(ThreeWayMerge.simpleMergeLine(base: "call(x)", left: "try call(x)", right: "call(x);")
                == "try call(x);")
        // Whitespace edits count as edits of their own token.
        #expect(ThreeWayMerge.simpleMergeLine(base: "if a {", left: "if  a {", right: "if a {}") == "if  a {}")
    }

    @Test("unsafe cases stay conflicts")
    func unsafeCases() {
        // The same word changed two ways.
        #expect(ThreeWayMerge.simpleMergeLine(base: "x = 1", left: "x = 2", right: "x = 3") == nil)
        // Edits that touch: no unchanged token between them.
        #expect(ThreeWayMerge.simpleMergeLine(base: "a.b", left: "A.b", right: "a,b") == nil)
        #expect(ThreeWayMerge.simpleMergeLine(base: "a b", left: "a  b", right: "a c") == nil)
        // Two different insertions at the same place.
        #expect(ThreeWayMerge.simpleMergeLine(base: "f(x)", left: "f(x) // l", right: "f(x) // r") == nil)
        // The same word changed on both sides, among other edits.
        #expect(ThreeWayMerge.simpleMergeLine(base: "one two three", left: "uno dos three",
                                              right: "one 2 three") == nil)
        // A side that deleted one line and added another keeps the count but moved its lines:
        // pairing by index would put Right's edit of line 1 onto line 2.
        #expect(ThreeWayMerge.simpleMerge(base: ["x(1); // one", "x(2); // two"],
                                          left: ["x(2); // two", "x(3); // three"],
                                          right: ["y(1); // one", "x(2);  // two"]) == nil)
        let moved = ThreeWayMerge.merge(base: "x(1); // one\nx(2); // two",
                                        left: "x(2); // two\nx(3); // three",
                                        right: "y(1); // one\nx(2);  // two")
        #expect(moved.filter(\.isConflict).allSatisfy { $0.autoMerged == nil })
        // Different line counts are never simple.
        #expect(ThreeWayMerge.simpleMerge(base: ["a b"], left: ["A b"], right: ["a B", "extra"]) == nil)
        #expect(ThreeWayMerge.simpleMerge(base: [], left: [], right: []) == nil)
        // One line that can't merge spoils the hunk.
        #expect(ThreeWayMerge.simpleMerge(base: ["a b c", "x = 1"], left: ["A b c", "x = 2"],
                                          right: ["a b C", "x = 3"]) == nil)
        let hunks = ThreeWayMerge.merge(base: "a\nb\nc", left: "a\nB\nB2\nc", right: "a\nb3\nc")
        #expect(hunks.first { $0.isConflict }?.autoMerged == nil)
    }

    @Test("over-long lines aren't tokenized")
    func longLines() {
        let long = String(repeating: "w ", count: ThreeWayMerge.simpleMergeMaxLineBytes)
        #expect(ThreeWayMerge.simpleMergeLine(base: "a " + long + "z", left: "A " + long + "z",
                                              right: "a " + long + "Z") == nil)
    }

    @Test("tokens rejoin to the exact bytes, NFD and emoji included, and compare by bytes")
    func exactBytes() {
        let nfc = "caf\u{E9} \u{1F468}\u{200D}\u{1F469} x_1+y"
        let nfd = "cafe\u{301} \u{1F468}\u{200D}\u{1F469} x_1+y"
        #expect(ThreeWayMerge.tokens(nfc).map(\.text).joined().hasSameBytes(as: nfc))
        #expect(ThreeWayMerge.tokens("x_1+y  z").map(\.text) == ["x_1", "+", "y", "  ", "z"])
        // Left renormalizes a word (a byte change), Right edits another word: both are kept.
        let merged = ThreeWayMerge.simpleMergeLine(base: nfc, left: nfd, right: "caf\u{E9} \u{1F468}\u{200D}\u{1F469} x_1+Y")
        #expect(merged?.hasSameBytes(as: "cafe\u{301} \u{1F468}\u{200D}\u{1F469} x_1+Y") == true)
    }
}

@Suite("Three-way merge Review numbering and conflict highlights")
struct MergeReviewDisplayTests {
    @Test("Result line numbers follow mergedText, markers included, and move when a conflict resolves")
    func resultLineNumbers() throws {
        var hunks = ThreeWayMerge.merge(base: "a\nx\nz", left: "a\nL1\nL2\nz", right: "a\nR\nz")
        #expect(hunks.map(\.resolution) == [.unchanged, .conflict, .unchanged])
        let output = ThreeWayMerge.mergedText(hunks).components(separatedBy: "\n")

        let lines = ThreeWayMerge.resultLines(hunks)
        #expect(lines.map(\.start) == [1, 2, 8])
        let conflict = lines[1]
        #expect(conflict.count == 6)  // <<<<<<<, L1, L2, =======, R, >>>>>>>
        #expect(output[conflict.start - 1].hasPrefix("<<<<<<<"))
        #expect(output[conflict.left - 1] == "L1")
        #expect(output[conflict.right - 1] == "R")
        #expect(output[lines[2].start - 1] == "z")
        #expect(lines.last.map { $0.start + $0.count - 1 } == output.count)

        let id = hunks[1].id
        let index = try #require(hunks.firstIndex { $0.id == id })
        hunks[index].choose(.takeRight)
        let resolved = ThreeWayMerge.resultLines(hunks)
        #expect(resolved.map(\.start) == [1, 2, 3])
        #expect(resolved[1] == MergeResultLines(start: 2, left: 2, right: 2, count: 1))
        #expect(ThreeWayMerge.mergedText(hunks).components(separatedBy: "\n")[resolved[2].start - 1] == "z")
    }

    @Test("an empty conflict side takes no Result lines between its markers")
    func emptySideNumbers() throws {
        let hunks = ThreeWayMerge.merge(base: "a\nb", left: "a", right: "a\nB")
        let lines = ThreeWayMerge.resultLines(hunks)
        let conflict = try #require(hunks.firstIndex { $0.isConflict })
        #expect(hunks[conflict].leftLines.isEmpty)
        #expect(lines[conflict].count == hunks[conflict].rightLines.count + 3)
        #expect(lines[conflict].right == lines[conflict].left + 1)
    }

    @Test("conflict highlights mark changed characters of similar lines and whole unmatched lines")
    func conflictHighlights() {
        let highlights = ThreeWayMerge.conflictHighlights(
            left: ["let value = 1", "shared", "only left"],
            right: ["let value = 2", "shared"])
        #expect(highlights.left[0] == [12..<13])
        #expect(highlights.right[0] == [12..<13])
        #expect(highlights.left[1] == nil)
        #expect(highlights.right[1] == nil)
        #expect(highlights.left[2] == [0..<9])

        let oneSided = ThreeWayMerge.conflictHighlights(left: [], right: ["new", ""])
        #expect(oneSided.left.isEmpty)
        #expect(oneSided.right[0] == [0..<3])
        #expect(oneSided.right[1] == nil)  // nothing to paint on an empty line

        // Offsets are Characters: an emoji before the change counts once.
        let emoji = ThreeWayMerge.conflictHighlights(left: ["👍🏽 a"], right: ["👍🏽 b"])
        #expect(emoji.left[0] == [2..<3])
        // By bytes: an NFC/NFD-only change is still highlighted.
        let nfd = ThreeWayMerge.conflictHighlights(left: ["caf\u{e9} x"], right: ["cafe\u{301} x"])
        #expect(!(nfd.left[0] ?? []).isEmpty)
    }

    @Test("Show Base highlights each side against Base, and Base where either side changed it")
    func conflictHighlightsAgainstBase() {
        let highlights = ThreeWayMerge.conflictHighlights(
            base: ["let value = 1 + 2", "shared"],
            left: ["let total = 1 + 2", "shared"],
            right: ["let value = 1 + 3", "shared", "added"])
        // Left vs Right is unchanged by the new fields.
        #expect(highlights.left == ThreeWayMerge.conflictHighlights(
            left: ["let total = 1 + 2", "shared"], right: ["let value = 1 + 3", "shared", "added"]).left)
        // Each side shows only its own edit.
        #expect(highlights.leftFromBase[0] == [4..<7])
        #expect(highlights.rightFromBase[0] == [16..<17])
        #expect(highlights.rightFromBase[2] == [0..<5])
        #expect(highlights.leftFromBase[1] == nil)
        // Base marks what both sides changed, merged and in order.
        #expect(highlights.base[0] == [4..<5, 7..<9, 16..<17])
        #expect(highlights.base[1] == nil)

        // An add/add conflict has no Base, so it gets none against it: Left vs Right says more.
        let added = ThreeWayMerge.conflictHighlights(base: [], left: ["x = 1"], right: ["x = 2"])
        #expect(added.base.isEmpty)
        #expect(added.leftFromBase.isEmpty)
        #expect(added.rightFromBase.isEmpty)
        #expect(added.left[0] == [4..<5])
        // A side that deleted Base's lines marks them in Base.
        let deleted = ThreeWayMerge.conflictHighlights(base: ["gone"], left: [], right: ["gone!"])
        #expect(deleted.base[0] == [0..<4])
        #expect(deleted.leftFromBase.isEmpty)
        #expect(deleted.rightFromBase[0] == [4..<5])
    }

    @Test("overlapping and touching ranges coalesce")
    func coalescedRanges() {
        #expect(ThreeWayMerge.coalesced([5..<7, 0..<2, 1..<3, 7..<8, 2..<2]) == [0..<3, 5..<8])
        #expect(ThreeWayMerge.coalesced([]) == [])
    }

    @Test("highlights are computed for conflicts only, keyed by hunk id")
    func highlightsForHunks() {
        let hunks = ThreeWayMerge.merge(base: "a\nvalue = 1\nz", left: "a2\nvalue = 2\nz",
                                        right: "a\nvalue = 3\nz")
        let map = ThreeWayMerge.conflictHighlights(for: hunks)
        let conflicts = hunks.filter(\.isConflict)
        #expect(conflicts.count == 1)
        #expect(Set(map.keys) == Set(conflicts.map(\.id)))
        // Against Base only when asked: it costs two more diffs per conflict.
        #expect(map[conflicts[0].id]?.leftFromBase.isEmpty == true)
        let conflict = ThreeWayMerge.conflictHighlights(for: hunks, againstBase: true)[conflicts[0].id]
        #expect(conflict?.left == map[conflicts[0].id]?.left)
        #expect(conflict?.leftFromBase[1] == [8..<9])
        #expect(conflict?.rightFromBase[1] == [8..<9])
        #expect(conflict?.base[1] == [8..<9])
    }
}
