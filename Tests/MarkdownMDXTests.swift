import Foundation
import Testing
@testable import Differentialis

/// Taking code out of MDX and putting it back as blocks (issue #233). Nothing here is ever run.
@Suite("MDX")
struct MarkdownMDXTests {
    /// Stands in for Foundation's parser, which Linux lacks: each run of lines is a paragraph.
    private func blocks(_ text: String) -> [MarkdownBlock] {
        let mdx = MarkdownMDX(text)
        let paragraphs = mdx.markdown.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }
        return mdx.restore(paragraphs.filter { !$0.allSatisfy(\.isWhitespace) }.map {
            MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: $0)])))
        })
    }

    private func component(_ name: String, _ properties: (String, String?)...) -> MarkdownBlock.Content {
        .component(MarkdownComponent(name: name, properties: properties.map { .init(name: $0.0, value: $0.1) }))
    }

    private func paragraph(_ text: String) -> MarkdownBlock.Content {
        .paragraph(MarkdownText([MarkdownSpan(text: text)]))
    }

    @Test("Imports, exports, expressions, and components around Markdown")
    func pieces() {
        let result = blocks("""
        import { Chart } from './parts'
        import Map from "./map"

        export const meta = {
          title: 'Hi',

          tags: ["a"],
        }

        # Hello
        <Chart data={sales} kind="bar" wide />

        Text here

        {/* a note */}

        {items.map(i => <li key={i}>Don't {`${i} }`}</li>)}
        """)
        #expect(result.map(\.content) == [
            .code(language: "jsx", "import { Chart } from './parts'\nimport Map from \"./map\""),
            .code(language: "jsx", "export const meta = {\n  title: 'Hi',\n\n  tags: [\"a\"],\n}"),
            paragraph("# Hello"),
            component("Chart", ("data", "{sales}"), ("kind", "\"bar\""), ("wide", nil)),
            paragraph("Text here"),
            .code(language: "jsx", "{/* a note */}"),
            .code(language: "jsx", "{items.map(i => <li key={i}>Don't {`${i} }`}</li>)}"),
        ])
    }

    @Test("A component's content is Markdown inside it")
    func nesting() {
        let result = blocks("""
        <Tabs>
          <Tab.Item title="One"
            {...rest}>
            First

            Second</Tab.Item>
          <Tab.Item>Third</Tab.Item>
        </Tabs>

        After
        """)
        #expect(result.map(\.content) == [
            component("Tabs"),
            component("Tab.Item", ("title", "\"One\""), ("", "{...rest}")),
            paragraph("First"), paragraph("Second"),
            component("Tab.Item"), paragraph("Third"),
            paragraph("After"),
        ])
        #expect(result.map(\.containers.count) == [0, 1, 2, 2, 1, 2, 0])
    }

    @Test("What only looks like code stays Markdown", arguments: [
        "<https://a.example>", "a < b and c > d", "important words", "< not a tag", "<3 fruit",
        "{unclosed", "<Chart kind=", "text <Badge /> in a line", "<a@b.example>", "</Nothing>", "import",
    ])
    func markdown(_ line: String) {
        #expect(MarkdownMDX(line).pieces.isEmpty)
        #expect(MarkdownMDX(line).markdown == line)
    }

    @Test("Fenced code is left alone, in lists and quotes too")
    func fences() {
        for (open, close) in [("```jsx", "```"), ("~~~~", "~~~~~"), ("- ```", "  ```"), ("> ```", "> ```"), ("1. ```", "   ```")] {
            let text = "\(open)\n\n<Chart />\n\n{a}\n\(close)\n<Map />"
            let mdx = MarkdownMDX(text)
            #expect(mdx.pieces == [.component(MarkdownComponent(name: "Map"))], "\(open)")
        }
        #expect(MarkdownMDX("```a`\n<Map />").pieces.isEmpty)
    }

    @Test("Comments are kept whole")
    func comments() {
        let mdx = MarkdownMDX("<!-- one\n\n<Chart />\n-->\n<Map />")
        #expect(mdx.pieces == [.component(MarkdownComponent(name: "Map"))])
        #expect(mdx.markdown.hasPrefix("<!-- one\n\n<Chart />\n-->"))
    }

    @Test("A document can't pretend to be a marker, and markers read as code still work")
    func markers() {
        let mdx = MarkdownMDX("<A />\n\n<B />")
        let lines = mdx.markdown.split(separator: "\n")
        #expect(lines.count == 2)
        let code = MarkdownBlock(content: .code(language: nil, lines.joined(separator: "\n\n")))
        #expect(mdx.restore([code]).map(\.content) == [component("A"), component("B")])
        #expect(!MarkdownMDX("<A />").markdown.contains(lines[0]))
    }

    @Test("Expressions within text show as code")
    func inlineExpressions() {
        let block = MarkdownBlock(content: .paragraph(MarkdownText([
            MarkdownSpan(text: "Sum {a + {b: 1}.b} é {x} {"), MarkdownSpan(text: "{y}", style: .code)])))
        guard case .paragraph(let text) = MarkdownMDX("").restore([block])[0].content else { Issue.record("not text"); return }
        #expect(text.plain == "Sum {a + {b: 1}.b} é {x} {{y}")
        #expect(text.spans.map(\.style) == [[], .code, [], .code, [], .code])
    }

    @Test("Changed properties are highlighted by name, wherever they moved")
    func propertyMarks() {
        func block(_ properties: (String, String?)...) -> MarkdownBlock {
            MarkdownBlock(content: .component(MarkdownComponent(name: "Chart",
                properties: properties.map { .init(name: $0.0, value: $0.1) })))
        }
        let old = block(("data", "{sales}"), ("kind", "\"line\""), ("old", nil))
        let new = block(("kind", "\"bar\""), ("data", "{sales}"), ("size", "{2}"))
        let diff = MarkdownDiff([old], [new])
        #expect(diff.rows.map(\.kind) == [.modified])
        func marked(_ block: MarkdownBlock, _ marks: MarkdownMarks) -> [String] {
            let characters = Array(block.plain)
            return marks.text.map { String(characters[$0]) }
        }
        #expect(old.plain == "Chart data {sales} kind \"line\" old")
        #expect(marked(old, diff.rows[0].leftMarks) == ["\"line\"", "old"])
        #expect(marked(new, diff.rows[0].rightMarks) == ["\"bar\"", "size", "{2}"])
        #expect(MarkdownDiff([old], [MarkdownBlock(content: .component(MarkdownComponent(name: "Map")))])
            .rows.map(\.kind) == [.deleted, .inserted])
    }

    @Test("Code fences name their language the way R Markdown and Quarto write it", arguments: [
        ("js {1,3}", "js"), ("{r}", "r"), ("{r, echo=FALSE}", "r"), ("{python label, a=1}", "python"),
        ("{.python .numbered}", "python"), ("{{r}}", "r"), ("{}", nil), ("{echo=FALSE}", nil), ("", nil),
    ])
    func codeLanguage(_ info: String, _ language: String?) {
        #expect(MarkdownBlock.codeLanguage(info) == language)
    }

    @Test("Files are Markdown by name")
    func fileNames() {
        for name in ["a.mdx", "a.qmd", "analysis.Rmd"] {
            let source = ComparisonSource.file(URL(fileURLWithPath: "/nonexistent/\(name)"))
            #expect(source.syntaxLanguage == .markdown)
            #expect(source.isMDX == name.hasSuffix("mdx"))
        }
    }

    @Test("Deep nesting is refused")
    func depth() {
        #expect(MarkdownMDX(String(repeating: "<A>\n", count: 101)).isTooDeep)
        #expect(!MarkdownMDX(String(repeating: "<A>\n", count: 90) + String(repeating: "</A>\n", count: 90)).isTooDeep)
        let deep = blocks(String(repeating: "<A>\n", count: 90))
        #expect(deep.count == 90)
        #expect(deep.map(\.containers.count).max() == 12)
    }

    @Test("Text built to be slow is read in bounded time", arguments: [
        "{", "{\n\n", "<A ", "<A>\n", "<A b={\n\n", "import {\n\n", "`${", "<A b=\"\n\n", "<!--\n\n", "</A>\n", "<A/>\n",
        "{'\n\n", "{/*\n\n", "<A>x</A>", "<A>\n</A>\n", "<A><A ",
    ])
    func hostile(_ piece: String) {
        let text = String(repeating: piece, count: 500_000 / piece.utf8.count)
        let start = ContinuousClock.now
        let mdx = MarkdownMDX(text)
        _ = mdx.restore([MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: text)])))])
        let time = ContinuousClock.now - start
        #expect(time < .seconds(20), "\(piece.debugDescription) took \(time)")
        print("MDX hostile \(piece.debugDescription): \(time)")
    }

    @Test("Random mixtures never crash, and every piece comes back")
    func random() {
        var generator = SystemRandomNumberGenerator()
        let parts = ["<A>", "</A>", "<B c={1}>", "</B>", "<C />", "{x}", "{", "}", "`", "```", "\n", "\n\n", "  ", "text", "'", "\"",
                     "import a", "export b", "<!--", "-->", "- ", "> ", "é", "\\", "</", "/>", "<>", "</>", "//", "/*", "*/", "\r\n"]
        for _ in 0..<3_000 {
            let text = (0..<Int.random(in: 1...30, using: &generator)).map { _ in parts.randomElement(using: &generator)! }.joined()
            let mdx = MarkdownMDX(text)
            let found = mdx.markdown.split(separator: "\n").count { $0.contains("mdx") }
            #expect(found == mdx.pieces.count, "\(text.debugDescription)")
            _ = blocks(text)
        }
    }
}
