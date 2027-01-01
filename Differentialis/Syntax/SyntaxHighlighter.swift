import Foundation

/// Token categories the highlighter emits. Themes map each one to a foreground color
/// (`SyntaxPalette`); anything not tokenized keeps the normal text color.
enum SyntaxTokenKind: String, CaseIterable, Sendable {
    case keyword
    case type
    case string
    case number
    case comment
    /// Language constants: `true`, `nil`, `None`, `null`, …
    case literal
    /// Attributes, decorators, and preprocessor directives: `@MainActor`, `#if`, `#include`.
    case attribute
    /// Object keys and variables: JSON/YAML/TOML keys, shell `$VAR`, CSS properties, Ruby `@ivar`,
    /// Markdown link targets.
    case property
    /// Markdown headings and TOML table headers.
    case heading
}

/// One highlighted run in a line. `range` is a half-open **Character** offset range into the
/// line — the same coordinates as `DiffRow` intra-line highlights.
struct SyntaxToken: Hashable, Sendable {
    var range: Range<Int>
    var kind: SyntaxTokenKind
}

/// The languages the highlighter knows, picked by file name or a script's `#!` line.
enum SyntaxLanguage: String, CaseIterable, Sendable {
    case swift
    case javaScript
    case typeScript
    case python
    case json
    case yaml
    case markdown
    case shell
    /// C, C++, and Objective-C share one grammar.
    case cFamily
    case rust
    case go
    case java
    case kotlin
    case ruby
    case sql
    case html
    /// XML, SVG, and property lists. Unlike HTML, `<script>` and `<style>` hold ordinary markup.
    case xml
    case css
    /// SCSS and Less: CSS plus `//` comments, which plain CSS doesn't have.
    case scss
    case toml
    case dockerfile
    case makefile
    /// Unified diffs and patches.
    case diff

    /// The language for a file name or path, from its whole name (`Gemfile`, `.zshrc`), its
    /// extension, or a name with a suffix (`Dockerfile.dev`). Nil for anything unrecognized,
    /// which stays plain text unless it starts with a `#!` line (`init(shebangOf:)`).
    init?(fileName: String) {
        let name = (fileName.split(separator: "/").last.map(String.init) ?? fileName).lowercased()
        if let language = Self.byName[name] {
            self = language
            return
        }
        // A leading dot is a hidden file's name, not an extension.
        if let dot = name.lastIndex(of: "."), dot != name.startIndex,
           let language = Self.byExtension[String(name[name.index(after: dot)...])] {
            self = language
        } else if name == "makefile.pl" || name.hasSuffix(".dockerignore") {
            return nil   // A Perl script, and a list of patterns.
        } else if name.hasPrefix("dockerfile.") || name.hasPrefix("containerfile.") {
            self = .dockerfile
        } else if name.hasPrefix("makefile.") {
            self = .makefile
        } else {
            return nil
        }
    }

    /// The language a script's first line names: `#!/bin/bash`, `#!/usr/bin/env -S python3 -u`.
    /// Nil when `text` doesn't start with `#!` or names an interpreter with no grammar here.
    init?(shebangOf text: String) {
        guard text.hasPrefix("#!") else { return nil }
        // Kernels read a few hundred bytes at most; a longer "line" isn't a script's.
        let line = text.dropFirst(2).prefix(512).prefix { !$0.isNewline }
        var words = line.split(whereSeparator: \.isWhitespace)[...]
        func command(_ word: Substring) -> String {
            (word.split(separator: "/").last.map(String.init) ?? "").lowercased()
        }
        guard let first = words.popFirst() else { return nil }
        var name = command(first)
        if name == "env" {
            // Skip env's own options and `NAME=value` assignments. `-u` and `-C` take an argument.
            while let word = words.first, word.hasPrefix("-") || word.contains("=") {
                words.removeFirst()
                if word == "-u" || word == "-C" { words = words.dropFirst() }
                // `-Spython3` runs the option and its command together.
                if word.hasPrefix("-S"), word.count > 2 {
                    words = [word.dropFirst(2)] + words
                }
            }
            guard let word = words.first else { return nil }
            name = command(word)
        }
        // `python3.12`, `ruby2.7`, `bash-5.2` → the bare name.
        while let last = name.last, last.isNumber || last == "." || last == "-" { name.removeLast() }
        guard let language = Self.byInterpreter[name] else { return nil }
        self = language
    }

    /// The languages for the two sides of a comparison. Each side uses its own file name, then
    /// its own `#!` line; a side with neither (absent, renamed) borrows the other's. `text` is nil
    /// for a side whose content shouldn't be inspected.
    static func forSides(left: (named: SyntaxLanguage?, text: String?),
                         right: (named: SyntaxLanguage?, text: String?))
        -> (left: SyntaxLanguage, right: SyntaxLanguage)? {
        let own = [left, right].map { $0.named ?? $0.text.flatMap(SyntaxLanguage.init(shebangOf:)) }
        guard let leftLanguage = own[0] ?? own[1], let rightLanguage = own[1] ?? own[0] else { return nil }
        return (leftLanguage, rightLanguage)
    }

