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
        #expect(block.links.compactMap(MarkdownLink.openable).map(\.scheme) == ["https", "mailto", "HTTPS"])
    }

    @Test("Front matter becomes a YAML block")
    func frontMatter() throws {
        let blocks = try MarkdownParser.blocks("\u{FEFF}---\ntitle: Hi\n---\n# Body\n")
        #expect(blocks.first?.content == .code(language: "yaml", "title: Hi"))
        #expect(blocks.count == 2)
    }

    @Test("Empty text has no blocks")
    func empty() throws {
        #expect(try MarkdownParser.blocks("").isEmpty)
        #expect(try MarkdownParser.blocks("\n\n").isEmpty)
    }

    @Test("Deep nesting is flattened, not followed")
    func deepNesting() throws {
        let block = try one(String(repeating: ">", count: 5_000) + " x")
        #expect(block.containers.count == 12)
        #expect(block.plain == "x")
        _ = try MarkdownParser.blocks(String(repeating: "[", count: 50_000))
        _ = try MarkdownParser.blocks(String(repeating: "*a **b ", count: 5_000))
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
