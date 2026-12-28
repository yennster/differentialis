import Foundation
import Testing
@testable import Differentialis

/// GitHub's footnotes and alerts in the Markdown preview (issue #234).
@Suite("Markdown footnotes and alerts")
struct MarkdownFootnoteTests {
    /// Stands in for Foundation's parser, which Linux lacks: each run of lines is a paragraph.
    private func blocks(_ text: String) -> [MarkdownBlock] {
        let notes = MarkdownFootnotes(text)
        let paragraphs = notes.markdown.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }
        return notes.restore(paragraphs.filter { !$0.isEmpty }.map {
            MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: $0)])))
        })
    }

    @Test("Notes are numbered as they are referred to, and move to the end")
    func numbering() {
        let result = blocks("""
        One[^b] and two[^A], one[^b] and none[^c].

        [^a]: The *a* note.
        [^b]: The b note
        goes on.

            And on.

        After \\[^a].

        [^unused]: Still here.
        """)
        #expect(result.map(\.plain) == ["One1 and two2, one1 and none[^c].", "After \\[^a].", "The b note\ngoes on.",
                                        "And on.", "The *a* note.", "Still here."])
        #expect(result.map(\.containers) == [[], [], [.note(number: 1, isStart: true)], [.note(number: 1, isStart: false)],
                                             [.note(number: 2, isStart: true)], [.note(number: 3, isStart: true)]])
        guard case .paragraph(let text) = result[0].content else { Issue.record("not text"); return }
        #expect(text.spans.compactMap(\.note) == ["b", "a", "b"])
    }

    @Test("Code keeps its brackets")
    func code() {
        let text = "```\n[^a]: not a note\n```\n\nSee [^a]\n\n[^a]: Note"
        let notes = MarkdownFootnotes(text)
        #expect(notes.markdown.contains("```\n[^a]: not a note\n```"))
        let marker = notes.markdown.split(separator: "\n").first { $0.hasPrefix("See ") }!.dropFirst(4)
        let spans = [MarkdownSpan(text: "\(marker) x", style: .code), MarkdownSpan(text: "y", link: "https://a.example/\(marker)")]
        let restored = notes.restore([MarkdownBlock(content: .paragraph(MarkdownText(spans))),
                                      MarkdownBlock(content: .code(language: nil, "a\(marker)b"))])
        #expect(restored.map(\.plain) == ["[^a] xy", "a[^a]b"])
        guard case .paragraph(let text) = restored[0].content else { Issue.record("not text"); return }
        #expect(text.spans[1].link == "https://a.example/[^a]")
    }

    @Test("Text without notes is untouched", arguments: ["", "a[^b]", "[^b]", "[^]: x", "[^a b]: x", "    [^a]: x"])
    func untouched(_ text: String) {
        #expect(MarkdownFootnotes(text).markdown == text)
        #expect(MarkdownFootnotes(text).names.isEmpty)
    }

    @Test("A new note doesn't change the ones after it")
    func renumbered() {
        let old = blocks("One[^a].\n\nTwo[^b].\n\n[^a]: A\n\n[^b]: B is here")
        let new = blocks("Zero[^z].\n\nOne[^a].\n\nTwo[^b].\n\n[^a]: A\n\n[^b]: B is here\n\n[^z]: Z note")
        #expect(MarkdownDiff(old, new).stats == DiffStats(insertions: 2, deletions: 0, modifications: 0))
    }

    @Test("Alert markers", arguments: [
        ("[!NOTE] Hi", MarkdownAlert.note, "Hi"), ("[!tip]\nHi", .tip, "Hi"), ("[!CAUTION]", .caution, ""),
        ("[!NOTE]x", nil, "[!NOTE]x"), ("[!OTHER] x", nil, "[!OTHER] x"), ("[NOTE] x", nil, "[NOTE] x"),
    ])
    func alerts(_ plain: String, _ alert: MarkdownAlert?, _ rest: String) {
        var text = MarkdownText([MarkdownSpan(text: plain)])
        #expect(MarkdownAlert.take(from: &text) == alert)
        #expect(text.plain == rest)
    }

    @Test("Another kind of alert changes the block with its label alone")
    func alertKinds() {
        func alert(_ kind: MarkdownAlert) -> [MarkdownBlock] {
            ["First line", "Second line"].enumerated().map { index, text in
                MarkdownBlock(containers: [.alert(kind, isStart: index == 0)],
                              content: .paragraph(MarkdownText([MarkdownSpan(text: text)])))
            }
        }
        let diff = MarkdownDiff(alert(.note), alert(.warning))
        #expect(diff.rows.map(\.kind) == [.modified, .equal])
        #expect(diff.rows[0].leftMarks.marker && diff.rows[0].rightMarks.marker)
        #expect(diff.rows[0].woven == nil)
    }

    @Test("Text built to be slow is read in bounded time", arguments: [
        "[^", "[^a]", "[^a]: x\n", "[^a]:[^a]", "[^a]: [^b]\n[^b]: [^a]\n", "[^a]: x\n\n    ",
    ])
    func hostile(_ piece: String) {
        let text = "[^a]: note\n\n" + String(repeating: piece, count: 500_000 / piece.utf8.count)
        let start = ContinuousClock.now
        let result = blocks(text)
        _ = MarkdownDiff(result, result)
        let time = ContinuousClock.now - start
        print("Footnotes hostile \(piece.debugDescription): \(time)")
        #expect(time < .seconds(20), "\(piece.debugDescription) took \(time)")
    }

    @Test("Many different notes are read in bounded time")
    func manyNotes() {
        let text = (0..<20_000).map { "a[^\($0)]\n\n[^\($0)]: b\n\n" }.joined()
        let start = ContinuousClock.now
        #expect(blocks(text).count == 40_000)
        #expect(ContinuousClock.now - start < .seconds(20))
    }
}
