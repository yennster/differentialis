import Testing
import Foundation
@testable import Differentialis

@Suite("Merge syntax")
struct MergeSyntaxTests {
    private let swift = MergeSyntax.Languages(left: .swift, base: nil, right: nil, fallback: nil)!

    /// Each line's token kinds, for one part of a hunk.
    private func kinds(_ syntax: MergeSyntax, _ hunk: MergeHunk,
                       _ part: MergeSearchPart = .chosen) -> [[SyntaxTokenKind]] {
        syntax.tokens(for: hunk, part: part).map { $0.map(\.kind) }
    }

    @Test func aSideWithoutALanguageBorrowsOne() {
        let mixed = MergeSyntax.Languages(left: nil, base: .python, right: .swift, fallback: .json)
        #expect(mixed?.left == .swift)
        #expect(mixed?.base == .python)
        #expect(MergeSyntax.Languages(left: nil, base: nil, right: nil, fallback: .json)?.right == .json)
        #expect(MergeSyntax.Languages(left: nil, base: nil, right: nil, fallback: nil) == nil)
    }

    @Test func stateCarriesAcrossHunksPerSide() throws {
        // Left opens a comment in the conflict; Right doesn't.
        let hunks = ThreeWayMerge.merge(base: "a\nlet x = 1\n*/ let y", left: "/*\nlet x = 1\n*/ let y",
                                        right: "b\nlet x = 1\n*/ let y")
        let syntax = try #require(MergeSyntax(hunks: hunks, languages: swift))
        let conflict = try #require(hunks.first { $0.isConflict })
        let shared = try #require(hunks.first { $0.resolution == .unchanged })
        #expect(kinds(syntax, conflict, .left) == [[.comment]])
        #expect(kinds(syntax, conflict, .right) == [[]])
        #expect(kinds(syntax, shared) == [[.comment], [.comment, .keyword]])
        #expect(kinds(syntax, shared, .right) == [[.keyword, .number], [.keyword]])
    }

    @Test func chosenLinesFollowTheChoice() throws {
        let hunks = ThreeWayMerge.merge(base: "x", left: "let a\n// l", right: "2")
        var hunk = try #require(hunks.first { $0.isConflict })
        let syntax = try #require(MergeSyntax(hunks: hunks, languages: swift))
        let left: [[SyntaxTokenKind]] = [[.keyword], [.comment]]
        let expected: [(MergeResolution, [[SyntaxTokenKind]])] = [
            (.takeLeft, left), (.takeRight, [[.number]]), (.takeBase, [[]]),
            (.takeBoth, left + [[.number]]), (.takeBothRightFirst, [[.number]] + left),
        ]
        for (choice, kinds) in expected {
            hunk.choose(choice)
            #expect(self.kinds(syntax, hunk) == kinds, "\(choice)")
            #expect(hunk.chosen.count == kinds.count)
        }
        // The same edit on both sides is taken once.
        let same = ThreeWayMerge.merge(base: "x", left: "1", right: "1")
        let once = try #require(MergeSyntax(hunks: same, languages: swift))
        #expect(kinds(once, same[0]) == [[.number]])
    }

    @Test func autoMergedLinesAreColored() throws {
        let hunks = ThreeWayMerge.merge(base: "let a = f(1, 2)", left: "let a = f(9, 2)", right: "let a = f(1, 8)")
        var hunk = try #require(hunks.first { $0.autoMerged != nil })
        let syntax = try #require(MergeSyntax(hunks: hunks, languages: swift))
        hunk.choose(.autoMerged)
        #expect(hunk.chosen == ["let a = f(9, 8)"])
        #expect(kinds(syntax, hunk) == [[.keyword, .number, .number]])
    }

    @Test func emptyAndOversizedMerges() {
        #expect(MergeSyntax(hunks: [], languages: swift) != nil)
        let huge = String(repeating: "x", count: SyntaxHighlighter.maxTextLength)
        let hunks = ThreeWayMerge.merge(base: huge, left: huge, right: huge)
        #expect(MergeSyntax(hunks: hunks, languages: swift) == nil)
    }
}
