import Testing
import Foundation
@testable import Differentialis

@Suite("Text filters")
struct TextFilterTests {
    private func set(_ patterns: String..., names: [String]? = nil) -> TextFilterSet {
        TextFilterSet(patterns.enumerated().map { index, pattern in
            TextFilter(name: names?[index] ?? "filter \(index)", pattern: pattern)
        })
    }

    private func builtIn(_ id: String) -> TextFilterSet {
        var filter = TextFilter.builtIns.first { $0.id == id }!
        filter.isEnabled = true
        return TextFilterSet([filter])
    }

    @Test("lines that differ only in filtered text match and are dimmed, not hidden")
    func filteredDifferencesMatch() {
        let options = LineMatchOptions(filters: builtIn("builtin.isoTimestamp"))
        let a = "2026-12-18T08:01:04Z started job\nbody\n2026-12-18 08:01:05.123+01:00 done"
        let b = "2027-01-02T23:59:59Z started job\nbody\n2027-01-02 23:59:59,9-0500 done"
        let doc = LineDiff.document(a, b, options: options)
        #expect(doc.isIdentical)
        #expect(doc.allRows.count == 3)
        // Both spellings are still shown, and the rows that differ are flagged for dimming.
        #expect(doc.allRows[0].leftText == "2026-12-18T08:01:04Z started job")
        #expect(doc.allRows[0].rightText == "2027-01-02T23:59:59Z started job")
        #expect(doc.allRows.map(\.isIgnored) == [true, false, true])
        // Without the filter they are changes.
        #expect(LineDiff.document(a, b).stats.modifications == 2)
        #expect(options.ignoredSummary == "ignoring ISO 8601 timestamps")
        #expect(!options.isExact)
    }

    @Test("a real change next to filtered text still counts, and only it is highlighted")
    func highlightsSkipFilteredText() {
        let options = LineMatchOptions(filters: builtIn("builtin.uuid"))
        let a = "id=0f8fad5b-d9cb-469f-a165-70867728950e name=alpha"
        let b = "id=7c9e6679-7425-40de-944b-e07fc1f90ae7 name=alphb"
        let doc = LineDiff.document(a, b, options: options)
        #expect(doc.stats.modifications == 1)
        let row = doc.allRows[0]
        #expect(row.kind == .modified)
        // Offsets 3..<39 are the UUID; only the final "a"/"b" may be highlighted.
        #expect(row.leftHighlights == [a.count - 1..<a.count])
        #expect(row.rightHighlights == [b.count - 1..<b.count])
    }

