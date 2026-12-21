import Testing
import Foundation
@testable import Differentialis

@Suite("Moved lines")
struct MovedLinesTests {
    private let helper = """
        func greet(name: String) -> String {
            let greeting = "Hello, " + name
            return greeting + "!"
        }
        """
    /// Unchanged code the moved block travels past.
    private let other = (1...6).map { "let setting\($0) = defaults.integer(forKey: \"key\($0)\")" }
        .joined(separator: "\n")

    private func rows(_ a: String, _ b: String, options: LineMatchOptions = .exact) -> [DiffRow] {
        LineDiff.document(a, b, options: options, detectMoves: true).allRows
    }

    private func moved(_ rows: [DiffRow], _ kind: DiffRow.Kind) -> [DiffRow] {
        rows.filter { $0.kind == kind && $0.move != nil }
    }

    @Test("a block moved unchanged pairs every line with no highlights")
    func movedUnchanged() {
        let result = rows(helper + "\n" + other + "\n", other + "\n" + helper + "\n")
        let deleted = moved(result, .deleted), inserted = moved(result, .inserted)
        #expect(deleted.count == 4)
        #expect(inserted.count == 4)
        #expect(deleted.map { $0.move!.counterpart } == [7, 8, 9, 10])
        #expect(inserted.map { $0.move!.counterpart } == [1, 2, 3, 4])
        #expect(deleted.allSatisfy { $0.leftHighlights.isEmpty })
        #expect(inserted.allSatisfy { $0.rightHighlights.isEmpty })
        #expect(deleted.map { $0.move!.startsBlock } == [true, false, false, false])
        #expect(inserted.map { $0.move!.startsBlock } == [true, false, false, false])
        #expect(deleted.allSatisfy { $0.move!.otherLines == 7...10 && $0.move!.block == 0 })
        #expect(inserted.allSatisfy { $0.move!.otherLines == 1...4 && $0.move!.block == 0 })
    }

    @Test("an edit inside moved code is highlighted against its original line")
    func movedAndEdited() {
        let edited = helper.replacingOccurrences(of: "\"Hello, \"", with: "\"Hi, \"")
        let result = rows(helper + "\n" + other + "\n", other + "\n" + edited + "\n")
        let deleted = moved(result, .deleted), inserted = moved(result, .inserted)
        #expect(deleted.count == 4)
        let changedLeft = deleted.filter { !$0.leftHighlights.isEmpty }
        let changedRight = inserted.filter { !$0.rightHighlights.isEmpty }
        #expect(changedLeft.map(\.leftNumber) == [2])
        #expect(changedRight.map(\.rightNumber) == [8])
        let left = Array(changedLeft[0].leftText!)
        let highlighted = changedLeft[0].leftHighlights.flatMap { left[$0] }
        #expect(String(highlighted).allSatisfy { "ello".contains($0) })
    }

