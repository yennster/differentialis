import Foundation
import Testing
@testable import Differentialis

@Suite("Colors while editing")
struct EditorSyntaxTests {
    /// Text and its tokens, edited together.
    private struct Editor {
        var text: [UInt16]
        var syntax: EditorSyntax
        /// UTF-16 units the last edit read.
        var unitsRead = 0
        /// The lines it says it recolored.
        var recolored = 0..<0

        init(_ text: String, _ language: SyntaxLanguage) throws {
            self.text = Array(text.utf16)
            syntax = try #require(EditorSyntax(text: text, language: language))
        }

        mutating func replace(_ range: Range<Int>, with new: String, budget: Int = .max) {
            text.replaceSubrange(range, with: new.utf16)
            let text = text
            var read = 0
            recolored = syntax.replace(EditedSpan(old: range, newLength: new.utf16.count), budget: budget) {
                read += $0.count
                return Array(text[$0])
            }
            unitsRead = read
        }

        mutating func insert(_ new: String, at offset: Int) { replace(offset..<offset, with: new) }

        var string: String { String(decoding: text, as: UTF16.self) }
    }

    /// The color of every UTF-16 unit, read run by run as the editor draws them.
    private func colors(_ syntax: EditorSyntax, length: Int) -> [SyntaxTokenKind?] {
        var result: [SyntaxTokenKind?] = []
        while result.count < length {
            let run = syntax.run(at: result.count)
            guard run.range.contains(result.count) else { return result }
            result += Array(repeating: run.kind, count: min(run.range.upperBound, length) - result.count)
        }
        return result
    }

    /// What the diff's own tokens say about every UTF-16 unit of `text`.
    private func expected(_ text: String, _ language: SyntaxLanguage) -> [SyntaxTokenKind?] {
        var result = [SyntaxTokenKind?](repeating: nil, count: text.utf16.count)
        let lines = LineDiff.split(text), spans = TwoWayMerge.lineSpans(in: text)
        for (index, tokens) in SyntaxHighlighter.tokenize(text: text, language: language).enumerated() {
            var offset = spans[index].start, character = 0
            for next in lines[index] {
                for token in tokens where token.range.contains(character) {
                    for unit in 0..<next.utf16.count { result[offset + unit] = token.kind }
                }
                offset += next.utf16.count
                character += 1
            }
        }
        return result
    }

    @Test("a whole text gets the diff's colors, past emoji and with every line ending",
          arguments: ["\n", "\r\n", "\r"])
    func wholeText(ending: String) throws {
        let text = ["#!/usr/bin/env swift", "let a = \"👩‍👩‍👧 é\" // cafe\u{301}", "/* one", "", "two */ var b = 12", ""]
            .joined(separator: ending)
        let syntax = try #require(EditorSyntax(text: text, language: .swift))
        let shown = colors(syntax, length: text.utf16.count)
        #expect(shown == expected(text, .swift))
        #expect(Set(shown).isSuperset(of: [.comment, .keyword, .string, .number]))
    }

    @Test("opening and closing a comment recolors the lines below")
    func commentBelow() throws {
        var editor = try Editor("let a = 1\nlet b = 2\nlet c = 3\n", .swift)
        editor.insert("/*", at: 0)
        #expect(colors(editor.syntax, length: 20).allSatisfy { $0 == .comment || $0 == nil })
        #expect(editor.syntax.run(at: 22).kind == .comment)
        editor.replace(0..<2, with: "")
        #expect(editor.syntax.run(at: 20).kind == .keyword)
        #expect(colors(editor.syntax, length: editor.text.count) == expected(editor.string, .swift))
    }

    @Test("a keystroke in a large text reads only its own line")
    func typingIsLocal() throws {
        var editor = try Editor(String(repeating: "let value = compute(1, \"two\") // three\n", count: 5_000), .swift)
        let middle = 39 * 2_500 + 4
        for character in ["x", " ", "\n", "9"] {
            editor.insert(character, at: middle)
            #expect(editor.unitsRead < 200, "\(character.debugDescription)")
            #expect(editor.recolored.count < 200)
        }
        #expect(editor.syntax.isComplete)
    }

    @Test("an edit that recolors more than its budget says so, and keeps its place")
    func budget() throws {
        let line = "let a = 1\n"
        var editor = try Editor(String(repeating: line, count: 1_000), .swift)
        editor.replace(0..<0, with: "/*", budget: 500)
        #expect(!editor.syntax.isComplete)
        #expect(editor.unitsRead < 1_000)
        #expect(editor.syntax.run(at: 100).kind == .comment)
        // Lines it didn't get to are colored as before, where they are now.
        let far = 2 + line.utf16.count * 900
        #expect(editor.syntax.run(at: far).range == far..<(far + 3))
        #expect(editor.syntax.run(at: far).kind == .keyword)
        editor.replace(0..<2, with: String(repeating: line, count: 100), budget: 500)
        #expect(!editor.syntax.isComplete)
        #expect(editor.syntax.run(at: line.utf16.count * 1_050).kind == .keyword)
    }

