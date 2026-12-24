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
        #expect(diff.rows[0].leftMarks.marker && diff.rows[0].rightMarks.marker)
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
        let a = (0..<600).map { paragraph("Old entry number \($0) about apples") }
        let b = (0..<600).map { paragraph("New entry number \($0) about pears") }
        let start = ContinuousClock.now
        let diff = MarkdownDiff(a, b)
        #expect(ContinuousClock.now - start < .seconds(60))
        #expect(diff.rows.compactMap(\.left).count == 600)
    }

    @Test("Only part of an enormous block is drawn, near its first change")
    func excerpts() {
        #expect(MarkdownExcerpt.characters(count: 50, focus: nil) == 0..<50)
        let long = MarkdownExcerpt.characters(count: 100_000, focus: 60_000)
        #expect(long.count == MarkdownExcerpt.maximumCharacters && long.contains(60_005))
        #expect(MarkdownExcerpt.characters(count: 100_000, focus: 99_990).upperBound == 100_000)

        let rows = (0..<5_000).map { [text("\($0)"), text("v")] }
        let shown = MarkdownExcerpt.rows(MarkdownTable(alignments: [.left, .left], rows: rows),
                                         changed: [4_321])
        #expect(shown.count == 1_000)
        #expect(shown.first == 0 && shown.contains(4_321))
        #expect(shown == shown.sorted())
    }

    @Test("Table columns keep their width when they fit and share what's left when they don't")
    func columnWidths() {
        func widths(_ ideal: [Double], _ minimum: [Double]? = nil, _ available: Double) -> [Double] {
            MarkdownExcerpt.columnWidths(ideal: ideal, minimum: minimum ?? ideal.map { _ in 0 }, available: available)
                .map { $0.rounded() }
        }
        #expect(widths([40, 60], nil, 200) == [40, 60])
        #expect(widths([40, 500, 300], nil, 440) == [40, 200, 200])
        #expect(widths([100, 100], nil, 60) == [30, 30])
        #expect(widths([], nil, 60) == [])
        #expect(widths([90, 500], [80, 60], 200) == [90, 110])
        // Not even the longest words fit: the shorter ones still do.
        #expect(widths([300, 500], [150, 60], 200) == [140, 60])
        #expect(widths([300, 500], [150, 40], 200) == [150, 50])
        #expect(widths([300, 500], [300, 300], 200) == [100, 100])
        #expect(widths([50], [30], -1) == [0])
    }

    // MARK: - Text from anywhere

    @Test("Spans that look the same are one, however the parser split them")
    func joinsSpans() {
        var split = MarkdownText()
        for piece in ["one", " ", "", "two"] { split.append(MarkdownSpan(text: piece)) }
        split.append(MarkdownSpan(text: "!", style: .bold))
        #expect(split.spans == [MarkdownSpan(text: "one two"), MarkdownSpan(text: "!", style: .bold)])
    }

    @Test("A combining mark in the next span stays with its letter")
    func combiningMarks() {
        func name(_ end: String) -> MarkdownText {
            var text = MarkdownText()
            text.append(MarkdownSpan(text: "राम", style: .bold))
            text.append(MarkdownSpan(text: "ी" + end))
            return text
        }
        let old = name(" goes home"), new = name(" went home")
        #expect(old.count == old.plain.count)
        #expect(old.spans.map(\.text) == ["रामी", " goes home"])
        let marks = MarkdownDiff.textMarks(old, new)
        #expect(highlighted(old.plain, marks.left) == ["goes"])
        #expect(highlighted(new.plain, marks.right) == ["went"])

        var flags = MarkdownText()
        flags.append(MarkdownSpan(text: "🇦", style: .bold))
        flags.append(MarkdownSpan(text: "🇧🇨🇩"))
        #expect(flags.plain == "🇦🇧🇨🇩" && flags.count == 2)
    }

    @Test("Thousands of marks on one letter are read once")
    func manyCombiningMarks() {
        var text = MarkdownText()
        let start = ContinuousClock.now
        for index in 0..<40_000 { text.append(MarkdownSpan(text: "\u{301}", style: index.isMultiple(of: 2) ? .bold : [])) }
        #expect(ContinuousClock.now - start < .seconds(10))
        #expect(text.plain.unicodeScalars.count == 40_000)
    }

    @Test("A word changed in a very long paragraph is highlighted")
    func longParagraph() {
        let start = String(repeating: "some words here ", count: 400)
        let diff = MarkdownDiff([paragraph(start + "old end")], [paragraph(start + "new end")])
        #expect(diff.rows.map(\.kind) == [.modified])
        #expect(highlighted(start + "old end", diff.rows[0].leftMarks.text) == ["old"])
        #expect(highlighted(start + "new end", diff.rows[0].rightMarks.text) == ["new"])
    }

    @Test("Long words aren't compared letter by letter")
    func longWords() {
        func word(_ seed: Int) -> MarkdownBlock {
            let letters = Array("abcdefghijklmnopqrstuvwxyz")
            var word = ""
            for index in 0..<4_000 { word.append(letters[(index * index * seed + index) % 26]) }
            return paragraph(word)
        }
        let start = ContinuousClock.now
        _ = MarkdownDiff((1...40).map(word), (41...80).map(word))
        #expect(ContinuousClock.now - start < .seconds(60))
    }

    @Test("Code lines end where the text diff ends them")
    func codeLines() {
        #expect(MarkdownDiff.lineStarts("a\r\nb\u{2028}c\u{0B}\rd\n") == [0, 2, 7, 9])
        func block(_ code: String) -> MarkdownBlock { MarkdownBlock(content: .code(language: nil, code)) }
        let diff = MarkdownDiff([block("a\u{2028}b\nold one")], [block("a\u{2028}b\nnew one")])
        #expect(highlighted("a\u{2028}b\nold one", diff.rows[0].leftMarks.text) == ["old"])
    }

    @Test("An edited sentence without spaces pairs with its new version")
    func chinese() {
        let diff = MarkdownDiff([paragraph("运行服务器之前请先安装所有依赖项")], [paragraph("运行服务器之前请先更新所有依赖项")])
        #expect(diff.rows.map(\.kind) == [.modified])
    }

    @Test("Another language, level, or container shows as two versions, not one")
    func notWoven() {
        func row(_ a: MarkdownBlock, _ b: MarkdownBlock) -> MarkdownDiffRow { MarkdownDiff([a], [b]).rows[0] }
        let code = row(MarkdownBlock(content: .code(language: "js", "let a")), MarkdownBlock(content: .code(language: "ts", "let a")))
        #expect(code.kind == .modified && code.woven == nil && code.leftMarks.language && code.rightMarks.language)
        let heading = row(MarkdownBlock(content: .heading(level: 1, text("Same words"))),
                          MarkdownBlock(content: .heading(level: 2, text("Same words"))))
        #expect(heading.kind == .modified && heading.woven == nil)
        let bullet = row(item("Same words"), item("Same words", number: 1))
        #expect(bullet.kind == .modified && bullet.woven == nil && bullet.leftMarks.marker && bullet.rightMarks.marker)
        let quote = row(paragraph("Same words"), MarkdownBlock(containers: [.quote], content: .paragraph(text("Same words"))))
        #expect(quote.kind == .modified && quote.woven == nil)
        let ticked = row(item("Same words", checked: false), item("Same words", checked: true))
        #expect(ticked.woven?.added.marker == true)
    }

    @Test("A changed number is a change; counting past an added or removed item isn't")
    func numbers() {
        func kinds(_ a: [MarkdownBlock], _ b: [MarkdownBlock]) -> [DiffRow.Kind] { MarkdownDiff(a, b).rows.map(\.kind) }
        let a = item("Open the box", number: 1, first: true)
        let b = { item("Take one pill", number: $0, first: $1) }
        let c = { item("Close it again", number: $0) }
        // `7)` after `1.` starts another list.
        #expect(kinds([a, b(2, false), c(3)], [a, b(7, true), c(8)]) == [.equal, .modified, .equal])
        #expect(kinds([a, b(2, false)], [a, b(1, true)]) == [.equal, .modified])
        #expect(kinds([a, b(2, false), c(3)], [a, c(2)]) == [.equal, .deleted, .equal])
        #expect(kinds([b(1, true), c(2)], [a, b(2, false), c(3)]) == [.inserted, .equal, .equal])
        #expect(kinds([b(1, true), c(2)], [a, b(5, true), c(6)]) == [.inserted, .modified, .equal])
        #expect(kinds([a, b(2, false), c(3)], [b(2, true), c(3)]) == [.deleted, .equal, .equal])
        // Steps with code between them are each a list of their own.
        let code = MarkdownBlock(content: .code(language: nil, "make"))
        #expect(kinds([a, code, b(2, true), code, c(3)],
                      [a, code, item("Read the leaflet", number: 2, first: true), code, b(3, true), code, c(4)])
                .filter { $0 == .modified }.isEmpty)
        #expect(kinds([a, b(2, false)], [item("Open the lid", number: 4, first: true), b(5, false)]) == [.modified, .equal])
    }

    @Test("A changed link is highlighted whatever else changed beside it")
    func linkBesideEdit() {
        func block(_ word: String, _ link: String) -> MarkdownBlock {
            MarkdownBlock(content: .paragraph(MarkdownText([
                MarkdownSpan(text: "Use \(word), see "), MarkdownSpan(text: "the site", link: link)])))
        }
        let row = MarkdownDiff([block("foo-bar", "https://a.example")], [block("baz-", "https://b.example")]).rows[0]
        #expect(highlighted("Use foo-bar, see the site", row.leftMarks.text).last == "the site")
        #expect(highlighted("Use baz-, see the site", row.rightMarks.text).last == "the site")
    }

    @Test("Both sides of a long block draw the same part")
    func sharedExcerpt() {
        let start = String(repeating: "word ", count: 10_000)
        let row = MarkdownDiff([paragraph(start + "end of it")], [paragraph(start + "new end of it")]).rows[0]
        #expect(row.leftMarks.text.isEmpty)
        #expect(row.leftMarks.focus == 50_000 && row.rightMarks.focus == 50_000)
    }

    @Test("A document of long single words is paired in reasonable time")
    func manyLongWords() {
        func words(_ seed: Int) -> [MarkdownBlock] {
            var value = UInt64(seed)
            return (0..<1_000).map { index in
                if index % 51 == 50 { return paragraph("same") }
                return paragraph(String((0..<78).map { _ -> Character in
                    value = value &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Character(UnicodeScalar(UInt8(97 + (value >> 33) % 26)))
                }))
            }
        }
        let a = words(1), b = words(2)
        let start = ContinuousClock.now
        _ = MarkdownDiff(a, b)
        #expect(ContinuousClock.now - start < .seconds(60))
    }

    // MARK: - Links

    @Test("A link whose text names another site is misleading")
    func misleadingLinks() {
        func isMisleading(_ text: String, _ address: String) -> Bool { MarkdownLink(text: text, address: address).isMisleading }
        #expect(isMisleading("https://bank.example", "https://evil.example"))
        #expect(isMisleading("www.bank.example/login", "https://evil.example/login"))
        #expect(isMisleading(" HTTPS://bank.example now", "https://bank.example.evil.example"))
        #expect(isMisleading("https://bank.example", "https://bank.example@evil.example"))
        #expect(isMisleading("https://bank.example", "mailto:a@evil.example"))
        #expect(!isMisleading("https://bank.example/a", "https://www.bank.example/a?b"))
        #expect(!isMisleading("www.bank.example", "http://www.bank.example"))
        #expect(isMisleading("Go to https://bank.example.", "https://evil.example"))
        #expect(isMisleading("ahttps://bank.example", "https://evil.example"))
        #expect(isMisleading("h\u{200B}ttps://bank.example", "https://evil.example"))
        #expect(isMisleading("→www.bank.example", "https://evil.example"))
        #expect(!isMisleading("https://bank.example…", "https://bank.example/a/long/path"))
        #expect(!isMisleading("https://bank.example|docs", "https://bank.example"))
        #expect(!isMisleading("use https://", "https://bank.example"))
        #expect(!isMisleading("see https://bank.example.", "https://bank.example"))
        #expect(!isMisleading("https://archive.example/https://bank.example", "https://archive.example/x"))
        #expect(!isMisleading("README.md", "https://bank.example/README.md"))
        #expect(!isMisleading("our site", "https://evil.example"))
    }

    @Test("An address split over links or plain text is still misleading")
    func splitAddress() {
        func misleading(_ spans: [(String, String?)]) -> [Bool] {
            var text = MarkdownText()
            for span in spans { text.append(MarkdownSpan(text: span.0, link: span.1)) }
            return text.links.map(\.isMisleading)
        }
        #expect(misleading([("http", "https://evil.example/1"), ("s://bank.example", "https://evil.example/2")]) == [true, true])
        #expect(misleading([("a", "https://evil.example"), ("https://bank.example", "https://evil.example")]) == [true])
        #expect(misleading([("http", nil), ("s://bank.example", "https://evil.example")]) == [true])
        #expect(misleading([("See ", nil), ("the docs", "https://a.example"), (" or https://b.example", nil)]) == [false])
        #expect(misleading([("https://a.example", "https://a.example"), (", ", nil), ("b", "https://b.example")]) == [false, false])
    }

    @Test("The tooltip pairs link text with addresses, misleading ones first")
    func linkSummary() {
        var words = MarkdownText()
        words.append(MarkdownSpan(text: "the ", link: "https://a.example"))
        words.append(MarkdownSpan(text: "docs", style: .bold, link: "https://a.example"))
        words.append(MarkdownSpan(text: " and "))
        words.append(MarkdownSpan(text: "https://b.example", link: "https://c.example"))
        #expect(MarkdownLink.summary(words.links) == "https://b.example → https://c.example\nthe docs → https://a.example")
        let many = (0..<9).map { MarkdownLink(text: "l\($0)", address: "https://a.example/\($0)") }
        #expect(MarkdownLink.summary(many).hasSuffix("and 3 more"))
    }
}
