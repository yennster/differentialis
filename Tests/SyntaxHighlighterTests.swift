import Testing
import Foundation
@testable import Differentialis

@Suite("Syntax highlighting")
struct SyntaxHighlighterTests {
    /// The text each token covers, paired with its kind, for readable expectations.
    private func spans(_ line: String, _ language: SyntaxLanguage) -> [String: SyntaxTokenKind] {
        let tokens = SyntaxHighlighter.tokenize(lines: [line], language: language)[0]
        return pieces(line, tokens)
    }

    private func pieces(_ line: String, _ tokens: [SyntaxToken]) -> [String: SyntaxTokenKind] {
        let chars = Array(line)
        var result: [String: SyntaxTokenKind] = [:]
        for token in tokens {
            result[String(chars[token.range])] = token.kind
        }
        return result
    }

    private func lines(_ text: String, _ language: SyntaxLanguage) -> [[String: SyntaxTokenKind]] {
        let split = LineDiff.split(text)
        let tokens = SyntaxHighlighter.tokenize(text: text, language: language)
        return zip(split, tokens).map { pieces($0, $1) }
    }

    // MARK: - Language detection

    @Test func detectsLanguagesFromFileNames() {
        #expect(SyntaxLanguage(fileName: "Package.swift") == .swift)
        #expect(SyntaxLanguage(fileName: "src/App.TSX") == .typeScript)
        #expect(SyntaxLanguage(fileName: "index.mjs") == .javaScript)
        #expect(SyntaxLanguage(fileName: "setup.py") == .python)
        #expect(SyntaxLanguage(fileName: ".eslintrc.json") == .json)
        #expect(SyntaxLanguage(fileName: "ci.yml") == .yaml)
        #expect(SyntaxLanguage(fileName: "README.md") == .markdown)
        #expect(SyntaxLanguage(fileName: "build.sh") == .shell)
        #expect(SyntaxLanguage(fileName: ".zshrc") == .shell)
        #expect(SyntaxLanguage(fileName: "/Users/me/.bash_profile") == .shell)
        #expect(SyntaxLanguage(fileName: "main.cpp") == .cFamily)
        #expect(SyntaxLanguage(fileName: "View.m") == .cFamily)
        #expect(SyntaxLanguage(fileName: "notes.txt") == nil)
        #expect(SyntaxLanguage(fileName: "Makefile") == nil)
        #expect(SyntaxLanguage(fileName: ".gitignore") == nil)
    }

    // MARK: - Per-language basics

