#if canImport(Darwin)
import Foundation
import Testing
@testable import Differentialis

/// Reading Markdown into blocks with Foundation's parser, whose output the preview depends on
/// (issue #159). Mac only: Foundation on Linux has no Markdown parser.
@Suite("Markdown parser")
struct MarkdownParserTests {
    private func one(_ text: String) throws -> MarkdownBlock {
        let blocks = try MarkdownParser.blocks(text)
        #expect(blocks.count == 1)
        return try #require(blocks.first)
    }

    private func spans(_ block: MarkdownBlock) -> [MarkdownSpan] {
        switch block.content {
        case .heading(_, let text), .paragraph(let text): return text.spans
        default: return []
        }
    }

    @Test("Headings, styles, and code")
    func inline() throws {
        let block = try one("## A **b** `c` ~~d~~ *e*\n")
        guard case .heading(2, let text) = block.content else { Issue.record("not a heading"); return }
        #expect(text.plain == "A b c d e")
        #expect(text.spans.filter { !$0.style.isEmpty }.map(\.style) == [.bold, .code, .strikethrough, .italic])
    }

    @Test("A rewrapped paragraph reads the same; hard breaks stay")
    func breaks() throws {
        #expect(try MarkdownParser.blocks("one\ntwo\n").map(\.key) == MarkdownParser.blocks("one two\n").map(\.key))
        #expect(try one("one  \ntwo<br>three").plain == "one\ntwo\nthree")
    }

    @Test("Lists, tasks, and quotes")
    func lists() throws {
        let blocks = try MarkdownParser.blocks("- [ ] todo\n- [x] done\n\n  more\n\n  3. nested\n  4. next\n\n> quote\n> - in\n")
        #expect(blocks.map(\.plain) == ["todo", "done", "more", "nested", "next", "quote", "in"])
        #expect(blocks[0].containers == [.item(.init(number: nil, isStart: true, startsList: true, isChecked: false))])
        #expect(blocks[1].containers == [.item(.init(number: nil, isStart: true, startsList: false, isChecked: true))])
        #expect(blocks[2].containers == [.item(.init(number: nil, isStart: false, startsList: false, isChecked: nil))])
        #expect(blocks[3].containers.last == .item(.init(number: 3, isStart: true, startsList: true, isChecked: nil)))
        #expect(blocks[4].containers.last == .item(.init(number: 4, isStart: true, startsList: false, isChecked: nil)))
        #expect(blocks[5].containers == [.quote])
        #expect(blocks[6].containers.count == 2)
    }

    @Test("Fenced and indented code")
    func code() throws {
        #expect(try one("```js {1}\nlet a\n\nb\n```\n").content == .code(language: "js", "let a\n\nb"))
        #expect(try one("    plain\n").content == .code(language: nil, "plain"))
    }

    @Test("Tables keep their alignment and empty cells")
    func tables() throws {
        let block = try one("| A | B | C |\n|:--|:-:|--:|\n| 1 | **2** `x\\|y` | |\n| | | 3 |\n")
        guard case .table(let table) = block.content else { Issue.record("not a table"); return }
        #expect(table.alignments == [.left, .center, .right])
        #expect(table.rows.map { $0.map(\.plain) } == [["A", "B", "C"], ["1", "2 x|y", ""], ["", "", "3"]])
    }

    @Test("HTML is kept as text, never rendered")
    func html() throws {
        let blocks = try MarkdownParser.blocks("<script>\nalert(1)\n</script>\n\ntext <img src=x onerror=alert(1)> more\n")
        #expect(blocks[0].content == .html("<script>\nalert(1)\n</script>"))
        #expect(spans(blocks[1]).first { $0.style.contains(.html) }?.text == "<img src=x onerror=alert(1)>")
    }

    @Test("Images keep their address and alternative text, or their file name")
    func images() throws {
        let spans = spans(try one("![a chart](img/chart.png) ![](https://x.example/logo.svg)")).filter { $0.image != nil }
        #expect(spans.map(\.text) == ["a chart", "logo.svg"])
        #expect(spans.map(\.image) == ["img/chart.png", "https://x.example/logo.svg"])
    }

    @Test("Only web and mail links can be opened")
    func links() throws {
        let block = try one("[w](https://a.example) [m](mailto:a@b.example) [j](javascript:alert(1)) [f](file:///etc/passwd) [r](docs/a.md) [s](ssh://h) [W](HTTPS://a.example)")
        #expect(block.links.count == 7)
        #expect(block.links.compactMap { MarkdownLink.openable($0.address) }.map(\.scheme) == ["https", "mailto", "HTTPS"])
    }

    @Test("Front matter becomes a YAML block")
    func frontMatter() throws {
        let blocks = try MarkdownParser.blocks("\u{FEFF}---\ntitle: Hi\n---\n# Body\n")
        #expect(blocks.first?.content == .code(language: "yaml", "title: Hi"))
        #expect(blocks.count == 2)
    }