    static let byExtension: [String: SyntaxLanguage] = [
        "swift": .swift,
        "js": .javaScript, "mjs": .javaScript, "cjs": .javaScript, "jsx": .javaScript,
        "ts": .typeScript, "tsx": .typeScript, "mts": .typeScript, "cts": .typeScript,
        "py": .python, "pyw": .python, "pyi": .python,
        "json": .json, "jsonc": .json, "ipynb": .json,
        "yml": .yaml, "yaml": .yaml,
        "md": .markdown, "markdown": .markdown, "mdown": .markdown, "mkd": .markdown,
        "mdx": .markdown, "qmd": .markdown, "rmd": .markdown,
        "sh": .shell, "bash": .shell, "zsh": .shell, "ksh": .shell, "command": .shell,
        "c": .cFamily, "h": .cFamily, "cc": .cFamily, "cpp": .cFamily, "cxx": .cFamily,
        "c++": .cFamily, "hpp": .cFamily, "hh": .cFamily, "hxx": .cFamily, "h++": .cFamily,
        "m": .cFamily, "mm": .cFamily,
        "rs": .rust, "go": .go, "java": .java, "kt": .kotlin, "kts": .kotlin,
        "rb": .ruby, "rake": .ruby, "gemspec": .ruby, "podspec": .ruby, "ru": .ruby,
        "sql": .sql,
        "html": .html, "htm": .html, "xhtml": .html,
        "xml": .xml, "svg": .xml, "plist": .xml, "entitlements": .xml, "xsd": .xml, "xsl": .xml,
        "xslt": .xml, "xib": .xml, "storyboard": .xml, "xcscheme": .xml, "xcworkspacedata": .xml,
        "rss": .xml, "atom": .xml, "csproj": .xml, "resx": .xml, "xaml": .xml,
        "css": .css, "scss": .scss, "less": .scss,
        "toml": .toml, "dockerfile": .dockerfile, "mk": .makefile, "mak": .makefile,
        "diff": .diff, "patch": .diff,
    ]

    private static let byName: [String: SyntaxLanguage] = [
        ".bashrc": .shell, ".bash_profile": .shell, ".bash_login": .shell, ".bash_logout": .shell,
        ".profile": .shell, ".zshrc": .shell, ".zshenv": .shell, ".zprofile": .shell,
        ".zlogin": .shell, ".zlogout": .shell,
        "gemfile": .ruby, "podfile": .ruby, "rakefile": .ruby, "brewfile": .ruby,
        "fastfile": .ruby, "appfile": .ruby, "matchfile": .ruby, "vagrantfile": .ruby,
        "guardfile": .ruby, "dangerfile": .ruby,
        "cargo.lock": .toml, "poetry.lock": .toml, "uv.lock": .toml, "pipfile": .toml,
        "dockerfile": .dockerfile, "containerfile": .dockerfile,
        "makefile": .makefile, "gnumakefile": .makefile, "bsdmakefile": .makefile,
    ]

    /// Interpreter names in `#!` lines, without version suffixes.
    private static let byInterpreter: [String: SyntaxLanguage] = [
        "sh": .shell, "bash": .shell, "zsh": .shell, "ksh": .shell, "dash": .shell, "ash": .shell,
        "python": .python, "pypy": .python, "ruby": .ruby, "jruby": .ruby, "rake": .ruby,
        "node": .javaScript, "nodejs": .javaScript, "bun": .javaScript,
        "deno": .typeScript, "ts-node": .typeScript, "tsx": .typeScript,
        "swift": .swift, "make": .makefile, "gmake": .makefile, "kotlin": .kotlin, "java": .java,
        "rust-script": .rust,
    ]
}

/// Per-line syntax tokens for both sides of a comparison, indexed by 1-based line number
/// (`DiffRow.leftNumber` / `rightNumber`).
struct SyntaxLines: Sendable {
    var left: [[SyntaxToken]]
    var right: [[SyntaxToken]]

    init(left: [[SyntaxToken]], right: [[SyntaxToken]]) {
        self.left = left
        self.right = right
    }

    /// Tokenizes both sides; nil when either has no recognized language.
    init?(left: String, _ leftLanguage: SyntaxLanguage?, right: String, _ rightLanguage: SyntaxLanguage?) {
        guard let leftLanguage, let rightLanguage else { return nil }
        self.left = SyntaxHighlighter.tokenize(text: left, language: leftLanguage)
        self.right = SyntaxHighlighter.tokenize(text: right, language: rightLanguage)
    }

    func left(_ number: Int?) -> [SyntaxToken] { Self.tokens(left, number) }
    func right(_ number: Int?) -> [SyntaxToken] { Self.tokens(right, number) }

    private static func tokens(_ lines: [[SyntaxToken]], _ number: Int?) -> [SyntaxToken] {
        guard let number, number >= 1, number <= lines.count else { return [] }
        return lines[number - 1]
    }
}

/// A small, dependency-free syntax tokenizer: a per-line state machine driven by grammar data
/// (`SyntaxGrammar`). It carries block comments, multi-line strings, and Markdown code fences
/// across lines, so a whole document must be tokenized in order. It is deliberately lexical —
/// no parsing — and favors never mis-coloring long runs over catching every construct.
///
/// Pure and `Sendable`: call it off the main actor (it is linear in the text, but still real
/// work on large files).
enum SyntaxHighlighter {
    /// Texts larger than this (UTF-8 bytes) are not highlighted at all.
    static let maxTextLength = 4_000_000
    /// Lines longer than this (UTF-8 bytes) — typically minified code — stay plain; the
    /// multi-line state passes through them unchanged.
    static let maxLineLength = 4_000

    /// Tokens for each line of `text`, split exactly as `LineDiff.split` splits it. Empty when
    /// the text is too large to highlight.
    static func tokenize(text: String, language: SyntaxLanguage) -> [[SyntaxToken]] {
        guard text.utf8.count <= maxTextLength else { return [] }
        return tokenize(lines: LineDiff.split(text), language: language)
    }

    /// Tokens for each of `lines` (no terminators), in order.
    static func tokenize(lines: [String], language: SyntaxLanguage) -> [[SyntaxToken]] {
        let grammar = SyntaxGrammar.grammar(for: language)
        var state = SyntaxLineState.normal
        var result: [[SyntaxToken]] = []
        result.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            result.append(tokenize(line: line, isFirst: index == 0, grammar: grammar, state: &state))
        }
        return result
    }

    /// Tokens for one line, given what the line before it left open in `state`.
    static func tokenize(line: String, isFirst: Bool, grammar: SyntaxGrammar,
                         state: inout SyntaxLineState) -> [SyntaxToken] {
        if line.utf8.count > maxLineLength {
            state = state.skipping(line)
            return []
        }
        // A script's `#!` line is a comment in any language, including those where `#` isn't.
        // The path tells it from Rust's `#![attribute]`.
        if isFirst, line.hasPrefix("#!"),
           line.dropFirst(2).first(where: { !$0.isWhitespace }) == "/" {
            return [SyntaxToken(range: 0..<line.count, kind: .comment)]
        }
        return grammar.tokenizeLine(Array(line), state: &state)
    }
}