    @Test func swiftLine() {
        let s = spans(#"@MainActor func load(id: Int) -> String? { return "x\"y" // done"#, .swift)
        #expect(s["@MainActor"] == .attribute)
        #expect(s["func"] == .keyword)
        #expect(s["Int"] == .type)
        #expect(s["String"] == .type)
        #expect(s["return"] == .keyword)
        #expect(s[#""x\"y""#] == .string)
        #expect(s["// done"] == .comment)
        #expect(s["load"] == nil)
        #expect(s["id"] == nil)
    }

    @Test func swiftDirectivesLiteralsAndNumbers() {
        let s = spans("#if DEBUG let x = nil ?? 0x1F + 1.5e-3", .swift)
        #expect(s["#if"] == .attribute)
        #expect(s["DEBUG"] == nil)   // all caps: a constant, not a type
        #expect(s["nil"] == .literal)
        #expect(s["0x1F"] == .number)
        #expect(s["1.5e-3"] == .number)
    }

    @Test func memberAccessIsNotAKeyword() {
        let s = spans("node.type = options.default", .typeScript)
        #expect(s["type"] == nil)
        #expect(s["default"] == nil)
        #expect(spans("type Point = { x: number }", .typeScript)["type"] == .keyword)
    }

    @Test func keywordsUsedAsLabelsStayPlain() {
        let swift = spans("move(in: view, default: 1)", .swift)
        #expect(swift["in"] == nil)
        #expect(swift["default"] == nil)
        #expect(spans("    default: break", .swift)["default"] == .keyword)
        #expect(spans("switch x { default: break }", .swift)["default"] == .keyword)
        let js = spans("const o = { default: 1, if: 2 }; o ? a : b", .javaScript)
        #expect(js["default"] == nil)
        #expect(js["if"] == nil)
        #expect(js["const"] == .keyword)
        // Python has no such labels: `lambda:` is always the keyword.
        #expect(spans("sorted(xs, key=lambda: 0)", .python)["lambda"] == .keyword)
    }

    @Test func swiftNestedBlockCommentsSpanLines() {
        let result = lines("""
        let a = 1 /* outer
        /* inner */ still comment
        end */ let b = 2
        """, .swift)
        #expect(result[0]["/* outer"] == .comment)
        #expect(result[1]["/* inner */ still comment"] == .comment)
        #expect(result[2]["end */"] == .comment)
        #expect(result[2]["let"] == .keyword)
        #expect(result[2]["2"] == .number)
    }

    @Test func multilineStringsCarryAcrossLines() {
        let swift = lines(#"""
        let s = """
        if not code
        """
        return s
        """#, .swift)
        #expect(swift[1]["if not code"] == .string)
        #expect(swift[3]["return"] == .keyword)

        let python = lines("""
        x = '''doc
        def not_a_def
        ''' if y else None
        """, .python)
        #expect(python[1]["def not_a_def"] == .string)
        #expect(python[2]["if"] == .keyword)
        #expect(python[2]["None"] == .literal)
    }

    @Test func unterminatedSingleLineStringStopsAtEndOfLine() {
        let result = lines("""
        let s = "open
        return
        """, .swift)
        #expect(result[0]["\"open"] == .string)
        #expect(result[1]["return"] == .keyword)
    }

    @Test func pythonPrefixesDecoratorsAndComments() {
        let s = spans(#"@functools.wraps(f) def g(): return rb"\x00" # bytes"#, .python)
        #expect(s["@functools.wraps"] == .attribute)
        #expect(s["def"] == .keyword)
        #expect(s[#"rb"\x00""#] == .string)
        #expect(s["# bytes"] == .comment)
        #expect(s["rb"] == nil)
    }

    @Test func javaScriptTemplateLiteralSpansLines() {
        let result = lines("""
        const s = `a
        if ${b}`; let c = $d
        """, .javaScript)
        #expect(result[0]["const"] == .keyword)
        #expect(result[1]["if ${b}`"] == .string)
        #expect(result[1]["let"] == .keyword)
        #expect(result[1]["$d"] == nil)   // `$` is an identifier character in JS
    }

    @Test func jsonKeysValuesAndLiterals() {
        let s = spans(#"{"name": "diff", "count" : 3, "ok": true, "none": null}"#, .json)
        #expect(s[#""name""#] == .property)
        #expect(s[#""count""#] == .property)
        #expect(s[#""diff""#] == .string)
        #expect(s["3"] == .number)
        #expect(s["true"] == .literal)
        #expect(s["null"] == .literal)
    }

    @Test func yamlKeysCommentsAndScalars() {
        #expect(spans("  - name: build # step", .yaml)["name"] == .property)
        #expect(spans("  - name: build # step", .yaml)["# step"] == .comment)
        let url = spans("url: http://example.com#anchor", .yaml)
        #expect(url["url"] == .property)
        #expect(url["#anchor"] == nil)   // not at a word start
        #expect(spans("enabled: True", .yaml)["True"] == .literal)
        #expect(spans(#""quoted key": 'v'"#, .yaml)[#""quoted key""#] == .property)
        #expect(spans(#""quoted key": 'v'"#, .yaml)["'v'"] == .string)
        #expect(spans("a:b: c", .yaml)["a:b"] == .property)
        #expect(spans("- plain item", .yaml).isEmpty)
    }

    @Test func shellVariablesStringsAndComments() {
        let s = spans(#"if [ -n "$HOME" ]; then echo ${PATH} $1 'it''s' --done; fi # end"#, .shell)
        #expect(s["if"] == .keyword)
        #expect(s["then"] == .keyword)
        #expect(s["fi"] == .keyword)
        #expect(s["${PATH}"] == .property)
        #expect(s["$1"] == .property)
        #expect(s[#""$HOME""#] == .string)
        #expect(s["# end"] == .comment)
        #expect(s["done"] == nil)
        #expect(spans("echo a#b ${#arr}", .shell)["${#arr}"] == .property)
        #expect(spans("echo a#b ${#arr}", .shell)["#b ${#arr}"] == nil)
    }

    @Test func shellHeredocsEndAtTheirTerminator() {
        let result = lines("""
        cat <<-'EOF' > out.txt
        Don't panic
        \tEOF
        echo hi # done
        """, .shell)
        #expect(result[0]["<<-'EOF'"] == .attribute)
        #expect(result[1]["Don't panic"] == .string)
        #expect(result[2]["\tEOF"] == .string)
        #expect(result[3]["# done"] == .comment)
        #expect(result[3]["echo hi"] == nil)
        // A here-string and arithmetic shifts are not here-documents.
        #expect(lines("x=$(( 1 << 2 ))\nif true", .shell)[1]["if"] == .keyword)
        #expect(lines("mask=$(( 1 << bits ))\nif true", .shell)[1]["if"] == .keyword)
        #expect(lines("(( x <<= n ))\nif true", .shell)[1]["if"] == .keyword)
        #expect(lines("echo \"))\"; (( a << b ))\nif true", .shell)[1]["if"] == .keyword)
        #expect(lines("let x=1<<bits\nif true", .shell)[1]["if"] == .keyword)
        let afterQuotedParens = lines("echo \"((\"; cat <<EOF\nit's\nEOF\nif true", .shell)
        #expect(afterQuotedParens[1]["it's"] == .string)
        #expect(afterQuotedParens[3]["if"] == .keyword)
        // Delimiters with punctuation, quoted or backslash-escaped, end where they should.
        for opener in ["cat <<END-OF.TEXT", "cat <<'END-OF.TEXT'", "cat <<\\END-OF.TEXT;"] {
            let heredoc = lines("\(opener)\nDon't\nEND-OF.TEXT\nif true", .shell)
            #expect(heredoc[1]["Don't"] == .string, "\(opener)")
            #expect(heredoc[3]["if"] == .keyword, "\(opener)")
        }
        #expect(lines("tr a b <<< word\nif true", .shell)[1]["if"] == .keyword)
        // ANSI-C quoting escapes its quote and stays on its line.
        let ansi = lines("echo $'it\\'s'\nif true", .shell)
        #expect(ansi[0]["$'it\\'s'"] == .string)
        #expect(ansi[1]["if"] == .keyword)
    }

    @Test func javaScriptRegexLiteralsDontOpenStringsOrComments() {
        let result = lines("""
        x = s.replace(/`/g, '').replace(/\\/*$/, "")
        const y = a / b / c
        return /[/]x/i.test(z)
        """, .javaScript)
        #expect(result[0]["/`/g"] == .string)
        #expect(result[0]["/\\/*$/"] == .string)
        #expect(result[1]["const"] == .keyword)
        #expect(result[1].count == 1)   // division, not a regex
        #expect(result[2]["/[/]x/i"] == .string)
        #expect(result[2]["return"] == .keyword)
        #expect(spans("n = i++ / 2 + y / 3", .javaScript).values.allSatisfy { $0 == .number })
        #expect(spans("const e = <p>a</p><b>c</b>", .javaScript)["const"] == .keyword)
        #expect(spans("const e = <p>a</p><b>c</b>", .javaScript).count == 1)
        #expect(spans("f(x => /a/.test(x))", .javaScript)["/a/"] == .string)
    }

    @Test func numbersInRangesAndCppSeparators() {
        let swift = spans("for i in 1...5 { t.0 }", .swift)
        #expect(swift["1"] == .number)
        #expect(swift["5"] == .number)
        #expect(swift[".5"] == nil)
        #expect(spans("int n = 1'000'000;", .cFamily)["1'000'000"] == .number)
    }

    @Test func cFamilyPreprocessorAndObjectiveC() {
        let include = spans("#include <stdio.h> // io", .cFamily)
        #expect(include["#include"] == .attribute)
        #expect(include["<stdio.h>"] == .string)
        #expect(include["// io"] == .comment)
        let objc = spans(#"@property (nonatomic) NSString *name; // x"#, .cFamily)
        #expect(objc["@property"] == .keyword)
        #expect(objc["NSString"] == .type)
        let cpp = spans("static_cast<uint8_t>(x) == nullptr ? 'a' : sizeof(int)", .cFamily)
        #expect(cpp["static_cast"] == .keyword)
        #expect(cpp["uint8_t"] == .type)
        #expect(cpp["nullptr"] == .literal)
        #expect(cpp["'a'"] == .string)
        #expect(spans("x = a # b", .cFamily)["#"] == nil)   // only a directive at line start
    }

    @Test func markdownBlocks() {
        let result = lines("""
        # Title
        - item with `code` and [link](https://x.y)
        ```swift
        # not a heading
        ```
        > quoted
        1. first <!-- note
        still note --> after
        """, .markdown)
        #expect(result[0]["# Title"] == .heading)
        #expect(result[1]["-"] == .keyword)
        #expect(result[1]["`code`"] == .string)
        #expect(result[1]["(https://x.y)"] == .property)
        #expect(result[2]["```swift"] == .string)
        #expect(result[3]["# not a heading"] == .string)
        #expect(result[4]["```"] == .string)
        #expect(result[5]["> quoted"] == .comment)
        #expect(result[6]["1."] == .keyword)
        #expect(result[6]["<!-- note"] == .comment)
        #expect(result[7]["still note -->"] == .comment)
        #expect(result[7].count == 1)
        #expect(spans("#hashtag", .markdown).isEmpty)
        // ```code``` is inline code, not a fence: the next line is still a heading.
        let inline = lines("```code``` here\n# Next", .markdown)
        #expect(inline[0]["```code```"] == .string)
        #expect(inline[1]["# Next"] == .heading)
    }

    // MARK: - Multi-line state edge cases

    @Test func swiftInterpolationKeepsInnerQuotesInside() {
        let result = lines(#"""
        let s = "count: \(items.joined(separator: ", "))" // n
        let t = "\(a["k"]) and \(b ? "(" : ")")"
        return s
        """#, .swift)
        #expect(result[0][#""count: \(items.joined(separator: ", "))""#] == .string)
        #expect(result[0]["// n"] == .comment)
        #expect(result[1][#""\(a["k"]) and \(b ? "(" : ")")""#] == .string)
        #expect(result[2]["return"] == .keyword)
        // A multi-line string's interpolation holding a quoted `"""` doesn't close it.
        let multi = lines(#"""
        let m = """
        a \(x.joined(separator: "\"\"\"")) b
        """
        return m
        """#, .swift)
        #expect(multi[1][#"a \(x.joined(separator: "\"\"\"")) b"#] == .string)
        #expect(multi[3]["return"] == .keyword)
    }

    @Test func swiftRawStrings() {
        let s = spans(##"let p = #"C:\"# + "x" // path"##, .swift)
        #expect(s[##"#"C:\"#"##] == .string)
        #expect(s[#""x""#] == .string)
        #expect(s["// path"] == .comment)
        let twoHashes = spans(###"let q = ##"a "# b"## + 1"###, .swift)
        #expect(twoHashes[###"##"a "# b"##"###] == .string)
        #expect(twoHashes["1"] == .number)
        let interpolated = spans(##"let r = #"v: \#(f("a"))"#; let z"##, .swift)
        #expect(interpolated[##"#"v: \#(f("a"))"#"##] == .string)
        #expect(interpolated["let"] == .keyword)
        let multi = lines(##"""
        let raw = #"""
        a """ and \"\"\" stay inside
        """#
        return raw
        """##, .swift)
        #expect(multi[0][##"#""""##] == .string)
        #expect(multi[1][#"a """ and \"\"\" stay inside"#] == .string)
        #expect(multi[2][##""""#"##] == .string)
        #expect(multi[3]["return"] == .keyword)
        let fourHashes = spans(#####"let a = ####"a"###"####; let b = 1"#####, .swift)
        #expect(fourHashes[#####"####"a"###"####"#####] == .string)
        #expect(fourHashes["1"] == .number)
    }

    @Test func javaScriptNestedTemplateLiterals() {
        let result = lines("""
        const s = `a ${x ? `b` : "c"} d`;
        let y = 1
        """, .javaScript)
        #expect(result[0]["`a ${x ? `b` : \"c\"} d`"] == .string)
        #expect(result[1]["let"] == .keyword)
        #expect(result[1]["1"] == .number)
        // An interpolation spanning lines still skips the nested template inside it.
        let spanning = lines("""
        const t = `head ${
          cond ? `inner` : '}'
        } tail`
        let z = 2
        """, .typeScript)
        #expect(spanning[1]["  cond ? `inner` : '}'"] == .string)
        #expect(spanning[2]["} tail`"] == .string)
        #expect(spanning[3]["let"] == .keyword)
        // A quote the lexer can't place inside `${…}` (a regex, a comment) or a nested template
        // that runs onto the next line gives up on the interpolation instead of running on.
        let regex = lines("""
        const e = `${v.replace(/"/g, '&quot;')}`;
        let a = 1
        const n = `a ${x ? `b
        c` : ''} d`;
        let b = 2
        """, .javaScript)
        #expect(regex[0]["`${v.replace(/\"/g, '&quot;')}`"] == .string)
        #expect(regex[1]["let"] == .keyword)
        #expect(regex[4]["let"] == .keyword)
        #expect(regex[4]["2"] == .number)
    }

    @Test func yamlBlockScalarsStayStrings() {
        let result = lines("""
        steps:
          - run: |
              # not a comment
              enabled: true
          - name: next # real comment
            with:
              body: >-
                yes: no

                more text
            done: false
        """, .yaml)
        #expect(result[1]["run"] == .property)
        #expect(result[2]["# not a comment"] == .string)
        #expect(result[3]["enabled: true"] == .string)
        #expect(result[4]["name"] == .property)
        #expect(result[4]["# real comment"] == .comment)
        #expect(result[6]["body"] == .property)
        #expect(result[7]["yes: no"] == .string)
        #expect(result[8].isEmpty)
        #expect(result[9]["more text"] == .string)
        #expect(result[10]["done"] == .property)
        #expect(result[10]["false"] == .literal)
        // A `|` inside a value, or followed by more text, is not a block scalar header.
        #expect(lines("cmd: a | b\n  x: true", .yaml)[1]["true"] == .literal)
        #expect(lines("cmd: | b\n  x: true", .yaml)[1]["true"] == .literal)
        let item = lines("- |\n  true\nk: v", .yaml)
        #expect(item[1]["true"] == .string)
        #expect(item[2]["k"] == .property)
        #expect(lines("k: !!str |2 # c\n   x: y", .yaml)[1]["x: y"] == .string)
        // The first line sets the content indentation; a comment left of it ends the scalar.
        let dedented = lines("key: |\n  line one\n # less indented\nother: 1", .yaml)
        #expect(dedented[1]["line one"] == .string)
        #expect(dedented[2]["# less indented"] == .comment)
        #expect(dedented[3]["other"] == .property)
    }

    @Test func yamlQuotedKeysWithEscapedQuotes() {
        let s = spans(#""foo\"bar": 1"#, .yaml)
        #expect(s[#""foo\"bar""#] == .property)
        #expect(s["1"] == .number)
        #expect(spans("'it''s': x", .yaml)["'it''s'"] == .property)
    }

    @Test func shellCommentsAfterSeparators() {
        let result = lines("""
        echo foo;# don't
        echo bar&& true|# x
        if true
        """, .shell)
        #expect(result[0]["# don't"] == .comment)
        #expect(result[1]["# x"] == .comment)
        #expect(result[2]["if"] == .keyword)
        #expect(spans("echo a#b", .shell)["#b"] == nil)
        #expect(spans("echo $(echo a)#b", .shell)["#b"] == nil)
        #expect(spans("ls (#i)*.txt", .shell).isEmpty)
    }

    @Test func markdownInlineCodeAndLinkEdgeCases() {
        let code = spans("`a `` b` then `c`", .markdown)
        #expect(code["`a `` b`"] == .string)
        #expect(code["`c`"] == .string)
        #expect(spans("``a ` b`` x", .markdown)["``a ` b``"] == .string)
        let link = spans("[Wiki](https://en.wikipedia.org/wiki/Diff_(software)) end", .markdown)
        #expect(link["(https://en.wikipedia.org/wiki/Diff_(software))"] == .property)
        #expect(spans("[a](b (c)", .markdown).isEmpty)   // unbalanced: not a link
    }

    @Test func jsxTextIsNotARegex() {
        #expect(spans("const e = <div>/path/to/file</div>", .javaScript) == ["const": .keyword])
        #expect(spans("f(x => /a/.test(x))", .javaScript)["/a/"] == .string)
    }

    // MARK: - Coordinates, limits, and robustness

    @Test func offsetsAreCharacterOffsets() {
        // Emoji and combining marks are one Character each, matching DiffRow highlight offsets.
        let line = #"let 👩‍👩‍👧 = "é" // ok"#
        let tokens = SyntaxHighlighter.tokenize(lines: [line], language: .swift)[0]
        let chars = Array(line)
        let string = tokens.first { $0.kind == .string }
        #expect(string.map { String(chars[$0.range]) } == #""é""#)
        #expect(tokens.allSatisfy { $0.range.upperBound <= chars.count })
    }

    @Test func tokensAreSortedAndDisjoint() {
        let text = """
        import Foundation
        /// Doc
        struct A<T: Hashable>: Sendable { let x = [1, 2.0, -3]; var s = "\\(x)" }
        """
        for line in SyntaxHighlighter.tokenize(text: text, language: .swift) {
            for (a, b) in zip(line, line.dropFirst()) {
                #expect(a.range.upperBound <= b.range.lowerBound)
            }
            #expect(line.allSatisfy { !$0.range.isEmpty })
        }
    }

    @Test func lineSplittingMatchesTheDiff() {
        let text = "a = 1\r\nb = 'x'\rc = None\n"
        let tokens = SyntaxHighlighter.tokenize(text: text, language: .python)
        #expect(tokens.count == LineDiff.split(text).count)
        let mapped = SyntaxLines(left: tokens, right: [])
        #expect(mapped.left(3).map(\.kind) == [.literal])
        #expect(mapped.left(0).isEmpty)
        #expect(mapped.left(4).isEmpty)
        #expect(mapped.right(1).isEmpty)
        #expect(mapped.left(nil).isEmpty)
    }

    @Test func overlongLinesStayPlainAndKeepState() {
        let long = String(repeating: "x", count: SyntaxHighlighter.maxLineLength + 1)
        let result = SyntaxHighlighter.tokenize(lines: ["/* open", long, "*/ let a"], language: .swift)
        #expect(result[1].isEmpty)
        #expect(result[2].map(\.kind) == [.comment, .keyword])
    }

    @Test func oversizedTextIsNotHighlighted() {
        let huge = String(repeating: "let x = 1\n", count: SyntaxHighlighter.maxTextLength / 10 + 1)
        #expect(SyntaxHighlighter.tokenize(text: huge, language: .swift).isEmpty)
    }

    @Test func everyLanguageSurvivesHostileInput() {
        let hostile = [
            "", "\"", "'", "`", "\\", "/*", "*/", "#", "$", "${", "@", "<!--", "]((", "```",
            "\"\"\"", "'''", "0x", "1e", ".5", "- ", ": :", "\u{301}", "a\\", "\"\\",
            "#\"", "##\"\"\"", "\\(", "\"\\(", "`${", "`${`", "k: |", "- |", "a;#'",
        ]
        for language in SyntaxLanguage.allCases {
            let result = SyntaxHighlighter.tokenize(lines: hostile, language: language)
            #expect(result.count == hostile.count)
            // Deeply nested interpolations stay within the line length limit and don't recurse
            // without bound.
            for opener in ["\"\\(", "`${", "#\"\\#("] {
                let deep = String(repeating: opener, count: SyntaxHighlighter.maxLineLength / 4)
                #expect(SyntaxHighlighter.tokenize(lines: [deep, "x"], language: language).count == 2)
            }
            for (line, tokens) in zip(hostile, result) {
                #expect(tokens.allSatisfy { $0.range.lowerBound >= 0 && $0.range.upperBound <= line.count })
            }
        }
    }
}
