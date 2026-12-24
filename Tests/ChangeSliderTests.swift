import Foundation
import Testing
@testable import Differentialis

@Suite("Added and removed blocks line up with the code")
struct ChangeSliderTests {
    /// The 1-based B lines shown as added.
    private func added(_ a: String, _ b: String, options: LineMatchOptions = .exact) -> [Int] {
        LineDiff.rows(a, b, options: options).filter { $0.kind == .inserted }.compactMap(\.rightNumber)
    }

    /// The 1-based A lines shown as removed.
    private func removed(_ a: String, _ b: String) -> [Int] {
        LineDiff.rows(a, b).filter { $0.kind == .deleted }.compactMap(\.leftNumber)
    }

    private let twoFunctions = """
    func first() {
        one()
    }

    func last() {
        three()
    }
    """
    private let threeFunctions = """
    func first() {
        one()
    }

    func middle() {
        two()
    }

    func last() {
        three()
    }
    """

    @Test("a function added between functions is one whole function and the blank line after it")
    func functionBetweenFunctions() {
        #expect(added(twoFunctions, threeFunctions) == [5, 6, 7, 8])
        #expect(removed(threeFunctions, twoFunctions) == [5, 6, 7, 8])
        // The same with CRLF endings, and with tabs.
        #expect(added(twoFunctions.replacingOccurrences(of: "\n", with: "\r\n"),
                      threeFunctions.replacingOccurrences(of: "\n", with: "\r\n")) == [5, 6, 7, 8])
        #expect(added(twoFunctions.replacingOccurrences(of: "    ", with: "\t"),
                      threeFunctions.replacingOccurrences(of: "    ", with: "\t")) == [5, 6, 7, 8])
    }

    @Test("functions with no blank line between them don't share a closing brace")
    func functionWithoutBlankLines() {
        let a = "func first() {\n    one()\n}\nfunc last() {\n    three()\n}"
        let b = "func first() {\n    one()\n}\nfunc middle() {\n    two()\n}\nfunc last() {\n    three()\n}"
        #expect(added(a, b) == [4, 5, 6])
    }

    @Test("a SwiftUI block added between siblings is whole")
    func blockBetweenSiblings() {
        let a = """
        HStack {
            VStack {
                Text("A")
            }
            VStack {
                Text("C")
            }
        }
        """
        let b = """
        HStack {
            VStack {
                Text("A")
            }
            VStack {
                Text("B")
            }
            VStack {
                Text("C")
            }
        }
        """
        #expect(added(a, b) == [5, 6, 7])
        #expect(removed(b, a) == [5, 6, 7])
    }

    @Test("a block between flush-left directives doesn't start at the previous #endif")
    func directives() {
        let a = "func view() {\n#if DEBUG\n    a()\n#endif\n    done()\n}\n"
        let b = "func view() {\n#if DEBUG\n    a()\n#endif\n#if os(macOS)\n    b()\n#endif\n    done()\n}\n"
        #expect(added(a, b) == [5, 6, 7])
    }

    @Test("a member that starts with a repeated annotation is whole, first or in the middle")
    func repeatedAnnotations() {
        let a = "class A {\n    @Override\n    void b() {\n        two();\n    }\n}"
        let b = "class A {\n    @Override\n    void a() {\n        one();\n    }\n"
            + "    @Override\n    void b() {\n        two();\n    }\n}"
        #expect(added(a, b) == [2, 3, 4, 5])

        let tests = "@Test\nfunc a() {\n    one()\n}\n\n@Test\nfunc c() {\n    three()\n}"
        let more = "@Test\nfunc a() {\n    one()\n}\n\n@Test\nfunc b() {\n    two()\n}\n\n@Test\nfunc c() {\n    three()\n}"
        #expect(added(tests, more) == [6, 7, 8, 9, 10])
        // Ignored blank lines still show where the functions are apart.
        #expect(added(tests, more, options: LineMatchOptions(ignoreBlankLines: true)) == [6, 7, 8, 9])
    }

    @Test("blocks at the start and end of a file")
    func fileEdges() {
        let a = "func b() {\n    two()\n}\n"
        #expect(added(a, "func a() {\n    one()\n}\n\n" + a) == [1, 2, 3, 4])
        #expect(added(a, a + "\nfunc c() {\n    three()\n}\n") == [4, 5, 6, 7])
        #expect(added("x\nx", "x\nx\nx") == [3])
    }

    @Test("two added blocks that can meet become one")
    func joining() {
        let a = ["a", "x", "b"], b = ["a", "x", "x", "x", "b"]
        let edits: [Edit] = [.equal(0, 0), .insert(1), .equal(1, 2), .insert(3), .equal(2, 4)]
        let slid = ChangeSlider.slide(edits, a, b, text: { $0[...] })
        #expect(slid == [.equal(0, 0), .equal(1, 1), .insert(2), .insert(3), .equal(2, 4)])
    }

    @Test("a removed line that can meet an added one becomes a replacement")
    func replacement() {
        // "x" was removed above the kept "x" and "y" added below it; the kept one can be either.
        let a = ["a", "x", "x", "b"], b = ["a", "x", "y", "b"]
        let expected: [Edit] = [.equal(0, 0), .equal(1, 1), .delete(2), .insert(2), .equal(3, 3)]
        #expect(ChangeSlider.slide([.equal(0, 0), .delete(1), .equal(2, 1), .insert(2), .equal(3, 3)],
                                   a, b, text: { $0[...] }) == expected)
        // The addition slides up to meet the removal just as well.
        #expect(ChangeSlider.slide([.equal(0, 0), .insert(1), .equal(1, 2), .delete(2), .equal(3, 3)],
                                   ["a", "x", "z", "b"], ["a", "x", "x", "b"], text: { $0[...] })
            == [.equal(0, 0), .equal(1, 1), .delete(2), .insert(2), .equal(3, 3)])
    }

    @Test("added lines don't slide in front of a replacement and shift its line pairs")
    func replacementKeepsItsPairs() {
        // The best edge by indentation would be right above the edited line.
        let a = ["    x", "old(1)"], b = ["    x", "    x", "old(2)"]
        let edits: [Edit] = [.insert(0), .equal(0, 1), .delete(1), .insert(2)]
        #expect(ChangeSlider.slide(edits, a, b, text: { $0[...] }) == edits)
    }

    @Test("with relaxed matching, a line keeps the exact copy it was paired with")
    func relaxedMatching() {
        let options = LineMatchOptions(whitespace: .trimEdges)
        let a = "if a {\n    run()\n}"
        let b = "if a {\n    if b {\n        run()\n    }\n}"
        let rows = LineDiff.rows(a, b, options: options)
        #expect(rows.last?.leftNumber == 3 && rows.last?.rightNumber == 5)
        #expect(rows.last?.isIgnored == false)
    }

    @Test("the patch places blocks where the diff shows them")
    func patchAgrees() {
        let hunks = UnifiedPatch.hunks(twoFunctions, threeFunctions, context: 0)
        #expect(hunks.count == 1)
        #expect(hunks.first?.newStart == 4)
        #expect(hunks.first?.body == ["+func middle() {", "+    two()", "+}", "+"])
    }

    @Test("sliding keeps a valid alignment with as many unchanged lines")
    func invariants() {
        var rng = SeededGenerator(seed: 166)
        let vocabulary = ["", "}", "    }", "{", "    run()", "\tif x {", "end"]
        for _ in 0..<3_000 {
            let a = (0..<Int.random(in: 0...14, using: &rng)).map { _ in vocabulary.randomElement(using: &rng)! }
            var b = a
            for _ in 0..<Int.random(in: 0...5, using: &rng) {
                let index = Int.random(in: 0...b.count, using: &rng)
                if Bool.random(using: &rng) || index == b.count {
                    b.insert(vocabulary.randomElement(using: &rng)!, at: index)
                } else {
                    b.remove(at: index)
                }
            }
            let edits = myersDiff(a, b)
            let slid = ChangeSlider.slide(edits, a, b, text: { $0[...] })
            var nextA = 0, nextB = 0, unchanged = 0
            for edit in slid {
                switch edit {
                case let .equal(i, j):
                    #expect(i == nextA && j == nextB && a[i] == b[j])
                    nextA += 1; nextB += 1; unchanged += 1
                case let .delete(i):
                    #expect(i == nextA)
                    nextA += 1
                case let .insert(j):
                    #expect(j == nextB)
                    nextB += 1
                }
            }
            #expect(nextA == a.count && nextB == b.count, "a: \(a) b: \(b)")
            #expect(unchanged == edits.filter { if case .equal = $0 { true } else { false } }.count)
        }
    }

    @Test("a file of repeated lines stays fast")
    func repeatedLines() {
        let a = (0..<60_000).map { $0 % 2 == 0 ? "x" : "" }
        var b = a
        for index in stride(from: 1_000, to: 59_000, by: 100).reversed() { b.insert(contentsOf: ["x", ""], at: index) }
        var edits: [Edit] = []
        var i = 0
        // One added pair every hundred lines, each free to slide over all the lines around it.
        for j in b.indices {
            if i < a.count, (j % 102 < 100 || b.count - j == a.count - i), a[i] == b[j] {
                edits.append(.equal(i, j)); i += 1
            } else {
                edits.append(.insert(j))
            }
        }
        let elapsed = ContinuousClock().measure { _ = ChangeSlider.slide(edits, a, b, text: { $0[...] }) }
        #expect(elapsed < .seconds(5), "took \(elapsed)")
    }
}