/// What carries over from the end of one line to the start of the next.
enum SyntaxLineState: Hashable, Sendable {
    case normal
    case blockComment(depth: Int)
    /// Inside a multi-line string opened by `SyntaxGrammar.strings[rule]`; `depth` counts the
    /// open brackets of an interpolation (`${ … }`) the line ended in, or 0 in the string body.
    case string(rule: Int, depth: Int)
    /// Inside a YAML block scalar (`key: |`), whose lines are indented past its owner's column
    /// `indent`, and once its first line has set it, at least `content` spaces.
    case yamlBlockScalar(indent: Int, content: Int?)
    /// Inside a Markdown fenced code block opened by `fence` (e.g. "```") after `indent` spaces;
    /// `code` is nil when its language is unnamed or unknown.
    indirect case fencedCode(fence: String, indent: Int, code: EmbeddedSyntax?)
    /// Inside a here-document, until a line that is exactly `terminator` after the leading
    /// whitespace `indent` allows.
    case heredoc(terminator: String, indent: HeredocIndent)
    /// Inside an HTML/XML tag; `quote` is the open attribute value's quote, if any, and `rawText`
    /// the element whose raw text (`<script>`) starts when the tag ends.
    case markupTag(quote: Character?, rawText: RawTextElement?)
    /// Inside an HTML element whose content isn't markup (`script`, `style`), until its end tag;
    /// `code` is nil when it isn't in a language to color.
    indirect case rawText(element: String, code: EmbeddedSyntax?)
    /// Inside an XML `<![CDATA[` section.
    case cdata
    /// Inside a diff's hunk, with this many lines left on each side.
    case diffHunk(old: Int, new: Int)
    /// Inside a hunk of a merge's combined diff, whose lines start with a marker per parent.
    case diffMergeHunk(parents: Int)
    /// Inside the prose before a patch, such as the commit message in a `git format-patch` file.
    case diffMessage

    /// What may precede a here-document's terminator.
    enum HeredocIndent: Hashable, Sendable {
        case none
        /// Tabs (shell `<<-`).
        case tabs
        /// Any whitespace (Ruby `<<-` and `<<~`).
        case whitespace
    }
}

/// The data that drives `SyntaxHighlighter` for one language.
struct SyntaxGrammar: Sendable {
    struct StringRule: Sendable {
        var open: [Character]
        var close: [Character]
        var escape: Character? = "\\"
        var multiline = false
        /// Opens embedded code (Swift `\(`, JS `${`) that runs to the bracket matching its last
        /// character; quotes inside it start nested strings instead of closing this one.
        var interpolation: [Character]? = nil
        /// Quotes right before the closer belong to the string (Kotlin `"""say "hi""""`).
        var quotesBeforeClose = false
    }

    enum HashWords: Sendable {
        case none
        /// `#if`, `#available`, `#Preview` anywhere (Swift).
        case anywhere
        /// Preprocessor directives: `#` as the first non-blank character (C family).
        case lineStart
    }

    var language: SyntaxLanguage
    /// This code sits inside another document (`EmbeddedSyntax`). A Markdown fence in there doesn't
    /// embed anything more, so nesting stays bounded, and a diff there has no mail headers.
    var isEmbedded = false
    var lineComments: [[Character]] = []
    /// A line comment only starts at the beginning of a word (shell/YAML `#`): after whitespace
    /// or one of `commentWordBreaks`.
    var commentNeedsWordStart = false
    /// Characters besides whitespace that end a word before a comment (shell `;#`).
    var commentWordBreaks: Set<Character> = []
    var blockCommentOpen: [Character]? = nil
    var blockCommentClose: [Character]? = nil
    var nestedBlockComments = false
    /// Checked in order, so longer openers (`"""`) must come before their prefixes (`"`).
    var strings: [StringRule] = []
    var keywords: Set<String> = []
    var types: Set<String> = []
    var literals: Set<String> = []
    var caseInsensitiveLiterals = false
    /// Keywords and types match in any case, and are listed in lowercase (SQL).
    var caseInsensitiveWords = false
    /// Words like `String` / `URLSession` (uppercase first, some lowercase) read as types.
    var capitalizedAreTypes = false
    /// What `@word` is: Swift attributes, Python/TS decorators, Objective-C keywords.
    var atWords: SyntaxTokenKind? = nil
    var hashWords: HashWords = .none
    /// `$name`, `${…}`, `$1`, `$@` read as variables.
    var shellVariables = false
    /// A string directly followed by `:` is an object key (JSON).
    var stringKeys = false
    /// A reserved word directly followed by `:` right after `(`, `,`, or `{` is an argument
    /// label or (JS/TS) object key (`move(in: view)`, `{ default: 1 }`), not a keyword.
    var keywordsCanBeLabels = false
    /// JavaScript-style `/regex/flags` literals, recognized only where a value can start.
    var regexLiterals = false
    /// C++14 digit separators (`1'000'000`).
    var quoteDigitSeparators = false
    /// Quotes a name that may hold any characters (Kotlin and SQL backticks); it stays plain.
    var identifierQuote: Character? = nil
    /// `<<WORD` starts a here-document.
    var heredocs = false
    var identifierStart: Set<Character> = ["_"]
    var identifierContinue: Set<Character> = ["_"]

    // MARK: - Line lexer

