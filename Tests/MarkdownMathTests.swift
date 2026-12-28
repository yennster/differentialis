import Foundation
import Testing
@testable import Differentialis

/// Formulas and diagrams in the Markdown preview (issue #237).
@Suite("Formulas in the Markdown preview")
struct MarkdownMathTests {
    /// Stands in for Foundation's parser, which Linux lacks: each run of lines is a paragraph.
    private func blocks(_ text: String) -> [MarkdownBlock] {
        let math = MarkdownMath(text)
        return math.restore(math.markdown.components(separatedBy: "\n\n").filter { !$0.isEmpty }.map {
            MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: $0)])))
        })
    }

    private func formulas(_ text: String) -> [String] {
        blocks(text).flatMap { block -> [String] in
            switch block.content {
            case .paragraph(let text): text.spans.compactMap { $0.formula.map { ($0.isDisplay ? "D:" : "") + $0.source } }
            case .code("math", let source): ["B:" + source]
            default: []
            }
        }
    }

    @Test("Formulas are found as GitHub finds them", arguments: [
        ("Let $x_1$ and $y$.", ["x_1", "y"]), ("($a+b$), $c$!", ["a+b", "c"]), ("so $`a_*b_*`$ too", ["a_*b_*"]),
        ("$$\n\\frac{1}{n}\n$$", ["B:\\frac{1}{n}"]), ("$$x$$", ["B:x"]), ("$$x\n= y$$", ["B:x\n= y"]),
        ("see $$x$$ here", ["D:x"]), ("$\\text{a \\$5}$", ["\\text{a \\$5}"]), ("$|x|$", ["|x|"]), ("| $a$ | $b$ |", ["a", "b"]),
        ("$$x$$ and $y$", ["D:x", "y"]), ("- $$\n  x\n  $$\n- $$\n  y\n  $$", ["D:x", "D:y"]),
        ("- a: $$\n  x\n  $$\n- b: $$\n  y\n  $$", ["D:x", "D:y"]), ("> $$\n> x\n> $$ and $y$", ["D:x", "y"]),
        ("1. $$\n   x\n   - y\n   $$", ["D:x\n- y"]), ("$$x\ny$$", ["B:x\ny"]), ("$$\n|x|\n=\n- y\n$$", ["B:|x|\n=\n- y"]), ("[^1]: where $x$ is", ["x"]),
        ("$$\nx\n<y\n$$\nSo the *limit* is:\n$$\nz\n$$", ["D:z"]), ("$$\na\n\nb\n$$\n- one\n- two\n$$\nz\n$$", ["D:z"]),
        ("$$\na\n\n$$\nz\n$$", ["B:z"]), ("$$\nx\n<y\n$$.\n\nThus:\n$$\nz\n$$\nSo here:\n$$\nw\n$$", ["D:z", "D:w"]),
        ("a $<b$ c", ["<b"]), ("[a](b) $x$", ["x"]), ("[$x$] $y$", ["x", "y"]),
    ])
    func found(_ text: String, _ expected: [String]) {
        #expect(formulas(text) == expected)
    }

    @Test("Prices, code, and unfinished formulas stay as they are written", arguments: [
        "It costs $5 and $10.", "$5-$10", "US$5 or CA$6", "`$x$` and ``a ` $y$``", "\\$x\\$", "$ x $", "$x", "$$", "$$\n\n$$", "$$x",
        "```\n$x$\n$$\ny\n$$\n```", "a $$$x$$$ b", "echo $HOME/$USER", "| $|x|$ | y |", "$x$$y$", "$x\ny$", "$``$",
        "- $$\n  x\n- y\n  $$", "> $$\n> x\n\n$$", "> $$\nx\n$$", "$(pwd)/$(date)", "$$ | $$\n--|--\n$$ | Nobu\n$$ | Joe",
        "| Nobu | $$ |\n| Joe | $$ |\n| Max | $ |", "Use $$ for the pid:\n```sh\nkill $$\n```\nAfter\n# Title",
        "The pid is $$ here\n# Title\nand $$ there", "Price: $$\n- Food\n- Drinks $$", "- Pid is $$\n  - also $$",
        "    echo $$\nText with $$ end", "$$\n- ](  $$", "$$x\n+ y$$", "a $$\n# T\n$$", "$$\n<div>\n$$", "a $$\nb\n---\n$$", "a $$\nb $$ c",
        "[a\\]$x$]: u\nsee [a\\]$x$]", "$.50/$.60", "https://a.example/$x$/b",
        "[a](https://$host$/x)", "<a href=\"$x$\">", "[$x$]: https://a.example", "[$x$]: a\nsee [$x$] and [b][$x$]",
        "$$\na\n\nb\n$$", "$" + String(repeating: "a", count: 1_001) + "$",
    ])
    func left(_ text: String) {
        #expect(formulas(text) == [])
        #expect(MarkdownMath(text).markdown == text)
    }

    @Test("Where a formula can't be, its source comes back")
    func restored() {
        let math = MarkdownMath("$$x$$\n\n$y$")
        let lines = math.markdown.components(separatedBy: "\n\n")
        let blocks = math.restore([MarkdownBlock(content: .code(language: nil, lines[0])),
                                   MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: "a", link: "b" + lines[1])]))),
                                   MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: lines[1], style: .code)])))])
        #expect(blocks.map(\.content) == [.code(language: nil, "$$x$$"),
                                          .paragraph(MarkdownText([MarkdownSpan(text: "a", link: "b$y$")])),
                                          .paragraph(MarkdownText([MarkdownSpan(text: "$y$", style: .code)]))])
    }

    @Test("A changed symbol marks the whole formula, on both sides")
    func change() throws {
        let diff = MarkdownDiff(blocks("Let $x + 1$ be."), blocks("Let $x + 2$ be."))
        let row = try #require(diff.rows.first)
        #expect(diff.rows.count == 1 && row.kind == .modified)
        #expect(row.leftMarks.text == [4..<9] && row.rightMarks.text == [4..<9])
        guard case .paragraph(let woven)? = row.woven?.block.content else { Issue.record("not woven"); return }
        #expect(woven.spans.compactMap(\.formula?.source) == ["x + 1", "x + 2"])
    }

    @Test("A formula and the same letters as text differ")
    func kind() {
        #expect(MarkdownDiff(blocks("a $x$ b"), blocks("a x b")).stats.modifications == 1)
        #expect(MarkdownDiff(blocks("a $x$ b"), blocks("a $$x$$ b")).stats.modifications == 1)
        #expect(MarkdownDiff(blocks("a $x$ b"), blocks("a $`x`$ b")).stats.isIdentical)
    }

    @Test("What a formula on its own is part of still counts", arguments: [
        MarkdownSpan(text: "", link: "https://a.example"), MarkdownSpan(text: "", image: "a.png"),
        MarkdownSpan(text: "", style: .strikethrough), MarkdownSpan(text: "", style: .bold),
    ])
    func wrapped(_ look: MarkdownSpan) {
        let math = MarkdownMath("$$x$$")
        func block(_ look: MarkdownSpan) -> MarkdownBlock {
            var span = look
            span.text = math.markdown
            return math.restore([MarkdownBlock(content: .paragraph(MarkdownText([span])))])[0]
        }
        let result = block(look)
        #expect(result != block(MarkdownSpan(text: "")) && result.key != block(MarkdownSpan(text: "")).key)
        guard case .paragraph(let text) = result.content else { Issue.record("not text"); return }
        #expect(text.spans[0].link == look.link && text.spans[0].image == look.image && text.spans[0].style == look.style)
    }

    @Test("Formulas side by side stay apart")
    func adjacent() {
        let formula = MarkdownFormula(source: "a", isDisplay: false)
        var two = MarkdownText()
        two.append(MarkdownSpan(text: "a", formula: formula))
        two.append(MarkdownSpan(text: "a", formula: formula))
        #expect(two.spans.count == 2)
    }

    @Test("Fences of math and mermaid are drawings, and two versions of one don't combine")
    func drawings() {
        func fence(_ language: String?, _ text: String) -> MarkdownBlock { MarkdownBlock(content: .code(language: language, text)) }
        #expect(fence("mermaid", "graph LR").content.drawing == MarkdownDrawing(kind: .mermaid, source: "graph LR"))
        #expect(fence("Math", "x").content.drawing?.kind == .math && fence("{mermaid}", "x").content.drawing?.kind == .mermaid)
        #expect(fence("swift", "x").content.drawing == nil && fence(nil, "x").content.drawing == nil)
        #expect(fence("mermaid", " \n").content.drawing == nil)
        #expect(fence("mermaid", String(repeating: "a", count: 50_001)).content.drawing == nil)
        let row = MarkdownDiff([fence("mermaid", "graph LR\nA-->B")], [fence("mermaid", "graph LR\nA-->C")]).rows[0]
        #expect(row.kind == .modified && row.woven == nil)
    }

    @Test("Text built to be slow is read quickly", arguments: [
        "$", "$$", "$a ", "$$a\n", "`$", "$`", "$$\na\n", "\\$", "$a$ ", "$$a$$ b\n", "|$a|", "$$$ ", "$$\n- ", "- $$ a\n", "> $$ a\n", "](", "<a$", "[$", "[$]: a\n", "$$a\n$$ ",
    ])
    func hostile(_ piece: String) {
        let text = String(repeating: piece, count: 500_000 / piece.utf8.count)
        let start = ContinuousClock.now
        _ = MarkdownMath(text)
        // Seconds on a slow Mac, and minutes if it were quadratic.
        #expect(ContinuousClock.now - start < .seconds(20))
    }
}
