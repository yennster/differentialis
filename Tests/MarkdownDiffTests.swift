import Foundation
import Testing
@testable import Differentialis

/// Lining up two rendered Markdown documents: what counts as a change, which blocks pair, and what is
/// highlighted (issue #159).
@Suite("Markdown diff")
struct MarkdownDiffTests {
    private func text(_ plain: String, _ style: MarkdownSpan.Style = [], link: String? = nil) -> MarkdownText {
        MarkdownText([MarkdownSpan(text: plain, style: style, link: link)])
    }
    private func paragraph(_ plain: String) -> MarkdownBlock { MarkdownBlock(content: .paragraph(text(plain))) }
    private func item(_ plain: String, number: Int? = nil, first: Bool = false, checked: Bool? = nil) -> MarkdownBlock {
        MarkdownBlock(containers: [.item(.init(number: number, isStart: true, startsList: first, isChecked: checked))],
                      content: .paragraph(text(plain)))
    }
    private func table(_ rows: [[String]]) -> MarkdownBlock {
        MarkdownBlock(content: .table(MarkdownTable(alignments: rows[0].map { _ in .left },
                                                    rows: rows.map { $0.map { text($0) } })))
    }
    private func highlighted(_ plain: String, _ ranges: [Range<Int>]) -> [String] {
        let characters = Array(plain)
        return ranges.map { String(characters[$0]) }
    }

    @Test("Edited, added, and removed blocks")
    func kinds() {
        let diff = MarkdownDiff(
            [paragraph("Intro stays the same"), paragraph("A small shop for fruit"), paragraph("Gone for good now")],
            [paragraph("Intro stays the same"), paragraph("A friendly shop for fruit"), MarkdownBlock(content: .rule)])
        #expect(diff.rows.map(\.kind) == [.equal, .modified, .deleted, .inserted])
        #expect(diff.stats == DiffStats(insertions: 1, deletions: 1, modifications: 1))
        #expect(diff.changeIDs == [diff.rows[1].id])
        #expect(highlighted("A small shop for fruit", diff.rows[1].leftMarks.text) == ["small"])
        #expect(highlighted("A friendly shop for fruit", diff.rows[1].rightMarks.text) == ["friendly"])
    }

    @Test("An unrelated block isn't shown as an edit of the one it replaced")
    func unrelated() {
        let diff = MarkdownDiff([paragraph("Install the tool with Homebrew first")],
                                [paragraph("Questions go to our support mailbox")])
        #expect(diff.rows.map(\.kind) == [.deleted, .inserted])
    }

    @Test("An edited block pairs with its new version past one added above it")
    func pairsBestMatch() {
        let diff = MarkdownDiff([paragraph("Run the server on port 8080")],
                                [paragraph("Set the key in your shell"), paragraph("Run the server on port 9090")])
        #expect(diff.rows.map(\.kind) == [.inserted, .modified])
    }

    @Test("A short heading with one edited word is an edit")
    func shortHeading() {
        let diff = MarkdownDiff([MarkdownBlock(content: .heading(level: 2, text("Installing")))],
                                [MarkdownBlock(content: .heading(level: 2, text("Installation")))])
        #expect(diff.rows.map(\.kind) == [.modified])
    }