    func tokenizeLine(_ c: [Character], state: inout SyntaxLineState) -> [SyntaxToken] {
        switch language {
        case .markdown: return markdownLine(c, state: &state)
        case .html, .xml: return markupLine(c, state: &state)
        case .css, .scss: return cssLine(c, state: &state)
        case .diff: return diffLine(c, state: &state)
        default: break
        }

        var tokens: [SyntaxToken] = []
        let n = c.count
        var i = 0

        func emit(_ start: Int, _ end: Int, _ kind: SyntaxTokenKind) {
            guard end > start else { return }
            if let last = tokens.last, last.kind == kind, last.range.upperBound == start {
                tokens[tokens.count - 1].range = last.range.lowerBound..<end
            } else {
                tokens.append(SyntaxToken(range: start..<end, kind: kind))
            }
        }

        if case .heredoc(let terminator, let indent) = state {
            let body = switch indent {
            case .none: String(c)
            case .tabs: String(c.drop { $0 == "\t" })
            case .whitespace: String(c.drop(while: \.isWhitespace))
            }
            if body == terminator { state = .normal }
            emit(0, n, .string)
            return tokens
        }
        if case .yamlBlockScalar(let indent, let content) = state {
            var lead = 0
            while lead < n && c[lead] == " " { lead += 1 }
            // Blank lines belong to the scalar. Its first line sets the content indentation, and
            // the first line indented less than that ends it.
            if lead == n || c[lead...].allSatisfy(\.isWhitespace) { return tokens }
            if lead >= (content ?? indent + 1) {
                if content == nil { state = .yamlBlockScalar(indent: indent, content: lead) }
                emit(lead, n, .string)
                return tokens
            }
            state = .normal
        }
        // Ruby's `=begin` … `=end` comments are whole lines, marked at the left margin.
        if language == .ruby {
            if case .blockComment = state {
                if Self.isRubyCommentMarker(c, "=end") { state = .normal }
                emit(0, n, .comment)
                return tokens
            }
            if state == .normal, Self.isRubyCommentMarker(c, "=begin") {
                state = .blockComment(depth: 1)
                emit(0, n, .comment)
                return tokens
            }
        }
        // Where a YAML block scalar's owner (key or `- ` item) starts, when this line has one.
        var yamlOwner: Int?
        if language == .yaml, state == .normal {
            (i, yamlOwner) = yamlKey(c, emit: emit)
        }
        let yamlValueStart = i
        if state == .normal {
            if language == .toml, let end = Self.tomlHeaderEnd(c) {
                emit(c.firstIndex(of: "[") ?? 0, end, .heading)
                i = end
            } else if language == .makefile {
                i = makefileLineStart(c, emit: emit)
            } else if language == .dockerfile {
                i = dockerfileInstruction(c, emit: emit)
            }
        }
        // TOML text before this offset was already looked at and isn't a key.
        var tomlValueEnd = 0
        // A here-document starts on the line after its `<<WORD`, once this line is done.
        var pendingHeredoc: SyntaxLineState?
        // Cleared once an interpolation on this line gives up (see `scanInterpolation`), so
        // later strings on it don't each rescan to its end.
        var interpolating = true
        // Open parentheses since a shell `((` on this line, which starts arithmetic, counted in code
        // only (not strings or comments).
        var arithmeticDepth = 0
        let hasArithmetic = language == .shell || language == .dockerfile
        // Brackets that opened a Ruby `%w[` with no end on this line, so that a line full of them
        // isn't rescanned for each.
        var unclosedPercents: Set<Character> = []

        while i < n {
            switch state {
            case .blockComment(let depth):
                let start = i
                var depth = depth
                while i < n && depth > 0 {
                    if nestedBlockComments, let open = blockCommentOpen, Self.matches(c, i, open) {
                        depth += 1
                        i += open.count
                    } else if let close = blockCommentClose, Self.matches(c, i, close) {
                        depth -= 1
                        i += close.count
                    } else {
                        i += 1
                    }
                }
                emit(start, i, .comment)
                state = depth == 0 ? .normal : .blockComment(depth: depth)
                continue
            case .string(let index, let depth):
                let rule = strings[index]
                let start = i
                var depth = depth
                let closed = scanString(c, &i, rule, depth: &depth, interpolating: &interpolating)
                emit(start, i, .string)
                state = closed || !rule.multiline ? .normal : .string(rule: index, depth: depth)
                continue
            case .fencedCode, .heredoc, .yamlBlockScalar, .markupTag, .rawText, .cdata,
                 .diffHunk, .diffMergeHunk, .diffMessage:
                state = .normal   // Handled before the loop; never reached here.
            case .normal:
                break
            }

            let ch = c[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if lineComments.contains(where: { Self.matches(c, i, $0) }),
               !commentNeedsWordStart || i == 0 || c[i - 1].isWhitespace
                || commentWordBreaks.contains(c[i - 1]) {
                emit(i, n, .comment)
                i = n
                continue
            }
            if let open = blockCommentOpen, Self.matches(c, i, open) {
                emit(i, i + open.count, .comment)
                i += open.count
                state = .blockComment(depth: 1)
                continue
            }
            if regexLiterals, ch == "/", regexCanStart(c, at: i), let end = Self.scanRegex(c, from: i) {
                emit(i, end, .string)
                i = end
                continue
            }
            if hasArithmetic, ch == "(", arithmeticDepth > 0 || Self.matches(c, i, ["(", "("]) {
                arithmeticDepth += 1
                i += 1
                continue
            }
            if arithmeticDepth > 0, ch == ")" {
                arithmeticDepth -= 1
                i += 1
                continue
            }
            if heredocs, ch == "<", arithmeticDepth == 0,
               let (end, heredoc) = language == .ruby ? Self.rubyHeredocStart(c, at: i)
                                                      : Self.heredocStart(c, at: i) {
                emit(i, end, .attribute)
                pendingHeredoc = heredoc
                i = end
                continue
            }
            if language == .toml, i >= tomlValueEnd {
                let (end, isKey) = Self.tomlKey(c, from: i)
                if isKey {
                    emit(i, end, .property)
                    i = end
                    continue
                }
                tomlValueEnd = end
            }
            if language == .rust, let (end, kind) = rustQuoteOrAttribute(c, at: i) {
                if let kind { emit(i, end, kind) }
                i = end
                continue
            }
            if language == .ruby, let (end, kind) = rubyToken(c, at: i, unclosed: &unclosedPercents) {
                emit(i, end, kind)
                i = end
                continue
            }
            if language == .makefile, ch == "$", let (end, kind) = Self.makefileReference(c, at: i) {
                if let kind { emit(i, end, kind) }
                i = end
                continue
            }
            if ch == identifierQuote {
                i = (c[(i + 1)...].firstIndex(of: ch) ?? i) + 1
                continue
            }
            if let index = stringRule(at: i, in: c) {
                lexString(c, from: i, rule: index, i: &i, state: &state, interpolating: &interpolating,
                          emit: emit)
                continue
            }
            // `.5` is a number, but not the `5` of a `1...5` range or the `0` of `tuple.0`.
            if Self.isDigit(ch) || (ch == "." && i + 1 < n && Self.isDigit(c[i + 1])
                                    && (i == 0 || (c[i - 1] != "." && !isIdentifierContinue(c[i - 1])))) {
                let start = i
                i = language == .toml ? Self.scanTOMLNumber(c, from: i)
                    : Self.scanNumber(c, from: i, quoteSeparators: quoteDigitSeparators)
                emit(start, i, .number)
                continue
            }
            if isIdentifierStart(ch) {
                let start = i
                i += 1
                while i < n && isIdentifierContinue(c[i]) { i += 1 }
                let word = String(c[start..<i])
                // Python string prefixes: r"…", b'…', f"""…""".
                if language == .python, i < n, c[i] == "\"" || c[i] == "'",
                   Self.pythonStringPrefixes.contains(word.lowercased()),
                   let index = stringRule(at: i, in: c) {
                    lexString(c, from: start, rule: index, i: &i, state: &state,
                              interpolating: &interpolating, emit: emit)
                    continue
                }
                if let kind = classify(word, previous: start > 0 ? c[start - 1] : nil),
                   !(keywordsCanBeLabels && isLabel(c, start: start, end: i)) {
                    emit(start, i, kind)
                }
                continue
            }
            if ch == "@", let kind = atWords, i + 1 < n, isIdentifierStart(c[i + 1]) {
                let start = i
                i += 1
                // Dotted decorators (`@functools.wraps`) stay one token.
                while i < n && (isIdentifierContinue(c[i])
                                || (c[i] == "." && i + 1 < n && isIdentifierStart(c[i + 1]))) {
                    i += 1
                }
                emit(start, i, kind)
                continue
            }
            if ch == "#", hashWords != .none, i + 1 < n, c[i + 1].isLetter,
               hashWords == .anywhere || c[..<i].allSatisfy(\.isWhitespace) {
                let start = i
                i += 1
                while i < n && isIdentifierContinue(c[i]) { i += 1 }
                emit(start, i, .attribute)
                // `#include <path>` / `#import <path>`: the bracketed path is a string.
                if hashWords == .lineStart {
                    var j = i
                    while j < n && c[j].isWhitespace { j += 1 }
                    if j < n, c[j] == "<", let close = c[(j + 1)...].firstIndex(of: ">") {
                        emit(j, close + 1, .string)
                        i = close + 1
                    }
                }
                continue
            }
            if shellVariables, ch == "$", i + 1 < n {
                let start = i
                let next = c[i + 1]
                // ANSI-C quoting, `$'it\'s'`: single-line, with backslash escapes.
                if next == "'" {
                    i += 2
                    var depth = 0
                    _ = scanString(c, &i, StringRule(open: ["'"], close: ["'"]), depth: &depth,
                                   interpolating: &interpolating)
                    emit(start, i, .string)
                    continue
                }
                if next == "{" {
                    i += 2
                    while i < n && c[i] != "}" { i += 1 }
                    if i < n { i += 1 }
                    emit(start, i, .property)
                    continue
                }
                if next.isLetter || next == "_" {
                    i += 2
                    while i < n && (c[i].isLetter || Self.isDigit(c[i]) || c[i] == "_") { i += 1 }
                    emit(start, i, .property)
                    continue
                }
                if Self.isDigit(next) || "@#?*!$-".contains(next) {
                    i += 2
                    emit(start, i, .property)
                    continue
                }
            }
            i += 1
        }
        if let pendingHeredoc, state == .normal { state = pendingHeredoc }
        if let yamlOwner, state == .normal, Self.isYAMLBlockScalarHeader(c[yamlValueStart...]) {
            state = .yamlBlockScalar(indent: yamlOwner, content: nil)
        }
        return tokens
    }

    /// Whether a YAML value is a block scalar header: optional tag/anchor, then `|` or `>` with
    /// chomping/indentation indicators (`|-`, `>+`, `|2`), then at most a comment.
    private static func isYAMLBlockScalarHeader(_ value: ArraySlice<Character>) -> Bool {
        var words = value.split(whereSeparator: \.isWhitespace)[...]
        while let first = words.first, first.first == "!" || first.first == "&" { words.removeFirst() }
        guard let header = words.first, header.first == "|" || header.first == ">",
              header.dropFirst().allSatisfy({ $0 == "-" || $0 == "+" || isDigit($0) }) else { return false }
        return words.count == 1 || words.dropFirst().first?.first == "#"
    }

    /// Whether a `/` at `i` can open a regex rather than divide: at the start of the line, after
    /// an operator or opening punctuation, or after a keyword such as `return`.
    func regexCanStart(_ c: [Character], at i: Int) -> Bool {
        guard let before = c[..<i].lastIndex(where: { !$0.isWhitespace }) else { return true }
        let p = c[before]
        // `i++ / 2` divides; `</p>` closes a JSX tag.
        if (p == "+" || p == "-"), before > 0, c[before - 1] == p { return false }
        // After `>` only an arrow (`x => /a/`) starts a value; `<div>/path/</div>` is JSX text.
        if p == ">" { return before > 0 && c[before - 1] == "=" }
        if "(,=:[!&|?{};+-*%~^".contains(p) { return true }
        guard isIdentifierContinue(p) else { return false }
        var start = before
        while start > 0 && isIdentifierContinue(c[start - 1]) { start -= 1 }
        let word = String(c[start...before])
        if language == .ruby {
            // Ruby's own rule for a name before a slash: `split /,/` passes a regex, `a / b` divides.
            let spaced = before < i - 1 && i + 1 < c.count && !c[i + 1].isWhitespace
            return Self.rubyRegexPrecedingWords.contains(word) || (spaced && isIdentifierStart(c[start]))
        }
        return Self.regexPrecedingWords.contains(word)
    }

    private static let regexPrecedingWords: Set<String> = [
        "return", "typeof", "case", "do", "else", "in", "of", "new", "delete", "void", "throw",
        "yield", "await",
    ]

    private static let rubyRegexPrecedingWords: Set<String> = [
        "and", "elsif", "if", "in", "not", "or", "return", "then", "unless", "until", "when", "while",
    ]

    /// The end of a `/…/flags` regex starting at `i`, or nil when it doesn't close on this line
    /// (then the `/` is treated as division and no state carries over).
    private static func scanRegex(_ c: [Character], from i: Int) -> Int? {
        var j = i + 1
        var inClass = false
        while j < c.count {
            switch c[j] {
            case "\\":
                j += 2
                continue
            case "[":
                inClass = true
            case "]":
                inClass = false
            case "/" where !inClass:
                j += 1
                while j < c.count && c[j].isLetter { j += 1 }
                return j
            default:
                break
            }
            j += 1
        }
        return nil
    }

    /// `<<WORD`, `<<-WORD`, `<<'WORD'`, `<<"WORD"`, `<<\WORD` (not `<<<`, and not a shift: the
    /// caller excludes `(( … ))`, and `1<<n`, `x=<<n`, or a `let` line are arithmetic too): the
    /// end of the operator and word, and the state that starts on the next line.
    private static func heredocStart(_ c: [Character], at i: Int) -> (Int, SyntaxLineState)? {
        let n = c.count
        guard matches(c, i, ["<", "<"]), !matches(c, i + 2, ["<"]), i == 0 || c[i - 1] != "<" else { return nil }
        if i > 0, isDigit(c[i - 1]) || c[i - 1] == "=" { return nil }
        // Only as much of the line as it takes: this runs for every `<<` on it.
        let start = c.drop(while: \.isWhitespace).prefix(4)
        if String(start.prefix(3)) == "let", start.count == 3 || start.last?.isWhitespace == true { return nil }
        var j = i + 2
        let stripTabs = j < n && c[j] == "-"
        if stripTabs { j += 1 }
        while j < n && (c[j] == " " || c[j] == "\t") { j += 1 }
        guard j < n else { return nil }
        let word: String
        if c[j] == "'" || c[j] == "\"" {
            let quote = c[j]
            guard let close = c[(j + 1)...].firstIndex(of: quote), close > j + 1 else { return nil }
            word = String(c[(j + 1)..<close])
            j = close + 1
        } else {
            if c[j] == "\\" { j += 1 }
            let wordStart = j
            while j < n && !c[j].isWhitespace && !";|&<>()'\"".contains(c[j]) { j += 1 }
            guard j > wordStart, c[wordStart].isLetter || c[wordStart] == "_" else { return nil }
            word = String(c[wordStart..<j])
        }
        return (j, .heredoc(terminator: word, indent: stripTabs ? .tabs : .none))
    }

    private func lexString(_ c: [Character], from start: Int, rule index: Int, i: inout Int,
                           state: inout SyntaxLineState, interpolating: inout Bool,
                           emit: (Int, Int, SyntaxTokenKind) -> Void) {
        let rule = strings[index]
        // `i` may sit after a Python prefix; the opener starts at the quote.
        var j = i
        while !Self.matches(c, j, rule.open) { j += 1 }
        j += rule.open.count
        var depth = 0
        let closed = scanString(c, &j, rule, depth: &depth, interpolating: &interpolating)
        var kind = SyntaxTokenKind.string
        if closed, stringKeys, Self.nextNonBlank(c, from: j) == ":" { kind = .property }
        emit(start, j, kind)
        i = j
        if !closed && rule.multiline { state = .string(rule: index, depth: depth) }
    }

    private func classify(_ word: String, previous: Character?) -> SyntaxTokenKind? {
        // Member access (`node.type`, `options.default`) is a name, not a keyword.
        if previous == "." { return nil }
        // The tail of a longer word the lexer split (shell `--done`, YAML `x-if`).
        if let previous, identifierContinue.contains(previous) { return nil }
        if literals.contains(caseInsensitiveLiterals ? word.lowercased() : word) { return .literal }
        // Rust's `r#type` is an ordinary name.
        if language == .rust, previous == "#" { return nil }
        let listed = caseInsensitiveWords ? word.lowercased() : word
        if keywords.contains(listed) { return .keyword }
        if types.contains(listed) { return .type }
        if capitalizedAreTypes, let first = word.first, first.isUppercase,
           word.contains(where: \.isLowercase) {
            return .type
        }
        return nil
    }

    /// `word:` (not `word::`) right after `(`, `,`, or (JS/TS) `{` on the same line.
    private func isLabel(_ c: [Character], start: Int, end: Int) -> Bool {
        guard end < c.count, c[end] == ":", end + 1 == c.count || c[end + 1] != ":",
              let before = c[..<start].last(where: { !$0.isWhitespace }) else { return false }
        // Swift has no `{ key: value }` literals, so `{ default:` there is a one-line switch.
        return before == "(" || before == "," || (before == "{" && language != .swift)
    }

    private func stringRule(at i: Int, in c: [Character]) -> Int? {
        strings.firstIndex { Self.matches(c, i, $0.open) }
    }

    func isIdentifierStart(_ ch: Character) -> Bool {
        ch.isLetter || identifierStart.contains(ch)
    }

    func isIdentifierContinue(_ ch: Character) -> Bool {
        ch.isLetter || Self.isDigit(ch) || identifierContinue.contains(ch)
    }

    // MARK: - YAML keys

    /// Emits a block-mapping key at the start of the line (after indentation and `- ` sequence
    /// markers) and returns where general lexing should resume, plus the column of the node that
    /// would own a block scalar on this line (the key, else the last `- ` marker), if any.
    private func yamlKey(_ c: [Character], emit: (Int, Int, SyntaxTokenKind) -> Void) -> (Int, Int?) {
        let n = c.count
        var i = 0
        var owner: Int?
        while i < n && c[i].isWhitespace { i += 1 }
        while i + 1 < n && c[i] == "-" && c[i + 1].isWhitespace {
            owner = i
            i += 2
            while i < n && c[i].isWhitespace { i += 1 }
        }
        guard i < n else { return (i, owner) }
        func endsKey(_ colon: Int) -> Bool {
            colon < n && c[colon] == ":" && (colon + 1 == n || c[colon + 1].isWhitespace)
        }
        if c[i] == "\"" || c[i] == "'" {
            // `\"` escapes a double quote; `''` is a single quote inside single quotes.
            let quote = c[i]
            var close = i + 1
            while close < n {
                if quote == "\"" && c[close] == "\\" {
                    close += 2
                } else if c[close] == quote {
                    if quote == "'" && close + 1 < n && c[close + 1] == "'" { close += 2 } else { break }
                } else {
                    close += 1
                }
            }
            guard close < n, endsKey(close + 1) else { return (i, owner) }
            emit(i, close + 1, .property)
            return (close + 2, i)
        }
        guard !"#{[&*!|>%@`,?:-".contains(c[i]) else { return (i, owner) }
        var j = i
        while j < n {
            if endsKey(j) {
                var end = j
                while end > i && c[end - 1].isWhitespace { end -= 1 }
                emit(i, end, .property)
                return (j + 1, i)
            }
            if c[j] == "#" && c[j - 1].isWhitespace { break }
            j += 1
        }
        return (i, owner)
    }

    // MARK: - Markdown

    private func markdownLine(_ c: [Character], state: inout SyntaxLineState) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let n = c.count
        func emit(_ start: Int, _ end: Int, _ kind: SyntaxTokenKind) {
            if end > start { tokens.append(SyntaxToken(range: start..<end, kind: kind)) }
        }
        var indent = 0
        while indent < n && c[indent] == " " { indent += 1 }

        if case .fencedCode(let fence, let fenceIndent, let code) = state {
            if indent < 4, Self.matches(c, indent, Array(fence)),
               c[(indent + fence.count)...].allSatisfy({ $0 == fence.first || $0.isWhitespace }) {
                state = .normal
            } else if var code {
                // The code is indented as much as its fence.
                tokens = code.tokenize(c[min(indent, fenceIndent)...])
                state = .fencedCode(fence: fence, indent: fenceIndent, code: code)
                return tokens
            }
            emit(0, n, .string)
            return tokens
        }

        var i = 0
        if case .blockComment = state {
            let close = Self.htmlCommentClose
            while i < n && !Self.matches(c, i, close) { i += 1 }
            if i == n {
                emit(0, n, .comment)
                return tokens
            }
            i += close.count
            emit(0, i, .comment)
            state = .normal
        } else if indent < 4 && indent < n {
            let lead = c[indent]
            // Code fence: three or more backticks or tildes.
            if lead == "`" || lead == "~" {
                var run = indent
                while run < n && c[run] == lead { run += 1 }
                // A backtick fence's info string can't contain backticks (```a``` is inline code).
                if run - indent >= 3, lead == "~" || !c[run...].contains("`") {
                    let language = isEmbedded ? nil : SyntaxLanguage(fenceInfo: c[run...])
                    state = .fencedCode(fence: String(c[indent..<run]), indent: indent,
                                        code: language.map { EmbeddedSyntax(language: $0) })
                    emit(0, n, .string)
                    return tokens
                }
            }
            // ATX heading: 1–6 `#` then a space or the end of the line.
            if lead == "#" {
                var run = indent
                while run < n && c[run] == "#" { run += 1 }
                if run - indent <= 6 && (run == n || c[run] == " ") {
                    emit(indent, n, .heading)
                    return tokens
                }
            }
            if lead == ">" {
                emit(indent, n, .comment)
                return tokens
            }
            // List markers: `- `, `* `, `+ `, `1. `, `1) `.
            if "-*+".contains(lead), indent + 1 < n, c[indent + 1] == " " {
                emit(indent, indent + 1, .keyword)
                i = indent + 2
            } else if Self.isDigit(lead) {
                var run = indent
                while run < n && Self.isDigit(c[run]) { run += 1 }
                if run + 1 < n, c[run] == "." || c[run] == ")", c[run + 1] == " " {
                    emit(indent, run + 1, .keyword)
                    i = run + 2
                }
            }
        }

        // Matching parentheses for link targets, found once per line so lexing stays linear.
        var parens: [Int: Int]?
        func closingParen(_ open: Int) -> Int? {
            if parens == nil { parens = Self.balancedParens(c) }
            return parens?[open]
        }
        while i < n {
            let ch = c[i]
            if ch == "\\" {
                i += 2
            } else if ch == "`" {
                // Inline code closes at a backtick run of exactly the opening run's length.
                var run = i
                while run < n && c[run] == "`" { run += 1 }
                let length = run - i
                var j = run
                var closeEnd: Int?
                while j < n {
                    guard c[j] == "`" else {
                        j += 1
                        continue
                    }
                    var end = j
                    while end < n && c[end] == "`" { end += 1 }
                    if end - j == length {
                        closeEnd = end
                        break
                    }
                    j = end
                }
                if let closeEnd {
                    emit(i, closeEnd, .string)
                    i = closeEnd
                } else {
                    i = run
                }
            } else if Self.matches(c, i, Self.htmlCommentOpen) {
                let start = i
                let close = Self.htmlCommentClose
                i += 4
                while i < n && !Self.matches(c, i, close) { i += 1 }
                if i < n {
                    i += close.count
                } else {
                    state = .blockComment(depth: 1)
                }
                emit(start, i, .comment)
            } else if ch == "]", i + 1 < n, c[i + 1] == "(",
                      let close = closingParen(i + 1) {
                // Link or image target: `[text](url)`, which may hold balanced parentheses.
                emit(i + 1, close + 1, .property)
                i = close + 1
            } else {
                i += 1
            }
        }
        return tokens
    }

