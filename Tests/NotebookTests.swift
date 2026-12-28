import Foundation
import Testing
@testable import Differentialis

/// Reading Jupyter notebooks for the preview (issue #236). Their code is never run.
@Suite("Notebooks")
struct NotebookTests {
    private func notebook(_ cells: String, metadata: String = #"{"language_info": {"name": "Python"}}"#) -> Data {
        Data(#"{"nbformat": 4, "metadata": \#(metadata), "cells": [\#(cells)]}"#.utf8)
    }

    private func blocks(_ cells: String) throws -> [MarkdownBlock] {
        try Notebook(notebook(cells)).blocks { text in
            [MarkdownBlock(content: .paragraph(MarkdownText([MarkdownSpan(text: text)])))]
        }
    }

    private func code(_ source: String, count: Int = 1, outputs: String = "") -> String {
        #"{"cell_type": "code", "execution_count": \#(count), "source": "\#(source)", "outputs": [\#(outputs)]}"#
    }

    @Test("Cells become blocks in order")
    func cells() throws {
        let result = try blocks(#"{"cell_type": "markdown", "source": ["Hi ", "there"]},"#
            + code("print(1)", count: 3, outputs: #"{"output_type": "stream", "text": ["1\n"]}, {"output_type": "stream", "text": "2\n"}"#)
            + #",{"cell_type": "raw", "source": "raw"}"#)
        #expect(result[2].plain == "1\n2")
        #expect(result.filter { $0.plain != "1\n2" }.map(\.content) == [.paragraph(MarkdownText([MarkdownSpan(text: "Hi there")])),
                                          .code(language: "python", "print(1)"), .code(language: nil, "raw")])
        #expect(result.map(\.containers) == [[], [.cell(count: 3)], [.cell(count: nil)], []])
    }

    @Test("Running a notebook again without other effects isn't a change")
    func rerun() throws {
        let diff = MarkdownDiff(try blocks(code("x", count: 1)), try blocks(code("x", count: 9)))
        #expect(diff.stats.isIdentical)
    }

    @Test("HTML and pictures are named, not shown, and a redrawn picture is a change")
    func richOutput() throws {
        func output(_ image: String) -> String {
            code("plot()", outputs: #"{"output_type": "display_data", "data": {"text/plain": "<Figure>", "image/png": "\#(image)", "text/html": "<script>alert(1)</script>"}}"#)
        }
        let old = try blocks(output("AAAA")), new = try blocks(output("BBBB"))
        #expect(old[1].plain == "<Figure>\nimage/png, text/html")
        #expect(MarkdownDiff(old, old).stats.isIdentical)
        let diff = MarkdownDiff(old, new)
        #expect(diff.rows.map(\.kind) == [.equal, .modified])
        let characters = Array(new[1].plain)
        #expect(diff.rows[1].rightMarks.text.map { String(characters[$0]) } == ["image/png, text/html"])
    }

    @Test("Errors show their message, and terminal colors are dropped")
    func errors() throws {
        let result = try blocks(code("1/0", outputs: #"{"output_type": "error", "ename": "ZeroDivisionError", "evalue": "\u001b[31mdivision\u001b[0m by zero\u0007", "traceback": []}"#))
        #expect(result[1].plain == "ZeroDivisionError: division by zero")
    }

    @Test("A change in what isn't shown is still a change")
    func hiddenChanges() throws {
        let plain = #"{"output_type": "execute_result", "execution_count": 1, "data": {"text/plain": "a"}}"#
        func stream(_ text: String) -> String { #"{"output_type": "stream", "text": "\#(text)"}"# }
        let long = String(repeating: "ab ", count: 50_000)
        func many(_ last: String) -> String { (Array(repeating: plain, count: 250) + [last]).joined(separator: ",") }
        func types(_ last: Int) -> String {
            let data = (0..<30).map { #""x/\#($0 + 10)": "\#($0 == 29 ? last : 0)""# }.joined(separator: ",")
            return #"{"output_type": "display_data", "data": {\#(data)}}"#
        }
        let pairs = [
            (many(plain), many(plain.replacingOccurrences(of: "\"a\"", with: "\"b\""))),
            (stream(long + "x"), stream(long + "y")),
            (stream(long) + "," + stream("x"), stream(long) + "," + stream("y")),
            (types(1), types(2)),
            (#"{"output_type": "error", "traceback": ["x"]}"#, #"{"output_type": "error", "traceback": ["y"]}"#),
            (#"{"output_type": "error", "ename": "E", "evalue": "", "traceback": ["x"]}"#, #"{"output_type": "error", "ename": "E", "evalue": "", "traceback": ["y"]}"#),
            (#"{"output_type": "new", "a": 1}"#, #"{"output_type": "new", "a": 2}"#),
            (#"{"output_type": "stream", "text": ["v", 1]}"#, #"{"output_type": "stream", "text": ["v", 2]}"#),
            ("1", "2"),
            (#"{"output_type": "error", "ename": "E", "evalue": "", "traceback": "x"}"#, #"{"output_type": "error", "ename": "E", "evalue": "", "traceback": "y"}"#),
            (#"{"output_type": "display_data", "data": {"": "x"}}"#, #"{"output_type": "display_data", "data": {"": "y"}}"#),
            (#"{"output_type": "display_data", "data": {"\u0001": "x"}}"#, #"{"output_type": "display_data", "data": {"\u0001": "y"}}"#),
        ]
        for (index, pair) in pairs.enumerated() {
            let old = try blocks(code("x", outputs: pair.0)), new = try blocks(code("x", outputs: pair.1))
            #expect(MarkdownDiff(old, old).stats.isIdentical, "pair \(index)")
            let diff = MarkdownDiff(old, new)
            #expect(!diff.stats.isIdentical, "pair \(index)")
            for row in diff.rows where row.kind == .modified {
                #expect(!row.leftMarks.text.isEmpty && !row.rightMarks.text.isEmpty, "pair \(index)")
            }
        }
        let recounted = plain.replacingOccurrences(of: "1", with: "7")
        #expect(MarkdownDiff(try blocks(code("x", outputs: many(plain))), try blocks(code("x", outputs: many(recounted)))).stats.isIdentical)
        func attached(_ data: String) -> String {
            #"{"cell_type": "markdown", "source": "![x](attachment:a.png)", "attachments": {"a.png": {"image/png": "\#(data)"}}}"#
        }
        #expect(!MarkdownDiff(try blocks(attached("AA")), try blocks(attached("BB"))).stats.isIdentical)
    }

    @Test("A change to one output leaves the others alone, however much text there is")
    func independentOutputs() throws {
        let long = String(repeating: "word ", count: 6_000)
        func cells(_ first: String) -> String {
            ([first] + (1..<14).map { "\($0) " + long }).map { code("x", outputs: #"{"output_type": "stream", "text": "\#($0)"}"#) }
                .joined(separator: ",")
        }
        let diff = MarkdownDiff(try blocks(cells("a " + long)), try blocks(cells("b")))
        #expect(diff.rows.filter { $0.kind.isChange }.count <= 2)
        #expect(diff.rows.last?.kind == .equal)
    }

    @Test("Control characters are dropped without taking text with them")
    func control() {
        #expect(NotebookOutput.clean("a\u{1B}[1;31mb\u{1B}[0mc") == "abc")
        #expect(NotebookOutput.clean("ok\u{1B}[秘密 1") == "ok秘密 1")
        #expect(NotebookOutput.clean("10%\r20%\r\nend\u{202E}") == "10%\n20%\nend\u{202E}")
    }

    @Test("A notebook full of output is compared in reasonable time")
    func largeOutput() throws {
        func notebook(_ word: String) throws -> [MarkdownBlock] {
            let text = (0..<2_000).map { "line \($0) of what a long-running cell printed: \(word)" }.joined(separator: "\\n")
            return try blocks((0..<200).map { code("x\($0)", outputs: #"{"output_type": "stream", "text": "\#(text)"}"#) }.joined(separator: ","))
        }
        let old = try notebook("a"), new = try notebook("b")
        let start = ContinuousClock.now
        #expect(!MarkdownDiff(old, new).stats.isIdentical)
        let time = ContinuousClock.now - start
        print("Notebook: diffed in \(time)")
        #expect(time < .seconds(40))
    }

    @Test("Anything else is refused", arguments: [
        "", "[]", "{}", #"{"cells": 1}"#, #"{"cells": [1]}"#, #"{"cells": [{"cell_type": "code"}]}"#,
        #"{"worksheets": [{"cells": []}]}"#, #"{"cells": [{"cell_type": "code", "source": [1]}]}"#,
    ])
    func damaged(_ text: String) {
        #expect(throws: Notebook.Failure.self) { try Notebook(Data(text.utf8)) }
    }

    @Test("Odd values don't crash, and size is limited")
    func hostile() throws {
        #expect(throws: Notebook.Failure.self) { try Notebook(Data(String(repeating: "[", count: 1_000_000).utf8)) }
        let nested = #"{"cells": [], "metadata": "# + String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000) + "}"
        #expect(throws: Notebook.Failure.self) { try Notebook(Data(nested.utf8)) }
        let many = Array(repeating: #"{"cell_type": "raw", "source": ""}"#, count: 5_001).joined(separator: ",")
        #expect(throws: Notebook.Failure.self) { try Notebook(notebook(many)) }
        let odd = code("x", outputs: #"1, null, {}, {"output_type": 3}, {"output_type": "display_data", "data": {"a/b": {"c": [1e400, null]}}}"#)
        _ = try? blocks(odd)
        let outputs = Array(repeating: #"{"output_type": "execute_result", "data": {"text/plain": "a"}}"#, count: 300).joined(separator: ",")
        #expect(try blocks(code("x", outputs: outputs)).last?.plain == "100 more outputs")
        let long = String(repeating: "ab", count: 200_000)
        #expect(try blocks(code("x", outputs: #"{"output_type": "stream", "text": "\#(long)"}"#))[1].plain.count == 20_002)
    }
}