    @Test("re-indented moved code still pairs; indentation is highlighted only when it counts")
    func reindented() {
        let indented = helper.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")
        let a = helper + "\n" + other + "\n"
        let b = other + "\nenum Box {\n" + indented + "\n}\n"
        let exact = rows(a, b)
        #expect(moved(exact, .deleted).count == 4)
        // The closing brace pairs with the function's own, not the enum's after it.
        #expect(moved(exact, .inserted).map(\.rightNumber) == [8, 9, 10, 11])
        // Four spaces were added to each line, and only they are highlighted.
        #expect(moved(exact, .inserted).allSatisfy { row in
            let text = Array(row.rightText!)
            let added = row.rightHighlights.flatMap { text[$0] }
            return added.count == 4 && added.allSatisfy { $0 == " " }
        })
        let relaxed = rows(a, b, options: LineMatchOptions(whitespace: .trimEdges))
        #expect(moved(relaxed, .deleted).count == 4)
        #expect(moved(relaxed, .inserted).allSatisfy { $0.rightHighlights.isEmpty })
    }

    @Test("a line added inside a moved block stays a plain insertion")
    func lineAddedInside() {
        var lines = helper.split(separator: "\n").map(String.init)
        lines.insert("    print(\"debug\")", at: 2)
        let result = rows(helper + "\n" + other + "\n", other + "\n" + lines.joined(separator: "\n") + "\n")
        #expect(moved(result, .deleted).count == 4)
        #expect(moved(result, .inserted).count == 4)
        let added = result.first { $0.rightText == "    print(\"debug\")" }
        #expect(added?.kind == .inserted)
        #expect(added?.move == nil)
        #expect(moved(result, .deleted).first?.move?.otherLines == 7...11)
    }

    @Test("short or trivial runs are not moves")
    func tooSmall() {
        // Two lines: under the minimum.
        let two = "let alpha = computeAlpha()\nlet beta = computeBeta()"
        #expect(moved(rows(two + "\n" + other + "\n", other + "\n" + two + "\n"), .deleted).isEmpty)
        // Braces and blank lines: no real content.
        let braces = "}\n}\n\n}\n}"
        #expect(moved(rows(braces + "\n" + other + "\n", other + "\n" + braces + "\n"), .deleted).isEmpty)
    }

    @Test("an unrelated deletion and insertion are not paired")
    func unrelated() {
        let a = "one\n" + helper + "\nend\n"
        let b = "one\n" + other + "\nend\n"
        let result = rows(a, b)
        #expect(result.allSatisfy { $0.move == nil })
    }

    @Test("a pure move keeps every row's kind, numbers, text, and the stats")
    func rowsUnchanged() {
        let a = helper + "\n" + other + "\n", b = other + "\n" + helper + "\n"
        let plain = LineDiff.document(a, b, options: .exact)
        let annotated = LineDiff.document(a, b, options: .exact, detectMoves: true)
        #expect(plain.allRows.allSatisfy { $0.move == nil })
        #expect(plain.stats == annotated.stats)
        #expect(plain.allRows.map(\.kind) == annotated.allRows.map(\.kind))
        #expect(plain.allRows.map(\.leftNumber) == annotated.allRows.map(\.leftNumber))
        #expect(plain.allRows.map(\.rightNumber) == annotated.allRows.map(\.rightNumber))
        #expect(plain.allRows.map(\.leftText) == annotated.allRows.map(\.leftText))
        // Sections hold the annotated rows too, not stale copies.
        let sectionRows = annotated.sections.flatMap { section -> [DiffRow] in
            switch section {
            case .rows(let rows): return rows
            case .gap(_, _, let rows): return rows
            }
        }
        #expect(sectionRows.filter { $0.move != nil }.count == 8)
    }

    @Test("two blocks moved to different places get their own numbers")
    func twoBlocks() {
        let third = """
            enum Mode {
                case light
                case dark
            }
            """
        // Both blocks move past the unchanged code and also swap places with each other.
        let a = helper + "\n" + third + "\n" + other + "\n"
        let b = other + "\n" + third + "\n" + helper + "\n"
        let result = rows(a, b)
        let blocks = Set(moved(result, .deleted).map { $0.move!.block })
        #expect(blocks == [0, 1])
        // Numbered in A's order: the helper (A's lines 1–4) is block 0.
        #expect(result.first { $0.leftNumber == 1 }?.move?.block == 0)
        #expect(result.first { $0.leftNumber == 5 }?.move?.block == 1)
    }

    @Test("a block duplicated into two places moves to only one of them")
    func duplicated() {
        let result = rows(helper + "\n" + other + "\n", helper + "\n" + other + "\n" + helper + "\n" + helper + "\n")
        // The first copy stays put; the other two are plain insertions, since nothing was deleted.
        #expect(result.allSatisfy { $0.move == nil })
        let moving = rows(helper + "\n" + other + "\n", other + "\n" + helper + "\n" + "// gap\n" + helper + "\n")
        #expect(moved(moving, .deleted).count == 4)
        #expect(moved(moving, .inserted).count == 4)
    }

    @Test("NFC and NFD spellings differ inside a moved block")
    func normalization() {
        let nfc = "let café = \"au lait\"\nlet price = 3\nlet size = \"large\""
        let nfd = nfc.replacingOccurrences(of: "é", with: "e\u{301}")
        #expect(!nfc.hasSameBytes(as: nfd))
        let result = rows(nfc + "\n" + other + "\n", other + "\n" + nfd + "\n")
        let deleted = moved(result, .deleted)
        #expect(deleted.count == 3)
        #expect(deleted.filter { !$0.leftHighlights.isEmpty }.map(\.leftNumber) == [1])
    }

    @Test("ignored blank lines inside a moved block don't break it")
    func ignoredBlankLines() {
        let spaced = helper.replacingOccurrences(of: "{\n", with: "{\n\n")
        let result = rows(spaced + "\n" + other + "\n", other + "\n" + helper + "\n",
                          options: LineMatchOptions(ignoreBlankLines: true))
        #expect(moved(result, .deleted).count == 4)
        #expect(moved(result, .inserted).count == 4)
    }

    @Test("a move with new code written in its old place splits the paired row")
    func movedAndReplaced() {
        let replacement = """
            func greetAll(names: [String]) -> String {
                names.map { greet(name: $0) }.joined()
            }
            """
        let a = helper + "\n" + other + "\n", b = replacement + "\n" + other + "\n" + helper + "\n"
        let plain = LineDiff.rows(a, b, options: .exact)
        #expect(plain.contains { $0.kind == .modified })   // greet ~ greetAll, before the pass
        let result = rows(a, b)
        // greet's closing brace stays aligned with greetAll's, as an unchanged line.
        #expect(moved(result, .deleted).map(\.leftNumber) == [1, 2, 3])
        #expect(moved(result, .inserted).map(\.rightNumber) == [10, 11, 12])
        #expect(!result.contains { $0.kind == .modified })
        // greetAll is a plain insertion where greet was, with nothing highlighted.
        let added = result.filter { $0.kind == .inserted && $0.move == nil }
        #expect(added.map(\.rightNumber) == [1, 2, 13])
        #expect(added.allSatisfy { $0.rightHighlights.isEmpty })
        let stats = LineDiff.document(a, b, options: .exact, detectMoves: true).stats
        #expect(stats.modifications == 0)
        #expect(stats.deletions == 3 && stats.insertions == 6)
    }

    @Test("a line removed from moved code doesn't stop the next edited line pairing")
    func removedThenEdited() {
        let original = """
            func average(of values: [Int]) -> Int {
                let total = values.reduce(0, +)
                print("debugging the average function")
                let average = total / values.count
                return average
            }
            """
        let edited = """
            func average(of values: [Int]) -> Int {
                let total = values.reduce(0, +)
                let average = total / max(1, values.count)
                return average
            }
            """
        let result = rows(original + "\n" + other + "\n", other + "\n" + edited + "\n")
        let average = result.first { $0.leftText?.contains("let average") == true }
        #expect(average?.move?.counterpart == 9)
        // Only text was added to the line, so the highlight is on B's side.
        let averageB = result.first { $0.rightText?.contains("max(1") == true }
        #expect(averageB?.move?.counterpart == 4)
        #expect(averageB?.rightHighlights.isEmpty == false)
        let debug = result.first { $0.leftText?.contains("print") == true }
        #expect(debug?.kind == .deleted)
        #expect(debug?.move == nil)
        #expect(moved(result, .deleted).count == 5)
    }

    @Test("lines rewritten in place are edits, not moves")
    func inPlace() {
        let renamed = helper.replacingOccurrences(of: "greeting", with: "message")
        let result = rows("// top\n" + helper + "\n// bottom\n", "// top\n" + renamed + "\n// bottom\n")
        #expect(result.allSatisfy { $0.move == nil })
    }

    @Test("with case ignored, a moved line's case-only differences aren't highlighted")
    func ignoreCase() {
        let edited = helper.replacingOccurrences(of: "let greeting = \"Hello, \" + name",
                                                 with: "LET greeting = \"Hi, \" + name")
        let a = helper + "\n" + other + "\n", b = other + "\n" + edited + "\n"
        let exact = rows(a, b).first { $0.rightText?.hasPrefix("    LET") == true }
        let relaxed = rows(a, b, options: LineMatchOptions(ignoreCase: true))
            .first { $0.rightText?.hasPrefix("    LET") == true }
        #expect(exact?.move != nil && relaxed?.move != nil)
        #expect(exact?.rightHighlights.contains { $0.contains(4) } == true)      // "L" of LET
        #expect(relaxed?.rightHighlights.contains { $0.contains(4) } == false)
        #expect(relaxed?.rightHighlights.isEmpty == false)                         // Hi vs Hello
    }

    @Test("text-filter matches inside moved lines aren't highlighted")
    func filters() {
        let filters = TextFilterSet([TextFilter(name: "IDs", pattern: "id-[0-9]+")])
        let block = """
            let first = lookup("id-111", in: store)
            let second = lookup("id-222", in: store)
            let third = lookup("id-333", in: store)
            """
        let a = block + "\n" + other + "\n"
        let b = other + "\n" + block.replacingOccurrences(of: "id-222", with: "id-999") + "\n"
        let result = rows(a, b, options: LineMatchOptions(filters: filters))
        #expect(moved(result, .deleted).count == 3)
        #expect(moved(result, .inserted).allSatisfy { $0.rightHighlights.isEmpty })
    }

    @Test("many small blocks sharing lines with one big one stay fast")
    func boundedWork() {
        // A big deleted block, and inserted pairs of its lines in reverse order between unchanged
        // anchors: every pair shares lines with the big block, but none is a move.
        let big = (0..<2_500).map { "let unique\($0) = source.value(at: \($0))" }
        let anchors = (0..<600).map { "anchor line \($0)" }
        let a = (big + anchors).joined(separator: "\n")
        var bLines: [String] = []
        for index in anchors.indices {
            let last = big.count - 1 - 2 * index
            bLines += [anchors[index], big[last], big[last - 1]]
        }
        let b = bLines.joined(separator: "\n")
        let rows = LineDiff.rows(a, b, options: .exact)
        let start = Date()
        _ = MovedLines.annotate(rows)
        // About 0.1 s in a debug build; about 10 s before the work was bounded.
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test("a long rewritten stretch between shared lines stays fast")
    func boundedPairing() {
        // Shared head and tail lines around 600 unrelated lines on each side, in different
        // changes: every changed line looks for an edited partner, but only among the next few.
        var state: UInt64 = 42
        func line() -> String {
            String((0..<60).map { _ -> Character in
                state = state &* 6_364_136_223_846_793_005 &+ 1
                return Character(UnicodeScalar(UInt8(97 + (state >> 33) % 26)))
            })
        }
        let head = ["let header = makeHeader(for: document)", "let body = makeBody(for: document)"]
        let tail = ["let footer = makeFooter(for: document)", "return render(header, body, footer)"]
        let separators = (0..<10).map { "separator line number \($0)" }
        let oldMiddle: [String] = (0..<600).map { _ in line() }
        let newMiddle: [String] = (0..<600).map { _ in line() }
        var aLines: [String] = head
        aLines += oldMiddle
        aLines += tail
        aLines += separators
        var bLines: [String] = separators
        bLines += head
        bLines += newMiddle
        bLines += tail
        let a = aLines.joined(separator: "\n"), b = bLines.joined(separator: "\n")
        let rows = LineDiff.rows(a, b, options: .exact)
        let start = Date()
        _ = MovedLines.annotate(rows)
        // Several seconds before the pairing window was bounded; a fraction of a second now.
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test("an edited line beside a move's end pairs even across a long insertion")
    func shortDeletesLongInserts() {
        let start = ["let scaleFactorForWidth = layout.width * 2", "let scaleFactorForHeight = layout.height * 2",
                     "let offsetFromOrigin = layout.origin.offset"]
        let end = ["let renderedImage = renderer.draw(in: canvas)", "let compressedImage = compressor.pack(renderedImage)",
                   "let uploadedImage = uploader.send(compressedImage)", "return uploadedImage.identifier"]
        let removed = ["log(\"rendering started\")", "log(\"canvas ready\")", "let image = draw(scale: 2)"]
        let added = (0..<30).map { "registry.register(handlerNumber\($0), priority: \($0 % 3))" } + ["let image = draw(scale: 3)"]
        // More unchanged code than the block holds, so the block is what moved.
        let stay: [String] = (1...12).map { "let option\($0) = configuration.value(named: \"option\($0)\")" }
        var aLines = start
        aLines += removed
        aLines += end
        aLines += stay
        var bLines = stay
        bLines += start
        bLines += added
        bLines += end
        let result = rows(aLines.joined(separator: "\n"), bLines.joined(separator: "\n"))
        let edited = result.first { $0.leftText == "let image = draw(scale: 2)" }
        #expect(edited?.move?.counterpart == 12 + 3 + 31)
        // 30 new lines split the move in two; the edited line joins the part after them.
        let renderBlock = result.first { $0.leftText == end[0] }?.move?.block
        #expect(edited?.move?.block == renderBlock)
        #expect(edited?.move?.startsBlock == true)
    }

    @Test("split rows read as a run of deletions, then insertions")
    func splitOrder() {
        let replacement = """
            func greetAll(names: [String]) -> String {
                let greetings = names.map { greet(name: $0) }
                return greetings.joined()
            }
            """
        let result = rows(helper + "\n" + other + "\n", replacement + "\n" + other + "\n" + helper + "\n")
        let head = result.prefix { $0.kind != .equal }.map(\.kind)
        #expect(head == [.deleted, .deleted, .deleted, .inserted, .inserted, .inserted])
    }

    @Test("huge change runs skip the pass")
    func tooLarge() {
        // The same block deleted and inserted, padded past the limit with more of the same.
        let count = MovedLines.maximumLines / 2 + 10
        let block = (0..<count).map { "let value\($0) = compute(\($0))" }
        let rows = block.enumerated().map {
            DiffRow(kind: .deleted, leftNumber: $0.offset + 1, rightNumber: nil, leftText: $0.element, rightText: nil)
        } + [DiffRow(kind: .equal, leftNumber: count + 1, rightNumber: 1, leftText: "x", rightText: "x")]
          + block.enumerated().map {
            DiffRow(kind: .inserted, leftNumber: nil, rightNumber: $0.offset + 2, leftText: nil, rightText: $0.element)
        }
        #expect(MovedLines.annotate(rows).allSatisfy { $0.move == nil })
        // Under the limit, the same shape is a move.
        let small = Array(rows[(count - 5)..<count]) + [rows[count]] + Array(rows[(2 * count - 4)...])
        #expect(MovedLines.annotate(small).contains { $0.move != nil })
    }

    @Test("randomized edits: moves pair both ways and never change the rows")
    func randomized() {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let vocabulary = ["}", "", "return value", "let total = items.count", "print(total)",
                          "if flag { run() }", "case .some(let x): handle(x)", "guard ok else { return }"]
        var movesFound = 0
        for _ in 0..<200 {
            let a = (0..<(5 + next(30))).map { _ in vocabulary[next(vocabulary.count)] + (next(3) == 0 ? " // \(next(5))" : "") }
            var b = a
            for _ in 0..<next(4) {   // cut a run and paste it elsewhere, maybe editing a line
                guard b.count > 4 else { break }
                let start = next(b.count - 3), length = 1 + next(min(6, b.count - start))
                var run = Array(b[start..<(start + length)])
                b.removeSubrange(start..<(start + length))
                if next(2) == 0 { run[next(run.count)] += " edited" }
                b.insert(contentsOf: run, at: next(b.count + 1))
            }
            if next(2) == 0 { b.insert("brand new line \(next(100))", at: next(b.count + 1)) }
            let left = a.joined(separator: "\n"), right = b.joined(separator: "\n")
            let plain = LineDiff.rows(left, right, options: .exact)
            let annotated = MovedLines.annotate(plain)
            // Every line keeps its place and text on its side; only a modified row may split.
            #expect(plain.compactMap(\.leftNumber) == annotated.compactMap(\.leftNumber))
            #expect(plain.compactMap(\.rightNumber) == annotated.compactMap(\.rightNumber))
            #expect(plain.compactMap(\.leftText) == annotated.compactMap(\.leftText))
            #expect(plain.compactMap(\.rightText) == annotated.compactMap(\.rightText))
            #expect(plain.filter { $0.kind == .equal }.count == annotated.filter { $0.kind == .equal }.count)
            #expect(annotated.filter { $0.kind == .modified }.allSatisfy { $0.move == nil })
            movesFound += annotated.filter { $0.move != nil }.count
            let deletedByLine = Dictionary(uniqueKeysWithValues: annotated.compactMap { row in
                row.kind == .deleted ? row.leftNumber.map { ($0, row) } : nil })
            let insertedByLine = Dictionary(uniqueKeysWithValues: annotated.compactMap { row in
                row.kind == .inserted ? row.rightNumber.map { ($0, row) } : nil })
            for row in annotated {
                guard let move = row.move else { continue }
                #expect(row.kind == .deleted || row.kind == .inserted)
                let partner = row.kind == .deleted ? insertedByLine[move.counterpart] : deletedByLine[move.counterpart]
                #expect(partner?.move?.block == move.block)
                #expect(partner?.move?.counterpart == (row.kind == .deleted ? row.leftNumber : row.rightNumber))
                #expect(move.otherLines.contains(move.counterpart))
            }
        }
        // The edits above move whole runs of lines often enough that some must be found.
        #expect(movesFound > 50)
    }
}