    // MARK: - Scanning helpers

    static func matches(_ c: [Character], _ i: Int, _ pattern: [Character]) -> Bool {
        guard i >= 0, i + pattern.count <= c.count else { return false }
        for (offset, ch) in pattern.enumerated() where c[i + offset] != ch { return false }
        return true
    }

    /// The index of the `)` that balances each `(` that has one on the line, in one pass.
    private static func balancedParens(_ c: [Character]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var open: [Int] = []
        for (j, ch) in c.enumerated() {
            if ch == "(" {
                open.append(j)
            } else if ch == ")", let start = open.popLast() {
                result[start] = j
            }
        }
        return result
    }

    /// Advances past a string body (the opener already consumed) through its closer, or to the
    /// end of the line. Returns whether the closer was found. `depth` is the bracket depth of an
    /// open interpolation (0 in the body), carried in and out so it can span lines. `nesting`
    /// counts the strings this one sits inside (through interpolations).
    private func scanString(_ c: [Character], _ i: inout Int, _ rule: StringRule,
                            depth: inout Int, interpolating: inout Bool, nesting: Int = 0) -> Bool {
        /// Scans interpolated code from `i`. On giving up, a nested string ends the line, and the
        /// outermost string goes back to `body` and reads the rest of the line without them.
        func interpolate(from body: Int) -> Bool {
            guard let interpolation = rule.interpolation,
                  !scanInterpolation(c, &i, bracket: interpolation[interpolation.count - 1],
                                     depth: &depth, interpolating: &interpolating,
                                     nesting: nesting) else { return true }
            depth = 0
            if nesting > 0 {
                i = c.count
                return false
            }
            i = body
            interpolating = false
            return true
        }
        while i < c.count {
            if depth > 0 {
                // Continuing an interpolation from the previous line.
                if !interpolate(from: i) { return false }
                continue
            }
            // Checked before the escape: Swift's `\(` starts with it. Past a few levels of
            // nesting an interpolation is plain string text, which bounds the recursion.
            if interpolating, let interpolation = rule.interpolation,
               nesting < Self.maxInterpolationNesting, Self.matches(c, i, interpolation) {
                i += interpolation.count
                depth = 1
                if !interpolate(from: i) { return false }
                continue
            }
            if let escape = rule.escape, c[i] == escape {
                i = min(i + 2, c.count)
                continue
            }
            if Self.matches(c, i, rule.close) {
                i += rule.close.count
                while rule.quotesBeforeClose, i < c.count, c[i] == rule.close.last { i += 1 }
                return true
            }
            i += 1
        }
        return false
    }