    @Test("a text that's too large, or a line that is, stays plain")
    func limits() throws {
        let huge = String(repeating: "x", count: SyntaxHighlighter.maxTextLength + 1)
        #expect(EditorSyntax(text: huge, language: .swift) == nil)
        let long = "let a = \"" + String(repeating: "x", count: SyntaxHighlighter.maxLineLength) + "\"\n"
        let editor = try Editor(long + "let b = 1", .swift)
        #expect(colors(editor.syntax, length: editor.text.count) == expected(long + "let b = 1", .swift))
        #expect(editor.syntax.run(at: 0).kind == nil)
    }

    @Test("a long line counts against the budget when it has to be read, and costs nothing when it doesn't")
    func longLines() throws {
        let long = String(repeating: "x = 1;", count: 10_000)
        var script = try Editor("<script>\n" + long + "\n</script>\n<b>", .html)
        script.replace(20..<20, with: "y", budget: EditorSyntax.editBudget)
        #expect(!script.syntax.isComplete)
        #expect(script.syntax.run(at: script.text.count - 2).kind == expected(script.string, .html)[script.text.count - 2])

        var comment = try Editor("/*\n" + long + "\n*/\nlet a = 1", .swift)
        comment.replace(20..<20, with: "y", budget: EditorSyntax.editBudget)
        #expect(comment.syntax.isComplete)
        #expect(colors(comment.syntax, length: comment.text.count) == expected(comment.string, .swift))
    }

    private static let pieces: [(SyntaxLanguage, [String])] = [
        (.swift, ["\"\"\"", "\"", "/*", "*/", "//", "\\(", ")", "let x = 1", "👩‍👩‍👧", "e\u{301}", "#!/bin/sh"]),
        (.shell, ["<<EOF", "EOF", "#", "$x", "'", "\"", "if", "#!/bin/sh"]),
        (.markdown, ["```swift", "```", "# ", "let x = 1", "`a`", "é"]),
        (.html, ["<script>", "</script>", "<a href=\"", "\">", "<!--", "-->", "let x = 1", "<style>", "</style>"]),
        (.yaml, ["key: |", "  text", "a: 1", "- ", "#"]),
        (.diff, ["@@ -1,2 +1,2 @@", "-old", "+new", " same", "--- a", "+++ b"]),
        (.python, ["'''", "\"\"\"", "#", "def f():", "f\"{x}\""]),
    ]

    @Test("after any edits, the colors are those of the text read afresh")
    func randomEdits() throws {
        var random = SeededGenerator(seed: 107)
        for round in 0..<350 {
            let (language, words) = Self.pieces[round % Self.pieces.count]
            let pieces = words + ["\n", "\n", "\r\n", "\r", " ", "x"]
            func text(_ count: Int) -> String {
                (0..<count).map { _ in pieces.randomElement(using: &random)! }.joined()
            }
            var editor = try Editor(text(30), language)
            /// Starts where `editor` did, and gets all its edits as one.
            var late = editor
            var missed: EditedSpan?
            for _ in 0..<12 {
                let lower = Int.random(in: 0...editor.text.count, using: &random)
                let upper = min(editor.text.count, lower + Int.random(in: 0...12, using: &random))
                let new = text(Int.random(in: 0...3, using: &random))
                let before = colors(editor.syntax, length: editor.text.count)
                editor.replace(lower..<upper, with: new)
                let edit = EditedSpan(old: lower..<upper, newLength: new.utf16.count)
                missed = missed?.followed(by: edit) ?? edit
                let length = editor.text.count
                let shown = colors(editor.syntax, length: length)
                let below = before.count + edit.delta - editor.recolored.upperBound
                let kept = shown.prefix(editor.recolored.lowerBound).elementsEqual(before.prefix(editor.recolored.lowerBound))
                    && shown.suffix(below).elementsEqual(before.suffix(below))
                #expect(kept, "recolored more than \(editor.recolored)")
                let fresh = EditorSyntax(text: editor.string, language: language)
                // An edit can split an emoji, which then reads as one unit, as before.
                let same = shown == colors(try #require(fresh), length: length)
                #expect(same, "\(language) \(edit) \(editor.string.debugDescription)")
                guard same else { return }
            }
            #expect(colors(editor.syntax, length: editor.text.count) == expected(editor.string, language))
            let final = editor.text
            late.syntax.replace(try #require(missed), budget: .max) { Array(final[$0]) }
            #expect(colors(late.syntax, length: final.count) == colors(editor.syntax, length: final.count))
        }
    }
}
