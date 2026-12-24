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
        #expect(SyntaxLanguage(fileName: ".gitignore") == nil)
    }

    @Test(arguments: [
        ("src/main.rs", SyntaxLanguage.rust), ("cmd/main.go", .go), ("App.java", .java),
        ("Main.kt", .kotlin), ("build.gradle.kts", .kotlin), ("user.rb", .ruby), ("Gemfile", .ruby),
        ("ios/Podfile", .ruby), ("schema.SQL", .sql), ("index.html", .html), ("icon.svg", .xml),
        ("Info.plist", .xml), ("site.css", .css), ("site.scss", .scss), ("Cargo.toml", .toml),
        ("Cargo.lock", .toml), ("Dockerfile", .dockerfile), ("Dockerfile.dev", .dockerfile),
        ("api.dockerfile", .dockerfile), ("Makefile", .makefile), ("rules.mk", .makefile),
        ("fix.patch", .diff), ("a.diff", .diff),
    ])
    func detectsAddedLanguages(name: String, language: SyntaxLanguage) {
        #expect(SyntaxLanguage(fileName: name) == language)
    }

    @Test func nameSuffixesDontOverrideExtensions() {
        #expect(SyntaxLanguage(fileName: "Dockerfile.md") == .markdown)
        #expect(SyntaxLanguage(fileName: "Makefile.am") == .makefile)
        #expect(SyntaxLanguage(fileName: "Gemfile.lock") == nil)
        #expect(SyntaxLanguage(fileName: "Makefile.PL") == nil)   // Perl
        #expect(SyntaxLanguage(fileName: "Dockerfile.dockerignore") == nil)
        #expect(SyntaxLanguage(fileName: "dockerfiles") == nil)
    }

    @Test(arguments: [
        ("#!/bin/bash", SyntaxLanguage.shell), ("#! /bin/sh -e", .shell),
        ("#!/usr/bin/env python3", .python), ("#!/usr/bin/python3.12", .python),
        ("#!/usr/bin/env -S node --no-warnings", .javaScript), ("#!/usr/bin/env -Sruby -w", .ruby),
        ("#!/usr/bin/env -i PATH=/bin zsh", .shell), ("#!/usr/bin/env -u HOME bash", .shell),
        ("#!/usr/bin/swift", .swift), ("#!/usr/bin/make -f", .makefile),
    ])
    func detectsShebangs(line: String, language: SyntaxLanguage) {
        #expect(SyntaxLanguage(shebangOf: line) == language)
        #expect(SyntaxLanguage(shebangOf: line + "\r\necho hi") == language)
    }

    @Test(arguments: [
        "", "#!", "#!\n/bin/bash", "#!/usr/bin/env", "#!/usr/bin/env -S", "#!/usr/bin/env -u",
        "#!/usr/bin/perl", "#!/usr/bin/", "# !/bin/sh", "\n#!/bin/sh", "#![allow(dead_code)]", "echo",
    ])
    func otherFirstLinesNameNoLanguage(text: String) {
        #expect(SyntaxLanguage(shebangOf: text) == nil)
    }

    @Test func sidesPreferTheirOwnNameThenTheirShebang() {
        let bash = "#!/bin/bash\n"
        let both = SyntaxLanguage.forSides(left: (nil, bash), right: (.python, bash))
        #expect(both?.left == .shell)
        #expect(both?.right == .python)
        // An absent or unrecognized side borrows the other's.
        let added = SyntaxLanguage.forSides(left: (nil, nil), right: (nil, bash))
        #expect(added?.left == .shell)
        #expect(added?.right == .shell)
        #expect(SyntaxLanguage.forSides(left: (nil, "hi"), right: (nil, nil)) == nil)
    }

    @Test func onlyFilesAreCheckedForAShebang() {
        let url = URL(fileURLWithPath: "/tmp/tool")
        let bash = "#!/bin/bash"
        let empty = ComparisonSource.empty(name: "x")
        let file = ComparisonSource.syntaxLanguages(.file(url), text: bash, empty, text: "")
        #expect(file?.left == .shell)
        #expect(file?.right == .shell)
        #expect(ComparisonSource.syntaxLanguages(.symlink(url), text: bash, empty, text: bash) == nil)
        let named = URL(fileURLWithPath: "/tmp/tool.py")
        let both = ComparisonSource.syntaxLanguages(.file(named), text: bash, .file(url), text: "x")
        #expect(both?.left == .python)
        #expect(both?.right == .python)
    }

    @Test func shebangLineIsAComment() {
        // Its slashes would otherwise read as a regex.
        let node = lines("#!/usr/bin/env node\nlet a", .javaScript)
        #expect(node[0] == ["#!/usr/bin/env node": .comment])
        #expect(node[1]["let"] == .keyword)
        #expect(lines("#![allow(x)]", .rust)[0]["#![allow"] == .attribute)
        #expect(lines("let a\n#!/bin/x", .swift)[1]["#!/bin/x"] == nil)   // only on line 1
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
        #expect(result[3].isEmpty)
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

    // MARK: - Rust, Go, Java, Kotlin

    @Test func rustQuotesAndAttributes() {
        let s = spans(#"fn f<'a>(x: &'a str) -> Option<char> { Some('"') } // 'c"#, .rust)
        #expect(s["fn"] == .keyword)
        #expect(s["'a"] == .attribute)
        #expect(s["str"] == .type)
        #expect(s["Option"] == .type)
        #expect(s[#"'"'"#] == .string)
        #expect(s["// 'c"] == .comment)
        let chars = spans(#"['\'', '\\', '\u{1F600}', 'é', '/'] 'outer: loop"#, .rust)
        #expect(chars[#"'\''"#] == .string)
        #expect(chars[#"'\\'"#] == .string)
        #expect(chars[#"'\u{1F600}'"#] == .string)
        #expect(chars["'é'"] == .string)
        #expect(chars["'outer"] == .attribute)
        #expect(chars["loop"] == .keyword)
        let attribute = spans(#"#[serde(rename = "id")] pub r#type: u8,"#, .rust)
        #expect(attribute["#[serde"] == .attribute)
        #expect(attribute[#""id""#] == .string)
        #expect(attribute["pub"] == .keyword)
        #expect(attribute["type"] == nil)
        #expect(attribute["u8"] == .type)
    }

    @Test func rustStringsAndNestedComments() {
        let result = lines(##"""
        let a = r#"C:\"x" // no"# + br"\";
        let b = "one
        let two"; let c = 1_000u32;
        /* a /* b */ c */ let d = 0..5;
        """##, .rust)
        #expect(result[0][##"r#"C:\"x" // no"#"##] == .string)
        #expect(result[0][#"br"\""#] == .string)
        #expect(result[1][#""one"#] == .string)
        #expect(result[2][#"let two""#] == .string)
        #expect(result[2]["1_000u32"] == .number)
        #expect(result[3]["/* a /* b */ c */"] == .comment)
        #expect(result[3]["let"] == .keyword)
        #expect(result[3]["5"] == .number)
    }

    @Test func goLines() {
        let result = lines(#"""
        func (s *Server) Run(ctx context.Context) error { return nil } // go
        var q = `raw \
        func` + "a\"b" + string('"')
        case 0x1F: x := iota
        """#, .go)
        #expect(result[0]["func"] == .keyword)
        #expect(result[0]["error"] == .type)
        #expect(result[0]["nil"] == .literal)
        #expect(result[0]["Server"] == nil)
        #expect(result[0]["// go"] == .comment)
        #expect(result[1][#"`raw \"#] == .string)
        #expect(result[2]["func`"] == .string)
        #expect(result[2][#""a\"b""#] == .string)
        #expect(result[2][#"'"'"#] == .string)
        #expect(result[3]["0x1F"] == .number)
        #expect(result[3]["iota"] == .literal)
    }

    @Test func javaLines() {
        let result = lines(#"""
        @Override public String name() { return null; }
        String s = """
          class "x"
          """; char c = '"'; int n = 10L;
        """#, .java)
        #expect(result[0]["@Override"] == .attribute)
        #expect(result[0]["public"] == .keyword)
        #expect(result[0]["String"] == .type)
        #expect(result[0]["null"] == .literal)
        #expect(result[2][#"  class "x""#] == .string)
        #expect(result[3][#"'"'"#] == .string)
        #expect(result[3]["int"] == .type)
        #expect(result[3]["10L"] == .number)
    }

    @Test func kotlinLines() {
        let result = lines(#"""
        @Test fun `it's a "name"`() = assertEquals("a ${m["k"]} b", x) // ok
        val r = """say "hi""""; val y = 1
        val m = """
          fun \"""
        return y
        """#, .kotlin)
        #expect(result[0]["@Test"] == .attribute)
        #expect(result[0]["fun"] == .keyword)
        #expect(result[0][#""a ${m["k"]} b""#] == .string)
        #expect(result[0]["// ok"] == .comment)
        #expect(result[0].count == 4)   // nothing inside the backticked name
        #expect(result[1][#""""say "hi"""""#] == .string)
        #expect(result[1]["1"] == .number)
        #expect(result[3][#"  fun \""""#] == .string)   // backslashes are literal in raw strings
        #expect(result[4]["return"] == .keyword)
    }

    // MARK: - Ruby

    @Test func rubySymbolsVariablesAndKeys() {
        let s = spans(#"validates :name, if: :ok?, on: "a#{b["c"]}" unless @x || @@y == $z # end"#, .ruby)
        #expect(s[":name"] == .literal)
        #expect(s["if"] == .property)
        #expect(s[":ok?"] == .literal)
        #expect(s[#""a#{b["c"]}""#] == .string)
        #expect(s["unless"] == .keyword)
        #expect(s["@x"] == .property)
        #expect(s["@@y"] == .property)
        #expect(s["$z"] == .property)
        #expect(s["# end"] == .comment)
        let scope = spans("class Foo::Bar < x.class", .ruby)
        #expect(scope["Foo"] == .type)
        #expect(scope["Bar"] == .type)
        #expect(spans("y = x.class", .ruby).isEmpty)
        #expect(spans("a ? nil : true", .ruby) == ["nil": .literal, "true": .literal])
    }

    @Test func rubyRegexesAndPercentLiterals() {
        let s = spans(#"x.split /"/ if y =~ /[/#]'/i"#, .ruby)
        #expect(s[#"/"/"#] == .string)
        #expect(s["/[/#]'/i"] == .string)
        #expect(s["if"] == .keyword)
        #expect(spans("a / b / c", .ruby).isEmpty)
        #expect(spans("(a) /b/ 2", .ruby) == ["2": .number])
        let percent = spans("a = %w[if (x) [y]] + %q(it's) + %r{/}; b % 2", .ruby)
        #expect(percent["%w[if (x) [y]]"] == .string)
        #expect(percent["%q(it's)"] == .string)
        #expect(percent["%r{/}"] == .string)
        #expect(percent["2"] == .number)
        #expect(spans("10 %(3)", .ruby)["%(3)"] == nil)
    }

    @Test func rubyHeredocsAndBlockComments() {
        let result = lines("""
        x = <<~SQL.squish
          SELECT 'it
          SQL
        list << item; class << self
        y = [<<-A, <<'B']
        end
        A
        B
        =begin
        def no
        =end
        end
        """, .ruby)
        #expect(result[0]["<<~SQL"] == .attribute)
        #expect(result[1]["  SELECT 'it"] == .string)
        #expect(result[2]["  SQL"] == .string)
        #expect(result[3] == ["class": .keyword, "self": .keyword])
        #expect(result[4]["<<-A"] == .attribute)
        #expect(result[5]["end"] == .string)
        #expect(result[6]["A"] == .string)
        #expect(result[7]["B"] == .string)
        #expect(result[9]["def no"] == .comment)
        #expect(result[10]["=end"] == .comment)
        #expect(result[11]["end"] == .keyword)
        #expect(lines("a = 1<<N\nend", .ruby)[1]["end"] == .keyword)
    }

    // MARK: - SQL, TOML

    @Test func sqlIgnoresCase() {
        let s = spans("Select id, 'it''s' FROM `order` where n > 1.5 AND x IS null -- 'c", .sql)
        #expect(s["Select"] == .keyword)
        #expect(s["FROM"] == .keyword)
        #expect(s["'it''s'"] == .string)
        #expect(s["order"] == nil)
        #expect(s["1.5"] == .number)
        #expect(s["null"] == .literal)
        #expect(s["-- 'c"] == .comment)
        #expect(spans("created_at TIMESTAMP, u.order", .sql) == ["TIMESTAMP": .type])
        // A backslash doesn't escape in standard SQL, so the string can't run on.
        #expect(lines("SELECT 'C:\\'\nFROM t", .sql)[1]["FROM"] == .keyword)
        #expect(lines("/* a\nselect */ select", .sql)[1]["select"] == .keyword)
    }

    @Test func tomlKeysHeadersAndValues() {
        let result = lines(#"""
        [target.'cfg(unix)'.dependencies] # t
        serde = { version = "1", default-features = false }
        a."b = c".d=1979-05-27T07:32:00-08:00
        [[bin]]
        path = 'C:\' # x = 1
        nested = [
          [1, 2],
        ]
        text = """
        key = "x"
        """"
        n = -1.5e3
        """#, .toml)
        #expect(result[0]["[target.'cfg(unix)'.dependencies]"] == .heading)
        #expect(result[0]["# t"] == .comment)
        #expect(result[1]["serde"] == .property)
        #expect(result[1]["version"] == .property)
        #expect(result[1]["default-features"] == .property)
        #expect(result[1][#""1""#] == .string)
        #expect(result[1]["false"] == .literal)
        #expect(result[2][#"a."b = c".d"#] == .property)
        #expect(result[2]["1979-05-27T07:32:00-08:00"] == .number)
        #expect(result[3]["[[bin]]"] == .heading)
        #expect(result[4][#"'C:\'"#] == .string)
        #expect(result[4]["# x = 1"] == .comment)
        #expect(result[6] == ["1": .number, "2": .number])
        #expect(result[9][#"key = "x""#] == .string)
        #expect(result[11]["n"] == .property)
        #expect(result[11]["1.5e3"] == .number)
    }

    // MARK: - Code inside Markdown and HTML

    @Test(arguments: [
        ("swift", SyntaxLanguage.swift), (" js {1,3}", .javaScript), ("TypeScript", .typeScript),
        ("rust,ignore", .rust), ("{.python .numberLines}", .python), ("ts:src/a.ts", .typeScript),
        ("c++", .cFamily), ("objective-c", .cFamily), ("postgresql", .sql), ("diff", .diff), ("sh", .shell),
    ])
    func fenceInfoNamesALanguage(info: String, language: SyntaxLanguage) {
        #expect(SyntaxLanguage(fenceInfo: Array(info)[...]) == language)
    }

    @Test(arguments: ["", "text", "console", "{r}", "mermaid", "{1,3}", "title=swift"])
    func otherFenceInfoNamesNoLanguage(info: String) {
        #expect(SyntaxLanguage(fenceInfo: Array(info)[...]) == nil)
    }

    @Test func markdownFencesColorTheirLanguage() {
        let result = lines("""
        ```swift title="A"
        /* open
        */ let a = 1

        /* never closed
        ```
        # Title
        ```
        let b = 2
        ```
          ~~~yaml
          key: |
            text
          next: 1
          ~~~
        # End
        """, .markdown)
        #expect(result[0].values.allSatisfy { $0 == .string })
        #expect(result[1]["/* open"] == .comment)
        #expect(result[2] == ["*/": .comment, "let": .keyword, "1": .number])
        #expect(result[4]["/* never closed"] == .comment)
        #expect(result[5] == ["```": .string])           // the fence ends what the code left open
        #expect(result[6]["# Title"] == .heading)
        #expect(result[8] == ["let b = 2": .string])     // no language: one color, as before
        #expect(result[11]["key"] == .property)
        #expect(result[12] == ["text": .string])
        #expect(result[13] == ["next": .property, "1": .number])
        #expect(result[15]["# End"] == .heading)
    }

    @Test func fencesInsideAMarkdownFenceStayOneColor() {
        let result = lines("""
        ````md
        # Example
        ```swift
        let a = 1
        ```
        ````
        ```html
        <script>
        let a = 1
        </script>
        ```
        """, .markdown)
        #expect(result[1]["# Example"] == .heading)
        #expect(result[3] == ["let a = 1": .string])
        #expect(result[8] == ["let": .keyword, "1": .number])
        // Alternating fences would otherwise nest once per line.
        let nesting = (0..<20_000).map { $0.isMultiple(of: 2) ? "```md" : "~~~md" }
        #expect(SyntaxHighlighter.tokenize(lines: nesting, language: .markdown).count == nesting.count)
    }

    @Test func htmlScriptsAndStylesAreColored() {
        let result = lines("""
        <script>let a = `x</script><b>let</b><style>a { color: #fff }</style>
        <script lang="ts" type="module">
        /* one
        two */ const b: string = `x
        ${1}`
        </script>
        <STYLE media=print>
        a { color: red; /* note
        */ }
        </STYLE>
        """, .html)
        #expect(result[0]["let"] == .keyword)
        #expect(result[0]["`x"] == .string)
        #expect(result[0]["b"] == .keyword)
        #expect(result[0]["color"] == .property)
        #expect(result[0]["#fff"] == .number)
        #expect(result[2]["/* one"] == .comment)
        #expect(result[3]["two */"] == .comment)
        #expect(result[3]["string"] == .type)            // TypeScript only
        #expect(result[4]["${1}`"] == .string)
        #expect(result[5]["script"] == .keyword)
        #expect(result[7]["color"] == .property)
        #expect(result[8]["*/"] == .comment)
        #expect(result[9]["STYLE"] == .keyword)
    }

    @Test(arguments: [
        ("", SyntaxTokenKind.keyword as SyntaxTokenKind?), (" type=module", .keyword), (" type=''", .keyword),
        (" type='text/javascript; charset=utf-8'", .keyword), (" type=\n 'text/babel'", .keyword),
        (" type='text/template'", nil), (" type=\n'x-shader/x-vertex'", nil), (" type='application/ld+json'", nil),
        (" data-type='text/template'", .keyword), (" lang=en", .keyword),
    ])
    func scriptTypeSaysWhatItHolds(attributes: String, kind: SyntaxTokenKind?) {
        let result = lines("<script\(attributes)>\nif true\n</script><p>", .html)
        #expect(result[result.count - 2]["if"] == kind)
        #expect(result.last?["p"] == .keyword)
    }

    @Test func jsonScriptsHaveKeys() {
        #expect(lines("<script type=importmap>\n{\"a\": 1}\n</script>", .html)[1]["\"a\""] == .property)
    }

    @Test func overlongLinesKeepEmbeddedState() {
        let long = String(repeating: "a", count: SyntaxHighlighter.maxLineLength + 1)
        // The script ended on the long line, inside the fence.
        let fenced = lines("```html\n<script>\n\(long)</script>\n<p>\n```\n# T", .markdown)
        #expect(fenced[3]["p"] == .keyword)
        #expect(fenced[5]["# T"] == .heading)
        #expect(lines("<script>/*\n\(long)\n*/ let a\n", .html)[2] == ["*/": .comment, "let": .keyword])
    }

    // MARK: - Diffs

    @Test func diffHeadersAndHunks() {
        let result = lines("""
        diff --git a/q.sql b/q.sql
        index 1..2 100644
        --- a/q.sql
        +++ b/q.sql
        @@ -1,3 +1,3 @@ CREATE
         keep
        --- old comment
        +++ new
        -x

        +y
        \\ No newline at end of file
        --- a/other
        """, .diff)
        #expect(result[0].values.first == .heading)
        #expect(result[1].values.first == .comment)
        #expect(result[2]["--- a/q.sql"] == .heading)
        #expect(result[3]["+++ b/q.sql"] == .heading)
        #expect(result[4] == ["@@ -1,3 +1,3 @@": .attribute])
        #expect(result[5].isEmpty)
        #expect(result[6]["--- old comment"] == .literal)   // a removed line, not a header
        #expect(result[7]["+++ new"] == .string)
        #expect(result[8]["-x"] == .literal)
        #expect(result[10]["+y"] == .string)
        #expect(result[11].values.first == .comment)
        #expect(result[12]["--- a/other"] == .heading)
    }

    @Test func diffHunksWithWrongCountsEndAtTheNextFile() {
        let result = lines("@@ -1,9 +1,9 @@\n-a\ndiff --git a/x b/x\n--- a/x\n@@ -1 +1 @@\n-b\n+c\n--- a/y", .diff)
        #expect(result[2]["diff --git a/x b/x"] == .heading)
        #expect(result[3]["--- a/x"] == .heading)
        #expect(result[5]["-b"] == .literal)
        #expect(result[7]["--- a/y"] == .heading)
        // A line too long to color still counts.
        let long = String(repeating: "a", count: SyntaxHighlighter.maxLineLength)
        #expect(lines("@@ -1 +0,0 @@\n-\(long)\n--- a/y", .diff)[2]["--- a/y"] == .heading)
        // Not a hunk header.
        #expect(lines("@@ -1,99999999999999999999 +1 @@", .diff)[0].isEmpty)
        #expect(lines("@@ home @@", .diff)[0].isEmpty)
    }

    @Test func diffMergesMessagesAndBareChanges() {
        let merge = lines("@@@ -1,2 -1,2 +1,3 @@@ f\n  same\n +ours\n- gone\n++both\ndiff --cc a", .diff)
        #expect(merge[0] == ["@@@ -1,2 -1,2 +1,3 @@@": .attribute])
        #expect(merge[1].isEmpty)
        #expect(merge[2][" +ours"] == .string)
        #expect(merge[3]["- gone"] == .literal)
        #expect(merge[4]["++both"] == .string)
        #expect(merge[5]["diff --cc a"] == .heading)

        let sha = String(repeating: "a1", count: 20)
        let mail = lines("From \(sha) Mon Sep 17 00:00:00 2001\nSubject: x\n\n- item\n---\n a | 2 +-\n\ndiff --git a/a b/a\n@@ -1 +1 @@\n-b\n+c\n-- \n2.50.0", .diff)
        #expect(mail[3].isEmpty)   // a bullet in the message
        #expect(mail[4]["---"] == .comment)
        #expect(mail[9]["-b"] == .literal)
        #expect(mail[11]["-- "] == .comment)
        // Dash rules, prose, and notes after `---` don't end the message; a file header does.
        for start in ["From \(sha) Mon", "From mboxrd@z Thu", "# HG changeset patch", "Description: x"] {
            let notes = lines("\(start)\n---------\ndiff depending on\n- item\n---\n- v2\n> said\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-b\n+c", .diff)
            #expect(notes[1...3].allSatisfy { $0.isEmpty }, "\(start)")
            #expect(notes[4]["---"] == .comment)
            #expect(notes[5...6].allSatisfy { $0.isEmpty }, "\(start)")
            #expect(notes[7]["--- a/x"] == .heading)
            #expect(notes[10]["-b"] == .literal)
        }
        // So does a hunk with no file header, and a fence has context lines, not messages.
        let headerless = lines("From: a@b\nSubject: x\n\n@@ -1 +1 @@\n-b\n+c", .diff)
        #expect(headerless[3]["@@ -1 +1 @@"] == .attribute)
        #expect(headerless[4]["-b"] == .literal)
        let fence = lines("```diff\nDescription: My stack\n- a\n+ b\n```", .markdown)
        #expect(fence[1...3] == [[:], ["- a": .literal], ["+ b": .string]])
        #expect(lines("diff a/x b/x\n1c1\n< b", .diff)[0]["diff a/x b/x"] == .heading)
        // Only a line of nothing but dashes is a separator.
        let bare = lines("--    old\n  -- context\n -- \n-- ", .diff)
        #expect(bare[0]["--    old"] == .literal)
        #expect(bare[1].isEmpty)
        #expect(bare[2].isEmpty)
        #expect(bare[3]["-- "] == .comment)
        // README snippets often have no headers at all.
        #expect(lines("```diff\n- a\n+ b\n```", .markdown)[1...2] == [["- a": .literal], ["+ b": .string]])
    }

    // MARK: - HTML and XML

    @Test func htmlTagsAttributesAndText() {
        let s = spans(#"<!DOCTYPE html><a href="x>y" id=z @click='go' disabled>don't &amp; a < b & c</a>"#, .html)
        #expect(s["DOCTYPE"] == .attribute)
        #expect(s["a"] == .keyword)
        #expect(s["href"] == .attribute)
        #expect(s[#""x>y""#] == .string)
        #expect(s["z"] == .string)
        #expect(s["@click"] == .attribute)
        #expect(s["disabled"] == .attribute)
        #expect(s["&amp;"] == .literal)
        #expect(s["b"] == nil)
        // An apostrophe in text opens nothing.
        #expect(spans("<p>don't</p>", .html) == ["p": .keyword])
    }

    @Test func htmlStateSpansLines() {
        let result = lines("""
        <!-- a
        <b> --> <img
          alt="one
          two" src=x>
        <script type="module">
        if (a < b) { "</p>" }
        </script><p>
        <br
        <i>
        """, .html)
        #expect(result[1]["<b> -->"] == .comment)
        #expect(result[1]["img"] == .keyword)
        #expect(result[2]["alt"] == .attribute)
        #expect(result[2]["\"one"] == .string)
        #expect(result[3]["  two\""] == .string)
        #expect(result[3]["src"] == .attribute)
        #expect(result[5] == ["if": .keyword, "\"</p>\"": .string])
        #expect(result[6]["script"] == .keyword)
        #expect(result[6]["p"] == .keyword)
        #expect(result[8]["i"] == .keyword)   // an unclosed tag doesn't swallow the next
        #expect(lines("<script src='a'/>\n<p>", .html)[1]["p"] == .keyword)
        // Here the slash belongs to the value, so the script is still open.
        #expect(lines("<script src=/x/>\n<p>", .html)[1].isEmpty)
        // An end tag counts even on a line too long to color.
        let minified = String(repeating: "a", count: SyntaxHighlighter.maxLineLength) + "</STYLE>"
        #expect(lines("<style>\n\(minified)\n<p>", .html)[2]["p"] == .keyword)
        for closed in ["<script>1</script>", "<style-guide>", "<style>b{}</style><script>a<b</script>"] {
            #expect(lines("<style>\n\(minified)\(closed)\n<p>", .html)[2]["p"] == .keyword, "\(closed)")
        }
        #expect(lines("<style>\n\(minified)<script>\"<style>\"\n<p>\n</script><p>", .html)[3]["p"] == .keyword)
        #expect(lines("<style>\n\(minified)<script>\n<p>\n</script><p>", .html)[2].isEmpty)
        #expect(lines("<style>\n\(minified)<script>\n<p>\n</script><p>", .html)[3]["p"] == .keyword)
    }

    @Test func xmlDeclarationsAndCdata() {
        let result = lines("""
        <?xml version="1.0"?>
        <!DOCTYPE note [
        <!ENTITY w "x">
        ]>
        <style name="App"><item name="a:b">1</item>
        <![CDATA[ <no>
        </no> ]]></style>
        """, .xml)
        #expect(result[0] == ["xml": .attribute, "version": .attribute, "\"1.0\"": .string])
        #expect(result[2]["ENTITY"] == .attribute)
        #expect(result[2]["\"x\""] == .string)
        #expect(result[3].isEmpty)
        #expect(result[4]["item"] == .keyword)   // <style> isn't raw text outside HTML
        #expect(result[5]["<![CDATA["] == .attribute)
        #expect(result[5][" <no>"] == .string)
        #expect(result[6]["</no> ]]>"] == .string)
        #expect(result[6]["style"] == .keyword)
    }

    // MARK: - CSS

    @Test func cssSelectorsPropertiesAndColors() {
        let result = lines("""
        #add a:hover, a:not(.b):focus { color:#fff; margin: -1px 50% !important }
        a:hover,
        transition: color .3s; /* c
        d */ background: url(http://x.y/a;b) #12345678;
        @media (min-width: 600px) and (max-width:9em) {
        --gap: var(--big, 2px); content: "a;}b"; top: 0;
        @page :first { }
        """, .css)
        #expect(result[0] == ["color": .property, "#fff": .number, "margin": .property,
                              "1px": .number, "50%": .number, "!important": .keyword])
        #expect(result[1].isEmpty)
        #expect(result[2]["transition"] == .property)
        #expect(result[2][".3s"] == .number)
        #expect(result[2]["/* c"] == .comment)
        #expect(result[3]["d */"] == .comment)
        #expect(result[3]["background"] == .property)
        #expect(result[3]["http://x.y/a;b"] == .string)
        #expect(result[3]["#12345678"] == .number)
        #expect(result[4]["@media"] == .keyword)
        #expect(result[4]["min-width"] == .property)
        #expect(result[4]["max-width"] == .property)
        #expect(result[4]["600px"] == .number)
        #expect(result[5]["--gap"] == .property)
        #expect(result[5]["--big"] == .property)
        #expect(result[5][#""a;}b""#] == .string)
        #expect(result[5]["top"] == .property)
        #expect(result[6] == ["@page": .keyword])
        #expect(spans(":is(a:hover, #abc) { }", .css).isEmpty)
        #expect(spans(":global(#fade) { }", .css).isEmpty)
        #expect(spans("@supports (color:rgb(#abc)) {", .css)["#abc"] == .number)
        #expect(spans(":not(:is(b), #abc) { color: rgb(#abc) }", .css) == ["color": .property, "#abc": .number])
    }

    @Test func scssCommentsVariablesAndNesting() {
        let result = lines("""
        $accent : #abc; // don't
        &:hover { color: $accent; @include box($w: 2px); }
        width: #{$a}px #fff; height: 1px;
        @brand: #fff;
        """, .scss)
        #expect(result[0] == ["$accent": .property, "#abc": .number, "// don't": .comment])
        #expect(result[1]["color"] == .property)
        #expect(result[1]["$accent"] == .property)
        #expect(result[1]["@include"] == .keyword)
        #expect(result[1]["$w"] == .property)
        #expect(result[2]["width"] == .property)
        #expect(result[2]["$a"] == .property)
        #expect(result[2]["#fff"] == .number)
        #expect(result[2]["height"] == .property)
        #expect(result[3]["@brand"] == .property)
        // `//` isn't a comment in plain CSS.
        #expect(spans("a // b", .css).isEmpty)
    }

    // MARK: - Dockerfile, Makefile

    @Test func dockerfileInstructions() {
        let result = lines("""
        FROM --platform=$ARCH node:20 as build # b
        ONBUILD COPY --from=build /a ${DIR}
        RUN echo "x" && \\
            add RUN
        RUN <<EOF
        FROM don't
        EOF
        ENV USER me
        """, .dockerfile)
        #expect(result[0]["FROM"] == .keyword)
        #expect(result[0]["$ARCH"] == .property)
        #expect(result[0]["as"] == .keyword)
        #expect(result[0]["# b"] == .comment)
        #expect(result[1]["ONBUILD"] == .keyword)
        #expect(result[1]["COPY"] == .keyword)
        #expect(result[1]["${DIR}"] == .property)
        #expect(result[2][#""x""#] == .string)
        #expect(result[3].isEmpty)
        #expect(result[4]["<<EOF"] == .attribute)
        #expect(result[5]["FROM don't"] == .string)
        #expect(result[7] == ["ENV": .keyword])
        // A shift isn't a here-document.
        #expect(lines("RUN x=$((a<<b))\nRUN y", .dockerfile)[1]["RUN"] == .keyword)
        #expect(lines("RUN echo $((1 << N))\nRUN y", .dockerfile)[1]["RUN"] == .keyword)
        #expect(lines("RUN echo $(( (1+(N)) << S ))\nRUN y", .dockerfile)[1]["RUN"] == .keyword)
        #expect(lines("echo $(( (1+(N)) << S )); cat <<A\nif\nA\nif", .shell).map(\.count) == [2, 1, 1, 1])
        #expect(lines("echo $(( (1+(N)) << S ))\nif", .shell)[1]["if"] == .keyword)
    }

    @Test func makefileRulesVariablesAndRecipes() {
        let result = lines("""
        CFLAGS ?= -O2 $(EXTRA) # opt
        export PATH := a:b
        ifeq "$(OS)" "a=b"
        .PHONY: all
        $(OBJ:.c=.o): %.o
        \t@cc $< -o $@ $$HOME "$(shell uname -s)"
        \tX=1 run
          https://x.y \\
        endif
        """, .makefile)
        #expect(result[0]["CFLAGS"] == .property)
        #expect(result[0]["$(EXTRA)"] == .property)
        #expect(result[0]["# opt"] == .comment)
        #expect(result[1] == ["export": .keyword, "PATH": .property])
        #expect(result[2]["ifeq"] == .keyword)
        #expect(result[2][#""a=b""#] == .string)
        #expect(result[3] == [".PHONY": .property])
        #expect(result[4]["$(OBJ:.c=.o)"] == .property)
        #expect(result[5]["$<"] == .property)
        #expect(result[5]["$@"] == .property)
        #expect(result[5]["$$HOME"] == .property)
        #expect(result[6]["X"] == nil)
        #expect(result[7].isEmpty)
        #expect(result[8]["endif"] == .keyword)
        #expect(spans("else ifeq ($(A),b)", .makefile)["ifeq"] == .keyword)
        #expect(spans("  else echo foo a=b; fi", .makefile) == ["else": .keyword])
        #expect(spans("X = $(shell git log)", .makefile)["$(shell"] == .keyword)
        #expect(spans("\tfor f in $$(ls -a); do", .makefile).isEmpty)   // the shell's, not make's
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

    /// One case per language, so they run in parallel.
    @Test(arguments: SyntaxLanguage.allCases)
    func everyLanguageSurvivesHostileInput(language: SyntaxLanguage) {
        let hostile = [
            "", "\"", "'", "`", "\\", "/*", "*/", "#", "$", "${", "@", "<!--", "]((", "```",
            "\"\"\"", "'''", "0x", "1e", ".5", "- ", ": :", "\u{301}", "a\\", "\"\\",
            "#\"", "##\"\"\"", "\\(", "\"\\(", "`${", "`${`", "k: |", "- |", "a;#'",
            "<", "</", "<a", "<a b='", "<!", "<?", "<![CDATA[", "]]>", "<script>", "&", "&#", "&;",
            "'\\", "'\\'", "'a", "#[", "#![", "r#\"", "\"#", "%w[", "%", ":", "::", "<<~A", "A", "<<-",
            "=begin", "=end", "[", "[[a", "[a]", "a.\"", "= =", "1-", "FROM", "FROM as", "ONBUILD",
            "$(", "$(a", "$$", "${a:", "export", "\t", ":=", "?=", "url(", "#{", "}", "a:", "--", "!",
            "-", "-.", "$ :", "\"\"\"\"", "```swift", "~~~md", "```html", "<script type=", "</script>", "<style>",
            "@@ -1 +1 @@", "@@", "@@ -", "@@@ -1 -1 +1 @@@", "+", "--- ", "From ",
        ]
        func check(_ input: [String]) {
            let result = SyntaxHighlighter.tokenize(lines: input, language: language)
            #expect(result.count == input.count)
            for (line, tokens) in zip(input, result) {
                let inBounds = tokens.allSatisfy {
                    $0.range.lowerBound >= 0 && $0.range.upperBound <= line.count && !$0.range.isEmpty
                }
                #expect(inBounds, "\(language) \(line.prefix(40))")
                let ordered = zip(tokens, tokens.dropFirst()).allSatisfy {
                    $0.range.upperBound <= $1.range.lowerBound
                }
                #expect(ordered, "\(language) \(line.prefix(40))")
            }
        }
        check(hostile)
        // On its own, repeated on one line, and before each other piece: as one document, an
        // early opener (`<!--`) would hide everything after it.
        for piece in hostile {
            check([piece, piece + piece, "x " + piece + " y"])
            for next in hostile { check([piece + next, next]) }
        }
        // Deeply nested interpolations stay within the line length limit and don't recurse
        // without bound.
        for opener in ["\"\\(", "`${", "#\"\\#(", "\"#{", "%w[", "a/ /", "$(a ", "<a ", "a:(", "'\\", "a."] {
            check([String(repeating: opener, count: SyntaxHighlighter.maxLineLength / 4), "x"])
        }
    }
}