    @Test("Words that only change style or link are highlighted")
    func styleAndLink() {
        let old = MarkdownText([MarkdownSpan(text: "Read "), MarkdownSpan(text: "the docs", link: "https://a.example"),
                                MarkdownSpan(text: " today")])
        let new = MarkdownText([MarkdownSpan(text: "Read "), MarkdownSpan(text: "the docs", link: "https://b.example"),
                                MarkdownSpan(text: " today", style: .bold)])
        let marks = MarkdownDiff.textMarks(old, new)
        #expect(highlighted(new.plain, marks.right) == ["the docs today"])
        #expect(marks.left == marks.right)
        #expect(MarkdownDiff([MarkdownBlock(content: .paragraph(old))],
                             [MarkdownBlock(content: .paragraph(new))]).rows.map(\.kind) == [.modified])
    }

    @Test("A style change is found beside a changed word")
    func styleBesideWords() {
        let old = MarkdownText([MarkdownSpan(text: "one two three four")])
        let new = MarkdownText([MarkdownSpan(text: "one 2 three "), MarkdownSpan(text: "four", style: .code)])
        let marks = MarkdownDiff.textMarks(old, new)
        #expect(highlighted(old.plain, marks.left) == ["two", "four"])
        #expect(highlighted(new.plain, marks.right) == ["2", "four"])
    }

    @Test("An item added on top doesn't mark the ones it renumbers")
    func renumbered() {
        let diff = MarkdownDiff([item("Build", number: 1, first: true), item("Ship", number: 2)],
                                [item("Test", number: 1, first: true), item("Build", number: 2), item("Ship", number: 3)])
        #expect(diff.rows.map(\.kind) == [.inserted, .equal, .equal])
    }

    @Test("A list that starts from another number is a change")
    func listStart() {
        let diff = MarkdownDiff([item("Build", number: 1, first: true)], [item("Build", number: 4, first: true)])
        #expect(diff.rows.map(\.kind) == [.modified])
        #expect(diff.stats.modifications == 1)
    }

    @Test("A ticked checkbox is a change of its own")
    func checkbox() {
        let diff = MarkdownDiff([item("Write docs", checked: false)], [item("Write docs", checked: true)])
        #expect(diff.rows.map(\.kind) == [.modified])
        #expect(diff.rows[0].leftMarks.checkbox && diff.rows[0].rightMarks.checkbox)
        #expect(diff.rows[0].rightMarks.text.isEmpty)
    }

    @Test("Task markers become checkboxes only at the start of an item")
    func taskMarkers() {
        func read(_ block: MarkdownBlock) -> (Bool?, String) {
            var block = block
            block.readTaskMarker()
            guard case .item(let item)? = block.containers.last else { return (nil, block.plain) }
            return (item.isChecked, block.plain)
        }
        #expect(read(item("[ ] todo")) == (false, "todo"))
        #expect(read(item("[x] done")) == (true, "done"))
        #expect(read(item("[X] done")) == (true, "done"))
        #expect(read(item("[y] other")) == (nil, "[y] other"))
        #expect(read(item("[x]tight")) == (nil, "[x]tight"))
        #expect(read(paragraph("[x] prose")) == (nil, "[x] prose"))
    }

    @Test("Table cells and rows")
    func tableCells() {
        let diff = MarkdownDiff([table([["Plan", "Price"], ["Basket", "$12"], ["Crate", "$30"]])],
                                [table([["Plan", "Price"], ["Basket", "$14"], ["Crate", "$30"], ["Pallet", "$95"]])])
        #expect(diff.rows.map(\.kind) == [.modified])
        let left = diff.rows[0].leftMarks, right = diff.rows[0].rightMarks
        #expect(Set(left.cells.keys) == [.init(row: 1, column: 1)])
        #expect(Set(right.cells.keys) == [.init(row: 1, column: 1)])
        #expect(left.rows.isEmpty)
        #expect(right.rows == [3])
    }

    @Test("A column added in the middle marks only itself")
    func tableColumn() {
        let diff = MarkdownDiff([table([["Plan", "Price"], ["Basket", "$12"]])],
                                [table([["Plan", "Size", "Price"], ["Basket", "S", "$12"]])])
        let right = diff.rows[0].rightMarks
        #expect(right.wholeCells == [.init(row: 0, column: 1), .init(row: 1, column: 1)])
        #expect(right.cells.isEmpty && right.rows.isEmpty)
        #expect(diff.rows[0].leftMarks == MarkdownMarks())
    }

    @Test("Code is compared line by line")
    func code() {
        func block(_ code: String) -> MarkdownBlock { MarkdownBlock(content: .code(language: "swift", code)) }
        let old = "👩‍👩‍👧 start\ncart.add(apple)\nship()", new = "👩‍👩‍👧 start\ncart.add(pear)\nship()\nlet n = 6"
        let diff = MarkdownDiff([block(old)], [block(new)])
        #expect(highlighted(old, diff.rows[0].leftMarks.text) == ["apple"])
        #expect(highlighted(new, diff.rows[0].rightMarks.text) == ["pear", "let n = 6"])
    }

    @Test("Text that is canonically equal but written in other bytes is a change")
    func bytes() {
        let diff = MarkdownDiff([paragraph("caf\u{E9} menu")], [paragraph("cafe\u{301} menu")])
        #expect(diff.rows.map(\.kind) == [.modified])
    }

    @Test("Fields can't run together into the same key")
    func keys() {
        let one = MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: "a"), MarkdownSpan(text: "b", style: .bold)])))
        let two = MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: "ab", style: .bold)])))
        #expect(one.key != two.key)
        #expect(MarkdownBlock(content: .html("x")).key != MarkdownBlock(content: .code(language: nil, "x")).key)
    }

    @Test("Front matter is split off; a rule or a heading underline isn't front matter")
    func frontMatter() {
        let split = MarkdownFrontMatter.split("---\r\ntitle: Hi\r\ntags: [a]\r\n---\r\n# Body\r\n")
        #expect(split?.yaml == "title: Hi\ntags: [a]")
        #expect(split?.body == "# Body")
        #expect(MarkdownFrontMatter.split("---\n\ntext: x\n\n---\n") == nil)
        #expect(MarkdownFrontMatter.split("---\ntitle: never closed\n") == nil)
        #expect(MarkdownFrontMatter.split("---\nJust text\n---\n") == nil)
        #expect(MarkdownFrontMatter.split("Text\n---\n") == nil)
    }

    private func woven(_ a: MarkdownBlock, _ b: MarkdownBlock) throws -> MarkdownWoven {
        let row = try #require(MarkdownDiff([a], [b]).rows.first)
        #expect(row.kind == .modified)
        return try #require(row.woven)
    }

    @Test("Tracked changes write both versions as one text")
    func weavesText() throws {
        let result = try woven(paragraph("A small shop for fruit"), paragraph("A friendly shop for fresh fruit"))
        #expect(result.block.plain == "A small friendly shop for fresh fruit")
        #expect(highlighted(result.block.plain, result.removed.text) == ["small"])
        #expect(highlighted(result.block.plain, result.added.text).map { $0.trimmingCharacters(in: .whitespaces) }
                == ["friendly", "fresh"])
    }

    @Test("Tracked changes can be taken back to either version")
    func weaveKeepsBothVersions() throws {
        let words = ["red", "apple", "pie", "for", "two", "café", "👩‍👩‍👧", "2.0"]
        var checked = 0
        for _ in 0..<300 {
            func sentence() -> MarkdownText {
                MarkdownText((0..<Int.random(in: 1...8)).map { index in
                    MarkdownSpan(text: (index == 0 ? "" : " ") + words.randomElement()!, style: Bool.random() ? .bold : [])
                })
            }
            let a = sentence(), b = sentence()
            let marks = MarkdownDiff.textMarks(a, b)
            guard let (text, removed, added) = MarkdownWoven.weave(a, b, marks.left, marks.right) else { continue }
            checked += 1
            let characters = Array(text.plain)
            func without(_ ranges: [Range<Int>]) -> String {
                String(characters.indices.filter { index in !ranges.contains { $0.contains(index) } }.map { characters[$0] })
                    .filter { $0 != " " }
            }
            #expect(without(added) == a.plain.filter { $0 != " " })
            #expect(without(removed) == b.plain.filter { $0 != " " })
        }
        #expect(checked > 200)
    }

    @Test("Tracked changes in a table keep removed rows and columns in place")
    func weavesTable() throws {
        let result = try woven(table([["Plan", "Old", "Price"], ["Basket", "x", "$12"], ["Crate", "y", "$30"]]),
                               table([["Plan", "Price"], ["Basket", "$14"], ["Pallet", "$95"]]))
        guard case .table(let combined) = result.block.content else { Issue.record("not a table"); return }
        #expect(combined.rows.map { $0.map(\.plain) } == [["Plan", "Old", "Price"], ["Basket", "x", "$12 14"],
                                                           ["Crate", "y", "$30"], ["Pallet", "", "$95"]])
        #expect(result.removed.rows == [2])
        #expect(result.added.rows == [3])
        #expect(result.removed.wholeCells.contains(.init(row: 1, column: 1)))
    }

    @Test("Tracked changes in code go line by line")
    func weavesCode() throws {
        func block(_ code: String) -> MarkdownBlock { MarkdownBlock(content: .code(language: "swift", code)) }
        let result = try woven(block("a()\nadd(apple)\nb()"), block("a()\nadd(pear)\nb()\nc()"))
        #expect(result.block.plain == "a()\nadd(apple)\nadd(pear)\nb()\nc()")
        #expect(highlighted(result.block.plain, result.removed.text) == ["add(apple)"])
        #expect(highlighted(result.block.plain, result.added.text) == ["add(pear)", "c()"])
    }

    @Test("Every block appears once, in order, whatever changed")
    func reconstructs() {
        var generator = SystemRandomNumberGenerator()
        let words = ["red apple pie", "green pear tart", "blue plum jam", "red apple cake", "x", "one two three four five"]
        for _ in 0..<200 {
            func document() -> [MarkdownBlock] {
                (0..<Int.random(in: 0...12, using: &generator)).map { _ in paragraph(words.randomElement(using: &generator)!) }
            }
            let a = document(), b = document()
            let diff = MarkdownDiff(a, b)
            #expect(diff.rows.compactMap(\.left) == a)
            #expect(diff.rows.compactMap(\.right) == b)
            #expect(diff.stats.isIdentical == (a == b))
        }
    }

    @Test("Thousands of rewritten blocks finish quickly")
    func bounded() {
        let a = (0..<1_500).map { paragraph("Old entry number \($0) about apples") }
        let b = (0..<1_500).map { paragraph("New entry number \($0) about pears") }
        let start = ContinuousClock.now
        let diff = MarkdownDiff(a, b)
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(diff.rows.compactMap(\.left).count == 1_500)
    }

    @Test("Only part of an enormous block is drawn, near its first change")
    func excerpts() {
        #expect(MarkdownExcerpt.characters(count: 50, marks: []) == 0..<50)
        let long = MarkdownExcerpt.characters(count: 100_000, marks: [60_000..<60_010])
        #expect(long.count == MarkdownExcerpt.maximumCharacters && long.contains(60_005))
        #expect(MarkdownExcerpt.characters(count: 100_000, marks: [99_990..<100_000]).upperBound == 100_000)

        let rows = (0..<5_000).map { [text("\($0)"), text("v")] }
        let shown = MarkdownExcerpt.rows(MarkdownTable(alignments: [.left, .left], rows: rows),
                                         changed: [4_321])
        #expect(shown.count == 1_000)
        #expect(shown.first == 0 && shown.contains(4_321))
        #expect(shown == shown.sorted())
    }

    @Test("Table columns keep their width when they fit and share what's left when they don't")
    func columnWidths() {
        #expect(MarkdownExcerpt.columnWidths(ideal: [40, 60], available: 200) == [40, 60])
        #expect(MarkdownExcerpt.columnWidths(ideal: [40, 500, 300], available: 440) == [40, 200, 200])
        #expect(MarkdownExcerpt.columnWidths(ideal: [100, 100], available: 60) == [30, 30])
        #expect(MarkdownExcerpt.columnWidths(ideal: [], available: 60) == [])
    }
}
