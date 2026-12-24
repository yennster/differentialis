import Foundation

/// Lexing that word lists and string rules can't express: whole-line lexers for markup and
/// stylesheets, and the constructs `SyntaxGrammar.tokenizeLine` asks about for single languages.
extension SyntaxGrammar {
    // MARK: - HTML and XML

    func markupLine(_ c: [Character], state: inout SyntaxLineState) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let n = c.count
        var i = 0
        func emit(_ start: Int, _ end: Int, _ kind: SyntaxTokenKind) {
            if end > start { tokens.append(SyntaxToken(range: start..<end, kind: kind)) }
        }
        /// Emits from `start` through `close`, or to the end of the line when it isn't there.
        /// Returns whether it was.
        func emitThrough(_ close: [Character], from start: Int, _ kind: SyntaxTokenKind) -> Bool {
            while i < n && !Self.matches(c, i, close) { i += 1 }
            let closed = i < n
            if closed { i += close.count }
            emit(start, i, kind)
            return closed
        }

        // The last `/` on this line that wasn't part of an attribute's value.
        var slash: Int?

        while i < n {
            switch state {
            case .blockComment:
                if emitThrough(Self.htmlCommentClose, from: i, .comment) { state = .normal }
            case .cdata:
                if emitThrough(Self.cdataClose, from: i, .string) { state = .normal }
            case .rawText(let element, var code):
                // `</script` ends it wherever it appears, even inside a string.
                let start = i
                while i < n && !Self.isEndTag(c, at: i, of: element) { i += 1 }
                tokens += code?.tokenize(c[start..<i]) ?? []
                state = i < n ? .normal : .rawText(element: element, code: code)
            case .markupTag(let quote?, let rawText):
                if emitThrough([quote], from: i, .string) { state = .markupTag(quote: nil, rawText: rawText) }
            case .markupTag(nil, var rawText):
                let ch = c[i]
                if ch == ">" {
                    // `<script src="…"/>` holds nothing in XHTML.
                    let selfClosed = slash == i - 1
                    i += 1
                    state = .normal
                    if let rawText, !selfClosed {
                        state = .rawText(element: rawText.name,
                                         code: rawText.language.map { EmbeddedSyntax(language: $0) })
                    }
                } else if ch == "<" {
                    state = .normal   // The tag never closed: start over at this one.
                } else if ch == "\"" || ch == "'" {
                    let start = i
                    i += 1
                    if emitThrough([ch], from: start, .string) {
                        rawText?.read(value: c[(start + 1)..<(i - 1)])
                        state = .markupTag(quote: nil, rawText: rawText)
                    } else {
                        state = .markupTag(quote: ch, rawText: rawText)
                    }
                } else if ch == "=" {
                    i += 1
                    while i < n && c[i].isWhitespace { i += 1 }
                    let start = i
                    if i < n, c[i] != "\"", c[i] != "'" {
                        while i < n && !c[i].isWhitespace && c[i] != ">" { i += 1 }
                        emit(start, i, .string)
                        rawText?.read(value: c[start..<i])
                        state = .markupTag(quote: nil, rawText: rawText)
                    }
                } else if ch.isWhitespace || ch == "/" || ch == "?" || ch == "[" || ch == "]" {
                    if ch == "/" { slash = i }
                    i += 1
                    // A DOCTYPE's internal subset holds declarations of its own.
                    if ch == "[" { state = .normal }
                } else {
                    let start = i
                    while i < n && !c[i].isWhitespace && !"=>/\"'<?".contains(c[i]) { i += 1 }
                    if i == start { i += 1 }
                    emit(start, i, .attribute)
                    if rawText != nil {
                        rawText?.attribute = String(c[start..<i]).lowercased()
                        state = .markupTag(quote: nil, rawText: rawText)
                    }
                }
            default:
                state = .normal
                let ch = c[i]
                if ch == "&" {
                    // `&amp;`, `&#39;`, `&#x1F600;`; a bare ampersand is text.
                    var j = i + 1
                    if j < n, c[j] == "#" { j += 1 }
                    let name = j
                    while j < n && j - name < 32 && c[j].isASCII && (c[j].isLetter || c[j].isNumber) { j += 1 }
                    if j > name, j < n, c[j] == ";" {
                        emit(i, j + 1, .literal)
                        i = j
                    }
                    i += 1
                } else if ch != "<" {
                    i += 1
                } else if Self.matches(c, i, Self.htmlCommentOpen) {
                    let start = i
                    i += Self.htmlCommentOpen.count
                    if !emitThrough(Self.htmlCommentClose, from: start, .comment) {
                        state = .blockComment(depth: 1)
                    }
                } else if Self.matches(c, i, Self.cdataOpen) {
                    emit(i, i + Self.cdataOpen.count, .attribute)
                    i += Self.cdataOpen.count
                    state = .cdata
                } else {
                    // `<name`, `</name`, `<!DOCTYPE`, `<?xml`; any other `<` is text.
                    let declaration = i + 1 < n && (c[i + 1] == "!" || c[i + 1] == "?")
                    let start = i + 1 < n && (c[i + 1] == "/" || declaration) ? i + 2 : i + 1
                    guard start < n, c[start].isLetter || c[start] == "_" else {
                        i += 1
                        continue
                    }
                    var end = start
                    while end < n, c[end].isLetter || Self.isDigit(c[end]) || "_-.:".contains(c[end]) { end += 1 }
                    emit(start, end, declaration ? .attribute : .keyword)
                    let name = String(c[start..<end]).lowercased()
                    let raw = language == .html && start == i + 1 ? RawTextElement(name: name) : nil
                    state = .markupTag(quote: nil, rawText: raw)
                    i = end
                }
            }
        }
        return tokens
    }

    private static let cdataOpen = Array("<![CDATA[")
    private static let cdataClose = Array("]]>")

    /// The raw-text element still open after `line`, which starts inside `element` and is too long
    /// to lex, and whether it opened on `line`: follows each end tag to the next `<script` or
    /// `<style`, in one pass.
    static func rawTextElement(after line: String,
                               startingIn element: String) -> (name: String, reopened: Bool)? {
        var open: String? = element
        var reopened = false
        for piece in line.split(separator: "<", omittingEmptySubsequences: false).dropFirst() {
            let word = piece.prefix(12).lowercased()
            if let element = open {
                if word.hasPrefix("/" + element) { open = nil }
            } else {
                let name = String(word.prefix { $0.isLetter || isDigit($0) || "_-.:".contains($0) })
                if RawTextElement(name: name) != nil { (open, reopened) = (name, true) }
            }
        }
        return open.map { ($0, reopened) }
    }

    private static func isEndTag(_ c: [Character], at i: Int, of element: String) -> Bool {
        guard matches(c, i, ["<", "/"]), i + 2 + element.count <= c.count else { return false }
        return String(c[(i + 2)..<(i + 2 + element.count)]).lowercased() == element
    }

    // MARK: - CSS, SCSS, and Less

    func cssLine(_ c: [Character], state: inout SyntaxLineState) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        let n = c.count
        var i = 0
        func emit(_ start: Int, _ end: Int, _ kind: SyntaxTokenKind) {
            guard end > start else { return }
            // A comment's opener and body are one token.
            if kind == .comment, let last = tokens.last, last.kind == kind, last.range.upperBound == start {
                tokens[tokens.count - 1].range = last.range.lowerBound..<end
            } else {
                tokens.append(SyntaxToken(range: start..<end, kind: kind))
            }
        }
        func isName(_ ch: Character) -> Bool {
            ch.isLetter || Self.isDigit(ch) || ch == "-" || ch == "_"
        }
        // After a property's colon, where `#abc` is a color rather than an ID selector.
        var inValue = false
        // Open on this line: `(min-width: 1px)` and SCSS maps hold properties too.
        var parens = 0
        // The value of `parens` outside a pseudo-class's arguments, `:is(#id)`, while in them.
        var selectorParens: Int?
        // Open SCSS `#{…}`, whose braces aren't blocks.
        var interpolations = 0
        // Whether the next word starts a statement, so it can be a property name.
        var atStart = true
        // Where the current statement ends, found once per statement so the line stays linear.
        var statement: (end: Int, opensBlock: Bool)?

        while i < n {
            if case .blockComment = state {
                let start = i
                while i < n && !Self.matches(c, i, ["*", "/"]) { i += 1 }
                if i < n {
                    i += 2
                    state = .normal
                }
                emit(start, i, .comment)
                continue
            }
            let ch = c[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if Self.matches(c, i, ["/", "*"]) {
                emit(i, i + 2, .comment)
                i += 2
                state = .blockComment(depth: 1)
                continue
            }
            if language == .scss, Self.matches(c, i, ["/", "/"]) {
                emit(i, n, .comment)
                break
            }
            let startsStatement = atStart
            atStart = false
            switch ch {
            case "\"", "'":
                let start = i
                i += 1
                while i < n && c[i] != ch { i += c[i] == "\\" ? 2 : 1 }
                i = min(i + 1, n)
                emit(start, i, .string)
            case "}" where interpolations > 0:
                i += 1
                interpolations -= 1
            case "{", "}", ";":
                i += 1
                inValue = false
                atStart = true
                statement = nil
                if ch != ";" {
                    parens = 0
                    selectorParens = nil
                }
            case "(":
                i += 1
                parens += 1
                atStart = true
            case ")":
                i += 1
                parens = max(0, parens - 1)
                if let outside = selectorParens, parens <= outside { selectorParens = nil }
            case ",":
                i += 1
                atStart = parens > 0
            case "!":
                // `!important`, SCSS `!default`.
                let start = i
                i += 1
                while i < n && c[i].isWhitespace { i += 1 }
                let word = i
                while i < n && isName(c[i]) { i += 1 }
                if i > word { emit(start, i, .keyword) }
            case "#":
                let start = i
                i += 1
                if i < n, c[i] == "{" {   // SCSS `#{$name}`: only its contents are colored.
                    i += 1
                    interpolations += 1
                    continue
                }
                while i < n && isName(c[i]) { i += 1 }
                let digits = c[(start + 1)..<i]
                if inValue || (parens > 0 && selectorParens == nil), [3, 4, 6, 8].contains(digits.count),
                   digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                    emit(start, i, .number)
                }
            case "@", "$":
                let start = i
                i += 1
                while i < n && isName(c[i]) { i += 1 }
                guard i > start + 1 else { continue }
                // `$name` is an SCSS variable; `@name` an at-rule, or in Less a variable when
                // assigned or used in a value (`@page :first` is neither).
                let assigned = ch == "$" ? Self.nextNonBlank(c, from: i) == ":" : i < n && c[i] == ":"
                if ch == "$" || assigned || inValue || parens > 0 {
                    emit(start, i, .property)
                    if assigned, startsStatement { inValue = true }
                } else {
                    emit(start, i, .keyword)
                }
            case _ where Self.isDigit(ch) || (ch == "." && i + 1 < n && Self.isDigit(c[i + 1])):
                let start = i
                i = Self.scanNumber(c, from: i, quoteSeparators: false)
                if i < n, c[i] == "%" { i += 1 }
                emit(start, i, .number)
            case "-" where i + 1 < n && (Self.isDigit(c[i + 1]) || c[i + 1] == "."):
                i += 1   // `-1px`: the number follows.
            case _ where isName(ch):
                let start = i
                while i < n && isName(c[i]) { i += 1 }
                if i < n, c[i] == "(", String(c[start..<i]).lowercased() == "url" {
                    // An unquoted URL may hold `//` and `;`.
                    let open = i + 1
                    let first = c[open...].firstIndex { !$0.isWhitespace } ?? n
                    if first < n, c[first] != "\"", c[first] != "'" {
                        i = c[open...].firstIndex(of: ")") ?? n
                        emit(open, i, .string)
                    }
                    continue
                }
                let customProperty = c[start] == "-" && start + 1 < n && c[start + 1] == "-"
                var colon = i
                while colon < n && c[colon].isWhitespace { colon += 1 }
                if startsStatement, colon < n, c[colon] == ":" {
                    let spaced = colon + 1 == n || c[colon + 1].isWhitespace
                    if parens > 0 {
                        // `(min-width:1px)`, but not the selector in `:is(a:hover)`.
                        guard spaced || Self.isDigit(c[colon + 1]) else { continue }
                    } else if !customProperty {
                        if statement == nil { statement = Self.cssStatement(c, from: start) }
                        // `a:hover {` or `a:hover,` is a selector; `color: red` a property.
                        guard let statement, !statement.opensBlock, spaced || statement.end < n else { continue }
                    }
                    emit(start, i, .property)
                    if parens == 0 { inValue = true }
                    i = colon + 1
                } else if customProperty {
                    emit(start, i, .property)   // var(--name)
                }
            case ".", "&", ":", "%":
                // `.class`, `:pseudo`, `&-suffix`, `%placeholder`: the name isn't a number or property.
                i += 1
                let name = i
                while i < n && isName(c[i]) { i += 1 }
                if ch == ":", selectorParens == nil, i < n, c[i] == "(",
                   Self.cssSelectorFunctions.contains(String(c[name..<i]).lowercased()) {
                    selectorParens = parens
                }
            default:
                i += 1
            }
        }
        return tokens
    }

    /// Pseudo-classes and pseudo-elements (CSS, Less, and CSS modules) whose arguments are selectors.
    private static let cssSelectorFunctions: Set<String> = [
        "deep", "extend", "global", "has", "host", "host-context", "is", "local", "matches", "not",
        "nth-child", "nth-last-child", "slotted", "v-deep", "where", "-moz-any", "-webkit-any",
    ]

    /// Where the statement at `i` ends on this line (at `;`, `}`, or its `{`; else the line's
    /// end), and whether it opens a block. SCSS `#{…}` interpolation doesn't count as a block.
    private static func cssStatement(_ c: [Character], from i: Int) -> (end: Int, opensBlock: Bool) {
        var j = i
        var interpolations = 0
        while j < c.count {
            switch c[j] {
            case "\"", "'":
                let quote = c[j]
                j += 1
                while j < c.count && c[j] != quote { j += c[j] == "\\" ? 2 : 1 }
            case "{" where j > 0 && c[j - 1] == "#":
                interpolations += 1
            case "}" where interpolations > 0:
                interpolations -= 1
            case "{":
                return (j, true)
            case "}", ";":
                return (j, false)
            default:
                break
            }
            j += 1
        }
        return (c.count, false)
    }

    // MARK: - Rust

    /// A character literal (`'a'`, `'\n'`), a lifetime or loop label (`'a`), or the start of an
    /// attribute (`#[derive`, `#![allow`) at `i`. The kind is nil for a lone quote.
    func rustQuoteOrAttribute(_ c: [Character], at i: Int) -> (Int, SyntaxTokenKind?)? {
        let n = c.count
        if c[i] == "#" {
            var j = i + 1
            if j < n, c[j] == "!" { j += 1 }
            guard j < n, c[j] == "[" else { return nil }
            j += 1
            while j < n, isIdentifierContinue(c[j]) || c[j] == ":" { j += 1 }
            return (j, .attribute)
        }
        guard c[i] == "'" else { return nil }
        if i + 1 < n, c[i + 1] == "\\" {
            // The escaped character may itself be a quote.
            guard i + 3 <= n, let close = c[min(i + 3, n)...].firstIndex(of: "'") else { return (i + 1, nil) }
            return (close + 1, .string)
        }
        if i + 2 < n, c[i + 2] == "'" { return (i + 3, .string) }
        guard i + 1 < n, isIdentifierStart(c[i + 1]) else { return (i + 1, nil) }
        var j = i + 2
        while j < n && isIdentifierContinue(c[j]) { j += 1 }
        return (j, .attribute)
    }

    // MARK: - Ruby

    /// `=begin` / `=end` at the start of the line, alone or followed by whitespace.
    static func isRubyCommentMarker(_ c: [Character], _ marker: String) -> Bool {
        matches(c, 0, Array(marker)) && (c.count == marker.count || c[marker.count].isWhitespace)
    }

    /// `:symbol`, `key:`, `$global`, `@@class_variable`, and `%w[…]`-style literals at `i`.
    /// `unclosed` collects the brackets of percent literals that don't end on this line.
    func rubyToken(_ c: [Character], at i: Int,
                   unclosed: inout Set<Character>) -> (Int, SyntaxTokenKind)? {
        let n = c.count
        let ch = c[i]
        let previous = i > 0 ? c[i - 1] : nil
        func nameEnd(_ start: Int) -> Int {
            var j = start
            while j < n && isIdentifierContinue(c[j]) { j += 1 }
            return j
        }
        switch ch {
        case ":":
            // Not `Foo::Bar`, nor the colon of `key:value` or `a ?b :c`'s operand before it.
            guard i + 1 < n, isIdentifierStart(c[i + 1]), previous != ":",
                  previous.map(isIdentifierContinue) != true else { return nil }
            var end = nameEnd(i + 1)
            if end < n, "?!".contains(c[end]), end + 1 == n || c[end + 1] != "=" { end += 1 }
            return (end, .literal)
        case "$", "@":
            var start = i + 1
            if ch == "@", start < n, c[start] == "@" { start += 1 }
            guard start < n, isIdentifierStart(c[start]) else { return nil }
            return (nameEnd(start), .property)
        case "%":
            return rubyPercentLiteral(c, at: i, unclosed: &unclosed).map { ($0, .string) }
        default:
            guard isIdentifierStart(ch), previous != "." else { return nil }
            let end = nameEnd(i)
            // `if: :admin?` is a key; `Foo::Bar` isn't.
            guard end < n, c[end] == ":", end + 1 == n || c[end + 1] != ":" else { return nil }
            return (end, .property)
        }
    }

    /// The end of `%w[a b]`, `%q(…)`, `%r{…}`, or `%(…)` at `i`, when one can start there and it
    /// closes on this line.
    private func rubyPercentLiteral(_ c: [Character], at i: Int,
                                    unclosed: inout Set<Character>) -> Int? {
        var j = i + 1
        var typed = false
        if j < c.count, "wWiIqQrsx".contains(c[j]) {
            j += 1
            typed = true
        }
        guard j < c.count, "([{<|!/".contains(c[j]), !unclosed.contains(c[j]), regexCanStart(c, at: i),
              typed || "([{".contains(c[j]) else { return nil }
        let open = c[j]
        let close: Character = switch open {
        case "(": ")"
        case "[": "]"
        case "{": "}"
        case "<": ">"
        default: open
        }
        var depth = 1
        j += 1
        while j < c.count {
            if c[j] == "\\" {
                j += 2
                continue
            }
            if c[j] == close {
                depth -= 1
                if depth == 0 { return j + 1 }
            } else if c[j] == open {
                depth += 1
            }
            j += 1
        }
        unclosed.insert(open)
        return nil
    }

    /// `<<~WORD`, `<<-WORD`, `<<WORD`, and their quoted forms: the end of the operator and word,
    /// and the state that starts on the next line. `list << item` and `class << self` have a
    /// space; without one, a bare word must be capitalized and not follow an operand (`1<<N`).
    static func rubyHeredocStart(_ c: [Character], at i: Int) -> (Int, SyntaxLineState)? {
        let n = c.count
        guard matches(c, i, ["<", "<"]), i == 0 || c[i - 1] != "<" else { return nil }
        var j = i + 2
        let indented = j < n && (c[j] == "~" || c[j] == "-")
        if indented {
            j += 1
        } else if i > 0, !c[i - 1].isWhitespace, !"(,=[{".contains(c[i - 1]) {
            return nil
        }
        guard j < n else { return nil }
        let word: String
        if "'\"`".contains(c[j]) {
            guard let close = c[(j + 1)...].firstIndex(of: c[j]), close > j + 1 else { return nil }
            word = String(c[(j + 1)..<close])
            j = close + 1
        } else {
            guard c[j].isLetter || c[j] == "_", indented || c[j].isUppercase else { return nil }
            let start = j
            while j < n, c[j].isLetter || isDigit(c[j]) || c[j] == "_" { j += 1 }
            word = String(c[start..<j])
        }
        return (j, .heredoc(terminator: word, indent: indented ? .whitespace : .none))
    }

    // MARK: - TOML

    /// The end of a `[table]` or `[[array.of.tables]]` header, when the line is one: nothing but
    /// a comment may follow, which tells it from a nested array's `[1, 2],` line.
    static func tomlHeaderEnd(_ c: [Character]) -> Int? {
        let n = c.count
        guard var i = c.firstIndex(where: { !$0.isWhitespace }), c[i] == "[" else { return nil }
        let brackets = i + 1 < n && c[i + 1] == "[" ? 2 : 1
        i += brackets
        let end = tomlKeyEnd(c, from: i)
        guard end > i, matches(c, end, [Character](repeating: "]", count: brackets)) else { return nil }
        let after = end + brackets
        let next = nextNonBlank(c, from: after)
        return next == nil || next == "#" ? after : nil
    }

    /// Where the dotted, possibly quoted key at `i` ends, and whether an `=` follows it.
    static func tomlKey(_ c: [Character], from i: Int) -> (end: Int, isKey: Bool) {
        var end = tomlKeyEnd(c, from: i)
        guard end > i, end < c.count, c[end] == "=" else { return (end, false) }
        while end > i && c[end - 1].isWhitespace { end -= 1 }
        return (end, true)
    }

    private static func tomlKeyEnd(_ c: [Character], from i: Int) -> Int {
        var j = i
        while j < c.count {
            if c[j] == "\"" || c[j] == "'" {
                let quote = c[j]
                var close = j + 1
                while close < c.count && c[close] != quote {
                    close += quote == "\"" && c[close] == "\\" ? 2 : 1
                }
                guard close < c.count else { return j }
                j = close + 1
            } else if c[j].isLetter || isDigit(c[j]) || c[j].isWhitespace || "_-.".contains(c[j]) {
                j += 1
            } else {
                break
            }
        }
        return j
    }

    /// Numbers, and dates and times (`1979-05-27T07:32:00-08:00`) as one token.
    static func scanTOMLNumber(_ c: [Character], from i: Int) -> Int {
        var j = i
        while j < c.count, c[j].isASCII, c[j].isLetter || isDigit(c[j]) || "_.:+-".contains(c[j]) { j += 1 }
        return j
    }

    // MARK: - Dockerfile

    /// Emits the instruction that starts the line (`RUN`, `ONBUILD COPY`, `FROM … AS`) and returns
    /// where general lexing resumes. Only uppercase, as everyone writes them: a continuation line
    /// may start with a command such as `add`.
    func dockerfileInstruction(_ c: [Character], emit: (Int, Int, SyntaxTokenKind) -> Void) -> Int {
        var i = 0
        while true {
            while i < c.count && c[i].isWhitespace { i += 1 }
            let start = i
            while i < c.count && c[i].isASCII && c[i].isUppercase { i += 1 }
            let word = String(c[start..<i])
            guard i == c.count || c[i].isWhitespace, Self.dockerInstructions.contains(word) else { return start }
            emit(start, i, .keyword)
            if word == "FROM" {
                // `FROM image AS name`, with the `AS` in either case.
                var j = i
                while j < c.count {
                    while j < c.count && c[j].isWhitespace { j += 1 }
                    let wordStart = j
                    while j < c.count && !c[j].isWhitespace { j += 1 }
                    if j - wordStart == 2, String(c[wordStart..<j]).lowercased() == "as" {
                        // The image before it is a name or a variable: nothing else to color.
                        emitDockerVariables(c, in: i..<wordStart, emit: emit)
                        emit(wordStart, j, .keyword)
                        return j
                    }
                }
            }
            // Only these take another instruction.
            guard word == "ONBUILD" || word == "HEALTHCHECK" else { return i }
        }
    }

    private static let dockerInstructions: Set<String> = [
        "ADD", "ARG", "CMD", "COPY", "ENTRYPOINT", "ENV", "EXPOSE", "FROM", "HEALTHCHECK", "LABEL",
        "MAINTAINER", "ONBUILD", "RUN", "SHELL", "STOPSIGNAL", "USER", "VOLUME", "WORKDIR",
    ]

    /// `$NAME` and `${NAME:-default}` between an instruction and the keyword after it.
    private func emitDockerVariables(_ c: [Character], in range: Range<Int>,
                                     emit: (Int, Int, SyntaxTokenKind) -> Void) {
        var i = range.lowerBound
        while i < range.upperBound {
            guard c[i] == "$" else {
                i += 1
                continue
            }
            let start = i
            i += 1
            if i < range.upperBound, c[i] == "{" {
                while i < range.upperBound && c[i] != "}" { i += 1 }
                i = min(i + 1, range.upperBound)
            } else {
                while i < range.upperBound, c[i].isLetter || Self.isDigit(c[i]) || c[i] == "_" { i += 1 }
            }
            if i > start + 1 { emit(start, i, .property) }
        }
    }

    // MARK: - Makefile

    /// Emits what starts a makefile line (a directive, an assigned variable, a rule's targets) and
    /// returns where general lexing resumes. Recipe lines, which start with a tab, have none.
    func makefileLineStart(_ c: [Character], emit: (Int, Int, SyntaxTokenKind) -> Void) -> Int {
        let n = c.count
        guard n > 0, c[0] != "\t", var i = c.firstIndex(where: { !$0.isWhitespace }) else { return 0 }
        // `export NAME = value`, `override define NAME`, `else ifeq (…)`.
        while true {
            var end = i
            while end < n && !c[end].isWhitespace && !"(:=\"'".contains(c[end]) { end += 1 }
            guard end == n || c[end].isWhitespace || c[end] == "(",
                  Self.makeDirectives.contains(String(c[i..<end])) else { break }
            emit(i, end, .keyword)
            // The rest of `ifeq "$(A)" "b=c"` or `include $(DEPS:.o=.d)` assigns nothing.
            guard Self.makeAssignmentPrefixes.contains(String(c[i..<end])),
                  let next = c[end...].firstIndex(where: { !$0.isWhitespace }) else { return end }
            // Only another condition follows make's `else`; anything else is a shell's.
            if c[end - 1] == "e", c[i] == "e", !Self.matches(c, next, ["i", "f"]) { return end }
            i = next
        }
        // The first `:` or `=` outside `$(…)` decides between a rule and an assignment.
        var j = i
        var depth = 0
        scan: while j < n {
            switch c[j] {
            case "(", "{": depth += 1
            case ")", "}": depth -= 1
            case "#" where depth == 0: return i
            case ":" where depth == 0, "=" where depth == 0: break scan
            default: break
            }
            j += 1
        }
        guard j < n else { return i }
        var end = j
        if c[j] == ":" {
            // `:=` and `::=` assign. A rule starts at the margin; an indented colon is likelier a
            // continued line's (`https://…`).
            var k = j
            while k < n && c[k] == ":" { k += 1 }
            if k == n || c[k] != "=", c[0].isWhitespace { return i }
        } else if end > i, "?+!".contains(c[end - 1]) {
            end -= 1
        }
        while end > i && c[end - 1].isWhitespace { end -= 1 }
        // `$(OBJS): deps` is colored by its reference instead.
        guard end > i, !c[i..<end].contains("$") else { return i }
        emit(i, end, .property)
        return end
    }

    private static let makeAssignmentPrefixes: Set<String> = ["else", "export", "override", "private"]

    private static let makeDirectives: Set<String> = [
        "-include", "define", "else", "endef", "endif", "export", "ifdef", "ifeq", "ifndef",
        "ifneq", "include", "override", "private", "sinclude", "undefine", "unexport", "vpath",
    ]

    /// `$(NAME)`, `${NAME}`, `$@`, and shell `$$name` as variables, or `$(` and the function name
    /// of `$(shell …)`, whose arguments are lexed as usual. The kind is nil for text to skip.
    static func makefileReference(_ c: [Character], at i: Int) -> (Int, SyntaxTokenKind?)? {
        let n = c.count
        guard i + 1 < n else { return nil }
        func nameEnd(_ start: Int) -> Int {
            var j = start
            while j < n, c[j].isLetter || isDigit(c[j]) || "_-.".contains(c[j]) { j += 1 }
            return j
        }
        switch c[i + 1] {
        case "$":
            var j = i + 2
            while j < n, c[j].isLetter || isDigit(c[j]) || c[j] == "_" { j += 1 }
            // An escaped dollar on its own (`$$(cmd)`) starts no reference of make's.
            return (j, j > i + 2 ? .property : nil)
        case "(", "{":
            let close: Character = c[i + 1] == "(" ? ")" : "}"
            let end = nameEnd(i + 2)
            guard end < n else { return nil }
            if c[end].isWhitespace, end > i + 2 { return (end, .keyword) }
            // `$(NAME)`, `$(@D)`, `$(SRC:.c=.o)`.
            var j = end
            while j < n, c[j] != close, c[j] != "$", c[j] != "(", !c[j].isWhitespace { j += 1 }
            return j < n && c[j] == close ? (j + 1, .property) : nil
        case "@", "<", "^", "+", "?", "*", "%", "|":
            return (i + 2, .property)
        default:
            return nil
        }
    }
}