    private static let maxInterpolationNesting = 8

    /// Advances through interpolated code until the bracket that closes it (`depth` reaches 0) or
    /// the end of the line. Strings inside are skipped whole, so their quotes and brackets don't
    /// count. Returns false, giving up on the interpolation, when a string inside it doesn't
    /// close on this line: the lexer can't see regexes or comments there (`${s.replace(/"/g,
    /// "")}`), and a nested string state can't carry to the next line, so the interpolation is
    /// then read as plain string text, as if it weren't one.
    private func scanInterpolation(_ c: [Character], _ i: inout Int, bracket open: Character,
                                   depth: inout Int, interpolating: inout Bool,
                                   nesting: Int) -> Bool {
        let close: Character = open == "(" ? ")" : open == "[" ? "]" : "}"
        while i < c.count && depth > 0 {
            if c[i] == open {
                depth += 1
                i += 1
            } else if c[i] == close {
                depth -= 1
                i += 1
            } else if let index = stringRule(at: i, in: c) {
                let inner = strings[index]
                i += inner.open.count
                var innerDepth = 0
                if !scanString(c, &i, inner, depth: &innerDepth, interpolating: &interpolating,
                               nesting: nesting + 1) { return false }
            } else {
                i += 1
            }
        }
        return true
    }

    static let htmlCommentOpen = Array("<!--")
    static let htmlCommentClose = Array("-->")

    static func scanNumber(_ c: [Character], from start: Int, quoteSeparators: Bool) -> Int {
        let n = c.count
        let isHex = start + 1 < n && c[start] == "0" && (c[start + 1] == "x" || c[start + 1] == "X")
        var i = start + 1
        while i < n {
            let ch = c[i]
            if ch.isASCII && (ch.isLetter || ch.isNumber) || ch == "_" {
                i += 1
            } else if ch == ".", i + 1 < n, isDigit(c[i + 1]) {
                i += 1
            } else if ch == "'", quoteSeparators, i + 1 < n, c[i + 1].isHexDigit {
                i += 1
            } else if ch == "+" || ch == "-", !isHex, c[i - 1] == "e" || c[i - 1] == "E" {
                i += 1
            } else {
                break
            }
        }
        return i
    }

    static func nextNonBlank(_ c: [Character], from i: Int) -> Character? {
        c[i...].first { !$0.isWhitespace }
    }

    static func isDigit(_ ch: Character) -> Bool {
        ch.isASCII && ch.isNumber
    }

    private static let pythonStringPrefixes: Set<String> = [
        "r", "u", "b", "f", "br", "rb", "fr", "rf",
    ]
}
