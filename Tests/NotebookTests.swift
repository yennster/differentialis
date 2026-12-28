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
        var output = NotebookOutput(text: "1\n2")
        output.isStream = true
        #expect(result.map(\.content) == [.paragraph(MarkdownText([MarkdownSpan(text: "Hi there")])),
                                          .code(language: "python", "print(1)"), .output(output), .code(language: nil, "raw")])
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
        #expect(try blocks(code("x", outputs: #"{"output_type": "stream", "text": "\#(long)"}"#))[1].plain.count == 100_002)
    }
}