    @Test("MDX: components, code, and link definitions around them")
    func mdx() throws {
        let blocks = try MarkdownParser.blocks("""
        ---
        title: Hi
        ---
        import { Chart } from './parts'

        - one [link][a] {1 + 1}

          <Chart kind="bar" />

        <Note>
            Some **bold** text
        </Note>

            <Chart />

        [a]: https://a.example
        """, isMDX: true)
        #expect(blocks.map(\.plain) == ["title: Hi", "import { Chart } from './parts'", "one link {1 + 1}", "Chart kind \"bar\"",
                                        "Note", "Some bold text", "Chart"])
        #expect(blocks[2].links.map(\.address) == ["https://a.example"])
        #expect(blocks[3].containers == [.item(.init(number: nil, isStart: false, startsList: false, isChecked: nil))])
        #expect(blocks[5].containers == [.component])
        #expect(blocks[6].containers.isEmpty)
        #expect(spans(blocks[2]).last?.style == .code)
    }

    @Test("Alerts, plain quotes, and alerts that aren't")
    func alerts() throws {
        let blocks = try MarkdownParser.blocks("> [!WARNING]\n> Mind the *gap*\n>\n> - and this\n\n> [!NOTE]\n>\n> later\n\n> plain\n\n> > [!TIP]\n> > in\n\n[!NOTE] no\n\n> [!NOTE] same line\n")
        #expect(blocks.map(\.plain) == ["Mind the gap", "and this", "", "later", "plain", "[!TIP] in", "[!NOTE] no", "[!NOTE] same line"])
        #expect(blocks[0].containers == [.alert(.warning, isStart: true)])
        #expect(blocks[1].containers.first == .alert(.warning, isStart: false))
        #expect(blocks[2].containers == [.alert(.note, isStart: true)])
        #expect(blocks[3].containers == [.alert(.note, isStart: false)])
        #expect(blocks[4].containers == [.quote])
        #expect(blocks[5].containers == [.quote, .quote])
        #expect(blocks[6].containers.isEmpty)
    }

    @Test("Emphasis beside a footnote or an expression still works")
    func besideMarkers() throws {
        for text in ["**a.**[^1]", "_a_[^1]", "*\"q\"*[^1]"] {
            let first = try #require(try MarkdownParser.blocks(text + "\n\n[^1]: n\n").first)
            #expect(spans(first).count == 2, "\(text)")
            #expect(spans(first).first?.style.isEmpty == false && spans(first).last?.note == "1", "\(text)")
        }
        let block = try #require(try MarkdownParser.blocks("**a** {x*y*z} [l](/{a}) <B c={1} />", isMDX: true).first)
        #expect(block.plain == "a {x*y*z} l <B c={1} />")
        #expect(block.links.map(\.address) == ["/{a}"])
    }

    @Test("Nothing of a marker shows, wherever it lands", arguments: [
        "    code\n\n    <Chart a={1} />", "<pre>text\n\n{secret}\n</pre>", "<script>a\n\n<Chart />\n</script>",
        "a[^1]\n\n[^1]: Note\n\n```\ncode", "a[^1]\n\n[^1]: Note\n\n<!-- open", "a[^1]\n\n[^1]: ```\n    x\n\n[^2]: y",
        "```[^1]\n\n[^1]: a", "[a[^1]]: /b\n\n[^1]: a", "![{a}]({b}) [^1]\n\n[^1]: {c}\n", "| {a} | [^1] |\n|-|-|\n\n[^1]: <A />",
    ])
    func noMarkers(_ text: String) throws {
        let blocks = try MarkdownParser.blocks(text, isMDX: true), again = try MarkdownParser.blocks(text, isMDX: true)
        #expect(!blocks.isEmpty)
        #expect(!String(describing: blocks).contains("‹"))
        #expect(MarkdownDiff(blocks, again).stats.isIdentical)
    }

    @Test("Footnotes")
    func footnotes() throws {
        let blocks = try MarkdownParser.blocks("| a[^x] |\n|-|\n| `[^x]` |\n\n**b[^y]**\n\n[^y]: Why *not*\n[^x]: X\n\n    ```js\n    let a\n    ```\n")
        #expect(blocks.map(\.plain) == ["a1\n[^x]", "b2", "X", "let a", "Why not"])
        #expect(blocks[1...].map(\.containers) == [[], [.note(number: 1, isStart: true)], [.note(number: 1, isStart: false)],
                                                   [.note(number: 2, isStart: true)]])
        #expect(blocks[3].content == .code(language: "js", "let a"))
    }

    @Test("Empty text has no blocks")
    func empty() throws {
        #expect(try MarkdownParser.blocks("").isEmpty)
        #expect(try MarkdownParser.blocks("\n\n").isEmpty)
    }

    @Test("Nesting is drawn up to a depth, and refused where it could overflow the stack")
    func deepNesting() async throws {
        let block = try one(String(repeating: ">", count: 90) + " x")
        #expect(block.containers.count == 12)
        #expect(block.plain == "x")
        for marker in [">", "> ", "- ", "* ", "+ ", "1. ", "2) ", ">- "] {
            let text = "Intro\n\n" + String(repeating: marker, count: 5_000) + "x"
            #expect(throws: MarkdownParser.TooComplex.self) { try MarkdownParser.blocks(text) }
        }
        #expect(try one(String(repeating: "- ", count: 300)).content == .rule)
        #expect(try one(String(repeating: "* ", count: 300)).content == .rule)
        // Lists that go on nesting from line to line.
        let lines = (0..<8).map { String(repeating: "\t", count: 50 * $0) + String(repeating: "- ", count: 100) + "x" }
        #expect(throws: MarkdownParser.TooComplex.self) { try MarkdownParser.blocks(lines.joined(separator: "\n")) }
        func steps(_ count: Int, prefix: String = "") -> String {
            (0..<count).map { prefix + String(repeating: "  ", count: $0) + "- item" }.joined(separator: "\n")
        }
        #expect(throws: MarkdownParser.TooComplex.self) { try MarkdownParser.blocks(steps(150, prefix: "> ")) }
        #expect(try MarkdownParser.blocks(steps(90)).count == 90)
        for bullets in ["-", "- -", "1."] {
            let text = (0..<200).map { String(repeating: " ", count: 4 * $0) + bullets }.joined(separator: "\n")
            #expect(MarkdownParser.isTooDeep(text))
        }
        // Less space before each `>` doesn't close the items inside.
        let quoted = (0..<8).map { line in
            String(repeating: String(repeating: " ", count: (8 - line) / 3) + ">", count: 10)
                + String(repeating: "    ", count: 8 * line) + String(repeating: "- ", count: 16) + "x"
        }
        #expect(MarkdownParser.isTooDeep(quoted.joined(separator: "\n")))
        #expect(!MarkdownParser.isTooDeep(String(repeating: "- a\n  - b\n\n> c\n\n1. d\n", count: 500)))
    }

    @Test("Emphasis and links nested as deep as a file can hold don't crash", arguments: [
        ("*a ", "b* "), ("**a ", "b** "), ("*", "*"), ("[", "](a)"), ("![", "](a)"), ("~~a ", "b~~ "), ("*(", ")*"),
    ])
    func deepInline(_ open: String, _ close: String) async {
        let count = 100_000 / (open.utf8.count + close.utf8.count)
        let text = String(repeating: open, count: count) + "x" + String(repeating: close, count: count)
        let start = ContinuousClock.now
        #expect(await offMain { (try? MarkdownParser.blocks(text))?.isEmpty } == false)
        print("Markdown: \(count) nested \(open) parsed in \(ContinuousClock.now - start)")
    }

    @Test("A small file can't ask for an enormous table")
    func hugeTable() {
        let text = String(repeating: "|a", count: 2_000) + "|\n" + String(repeating: "|-", count: 2_000) + "|\n"
            + String(repeating: "|a|\n", count: 20_000)
        do {
            let cells = try MarkdownParser.blocks(text).map { block in
                if case .table(let table) = block.content { table.rows.count * table.alignments.count } else { 0 }
            }
            #expect(cells.max()! <= 500_000)
        } catch {
            #expect(error is MarkdownParser.TooComplex)
        }
    }

    @Test("A paragraph of thousands of styles is read in reasonable time")
    func manySpans() throws {
        let start = ContinuousClock.now
        let block = try one(String(repeating: "**a** b ", count: 20_000))
        print("Markdown: 40,000 spans parsed in \(ContinuousClock.now - start)")
        #expect(spans(block).count == 40_000 || spans(block).count == 39_999)
        #expect(ContinuousClock.now - start < .seconds(30))
    }

    @Test("A file of the largest size allowed is read in reasonable time")
    func largest() throws {
        let entry = "## 1.2.3\n\nSome *notes* about `code` and [a link](https://a.example).\n\n- one thing\n- another thing\n\n"
        let text = String(repeating: entry, count: MarkdownParser.maximumBytes / entry.utf8.count)
        let start = ContinuousClock.now
        let blocks = try MarkdownParser.blocks(text)
        let parsed = ContinuousClock.now - start
        _ = MarkdownDiff(blocks, blocks)
        print("Markdown: \(blocks.count) blocks parsed in \(parsed), diffed in \(ContinuousClock.now - start - parsed)")
        #expect(parsed < .seconds(30))
    }
}
#endif