    @Test("a line the filters leave blank is ignored like a blank line")
    func commentOnlyLines() {
        let options = LineMatchOptions(filters: builtIn("builtin.slashComment"))
        let a = "let x = 1\nlet y = 2 // old\nreturn x"
        let b = "let x = 1\n    // explain y\nlet y = 2 // new\nreturn x"
        let doc = LineDiff.document(a, b, options: options)
        #expect(doc.isIdentical)
        let added = doc.allRows.filter { $0.leftNumber == nil }
        #expect(added.map(\.rightNumber) == [2])
        #expect(added.allSatisfy { $0.kind == .equal && $0.isIgnored })
        #expect(doc.allRows.compactMap(\.leftNumber) == [1, 2, 3])
        #expect(doc.allRows.compactMap(\.rightNumber) == [1, 2, 3, 4])
        // A truly blank line still needs Ignore Blank Lines.
        #expect(!LineDiff.document("a\nb", "a\n\nb", options: options).isIdentical)
        #expect(options.ignoresLine("  // only a comment"))
        #expect(!options.ignoresLine(""))
        #expect(!options.ignoresLine("code // comment"))
        // URLs aren't comments.
        #expect(!LineDiff.document("see https://a.example", "see https://b.example",
                                   options: options).isIdentical)
    }

    @Test("filters combine with whitespace, case and with each other")
    func combinations() {
        let filters = set(#"\d+"#, #"[a-f]+"#, names: ["numbers", "hex letters"])
        // The two patterns overlap in "12ab34"; the merged span removes all of it.
        #expect(filters.filtered("x=12ab34;") == "x=;")
        #expect(filters.filtered("XYZ") == nil)
        #expect(filters.characterRanges(in: "x=12ab34;") == [2..<8])

        var options = LineMatchOptions(filters: set(#"\d+"#, names: ["numbers"]))
        options.ignoreCase = true
        #expect(LineDiff.document("Count: 1", "count: 22", options: options).isIdentical)
        options.ignoreCase = false
        #expect(!LineDiff.document("Count: 1", "count: 22", options: options).isIdentical)
        options.whitespace = .ignoreAll
        #expect(LineDiff.document("a 1 b", "a b", options: options).isIdentical)

        #expect(LineMatchOptions(ignoreCase: true, filters: filters).ignoredSummary
                == "ignoring case, numbers and hex letters")
        #expect(LineMatchOptions(filters: set("a", "b", "c")).ignoredSummary == "ignoring 3 text filters")
    }

    @Test("filters match by character offsets with emoji and combining marks")
    func characterOffsets() {
        let filters = set("#\\d+")
        let line = "👩‍👩‍👧 e\u{301} #42 done"
        #expect(filters.characterRanges(in: line) == [4..<7])
        #expect(filters.filtered(line) == "👩‍👩‍👧 e\u{301}  done")
    }

    @Test("disabled, empty-matching and invalid filters are skipped")
    func skippedFilters() {
        let filters = TextFilterSet([
            TextFilter(name: "off", pattern: "a", isEnabled: false),
            TextFilter(name: "broken", pattern: "(unclosed"),
            TextFilter(name: "empty", pattern: "x*"),
        ])
        #expect(filters.names == ["empty"])
        #expect(filters.filtered("bbb") == nil)
        #expect(filters.filtered("bxb") == "bb")
        #expect(TextFilter.validationError(for: "(unclosed") != nil)
        #expect(TextFilter.validationError(for: "") != nil)
        #expect(TextFilter.validationError(for: #"\d+"#) == nil)
        #expect(TextFilterSet([]) == .none)
        #expect(LineMatchOptions(filters: TextFilterSet([TextFilter(name: "off", pattern: "a", isEnabled: false)]))
                .isExact)
    }

    @Test("built-in patterns match what their names say")
    func builtInPatterns() {
        #expect(builtIn("builtin.isoTimestamp").filtered("at 2026-01-02T03:04:05.678Z.") == "at .")
        #expect(builtIn("builtin.isoTimestamp").filtered("on 2026-01-02 only") == nil)
        #expect(builtIn("builtin.uuid").filtered("{0F8FAD5B-D9CB-469F-A165-70867728950E}") == "{}")
        #expect(builtIn("builtin.hexAddress").filtered("<Obj: 0x600003a2c1e0>") == "<Obj: >")
        #expect(builtIn("builtin.slashComment").filtered("f(a /* note */, b) // end") == "f(a , b)")
        #expect(builtIn("builtin.hashComment").filtered("key: 1  # note") == "key: 1")
        #expect(builtIn("builtin.hashComment").filtered("# heading") == "")
        #expect(builtIn("builtin.hashComment").filtered("color:#fff a#b") == nil)
        #expect(TextFilter.builtIns.allSatisfy { !$0.isEnabled && $0.isBuiltIn })
        #expect(TextFilter.builtIns.allSatisfy { TextFilter.validationError(for: $0.pattern) == nil })
    }

    @Test("stored filters round-trip and pick up built-ins added later")
    func storage() {
        #expect(TextFilter.decode("") == TextFilter.builtIns)
        #expect(TextFilter.decode("not json") == TextFilter.builtIns)
        var filters = TextFilter.builtIns
        filters[1].isEnabled = true
        let custom = TextFilter(id: "custom", name: "build numbers", pattern: #"build \d+"#)
        filters.append(custom)
        #expect(TextFilter.decode(TextFilter.encode(filters)) == filters)
        // A list saved before a built-in existed gains it, off, ahead of custom filters.
        let older = Array(filters.dropFirst())
        let decoded = TextFilter.decode(TextFilter.encode(older))
        #expect(decoded.map(\.id) == filters.map(\.id))
        #expect(decoded[0].isEnabled == false)
        #expect(decoded[1].isEnabled == true)
        #expect(!custom.isBuiltIn)
    }

    @Test("highlight subtraction splits and trims ranges")
    func subtraction() {
        #expect(subtracting([2..<4], from: [0..<6]) == [0..<2, 4..<6])
        #expect(subtracting([0..<3, 5..<9], from: [1..<4, 6..<8, 10..<12]) == [3..<4, 10..<12])
        #expect(subtracting([], from: [1..<2]) == [1..<2])
    }

    @Test("filtered lines keep every line exactly once and in order (randomized)")
    func randomizedInvariants() {
        var rng = SeededGenerator(seed: 55)
        let vocabulary = ["", "x", "x // c", "// c", "  // d", "y 1", "y 22", "z"]
        let optionSets = [
            LineMatchOptions(filters: set(#"\s*//.*$"#, #"\d+"#)),
            LineMatchOptions(ignoreBlankLines: true, filters: set(#"\s*//.*$"#)),
        ]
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
                let kept = { (lines: [String]) in
                    lines.filter { !options.ignoresLine($0) }.map(options.comparisonKey)
                }
                #expect(LineDiff.stats(for: rows).isIdentical == (kept(a) == kept(b)), "\(a) / \(b)")
            }
        }
    }
}
