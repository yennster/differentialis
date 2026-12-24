import Foundation

/// Grammar data for each `SyntaxLanguage`. Word lists favor reserved words; contextual keywords
/// that are common identifiers (Swift `get`/`set`, Python `match`) are left out on purpose.
extension SyntaxGrammar {
    static func grammar(for language: SyntaxLanguage) -> SyntaxGrammar {
        switch language {
        case .swift: return swift
        case .javaScript: return javaScript
        case .typeScript: return typeScript
        case .python: return python
        case .json: return json
        case .yaml: return yaml
        case .markdown: return SyntaxGrammar(language: .markdown)
        case .shell: return shell
        case .cFamily: return cFamily
        case .rust: return rust
        case .go: return go
        case .java: return java
        case .kotlin: return kotlin
        case .ruby: return ruby
        case .sql: return sql
        case .html, .xml, .css, .scss, .diff: return SyntaxGrammar(language: language)
        case .toml: return toml
        case .dockerfile: return dockerfile
        case .makefile: return makefile
        }
    }

    private static let cStyleComments: (line: [[Character]], open: [Character], close: [Character]) =
        ([Array("//")], Array("/*"), Array("*/"))

    static let swift: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .swift)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.nestedBlockComments = true
        // Raw strings (`#"C:\"#`) end only at a quote followed by as many `#`s as opened them;
        // backslashes are literal unless followed by those `#`s (`\#(x)` interpolates).
        let rawStrings = (1...6).reversed().flatMap { count -> [StringRule] in
            let hashes = [Character](repeating: "#", count: count)
            return [
                StringRule(open: hashes + Array("\"\"\""), close: Array("\"\"\"") + hashes, escape: nil,
                           multiline: true, interpolation: ["\\"] + hashes + ["("]),
                StringRule(open: hashes + ["\""], close: ["\""] + hashes, escape: nil,
                           interpolation: ["\\"] + hashes + ["("]),
            ]
        }
        g.strings = rawStrings + [
            StringRule(open: Array("\"\"\""), close: Array("\"\"\""), multiline: true,
                       interpolation: Array("\\(")),
            StringRule(open: ["\""], close: ["\""], interpolation: Array("\\(")),
        ]
        g.keywords = [
            "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch",
            "class", "continue", "convenience", "default", "defer", "deinit", "didSet", "do",
            "else", "enum", "extension", "fallthrough", "fileprivate", "final", "for", "func",
            "guard", "if", "import", "in", "indirect", "init", "inout", "internal", "is", "lazy",
            "let", "mutating", "nonisolated", "nonmutating", "open", "operator", "override",
            "precedencegroup", "private", "protocol", "public", "repeat", "required", "rethrows",
            "return", "self", "some", "static", "struct", "subscript", "super", "switch", "throw",
            "throws", "try", "typealias", "unowned", "var", "weak", "where", "while", "willSet",
        ]
        g.literals = ["true", "false", "nil"]
        g.keywordsCanBeLabels = true
        g.capitalizedAreTypes = true
        g.atWords = .attribute
        g.hashWords = .anywhere
        return g
    }()

    private static let javaScriptKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
        "default", "delete", "do", "else", "export", "extends", "finally", "for", "function",
        "if", "import", "in", "instanceof", "let", "new", "return", "static", "super", "switch",
        "this", "throw", "try", "typeof", "var", "void", "while", "with", "yield",
    ]

    static let javaScript: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .javaScript)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [
            StringRule(open: ["`"], close: ["`"], multiline: true, interpolation: Array("${")),
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = javaScriptKeywords
        g.literals = ["true", "false", "null", "undefined", "NaN", "Infinity"]
        g.keywordsCanBeLabels = true
        g.regexLiterals = true
        g.capitalizedAreTypes = true
        g.atWords = .attribute
        g.identifierStart = ["_", "$"]
        g.identifierContinue = ["_", "$"]
        return g
    }()

    static let typeScript: SyntaxGrammar = {
        var g = javaScript
        g.language = .typeScript
        g.keywords.formUnion([
            "abstract", "as", "declare", "enum", "implements", "infer", "interface", "is", "keyof",
            "module", "namespace", "override", "private", "protected", "public", "readonly",
            "satisfies", "type", "unique",
        ])
        g.types = ["any", "bigint", "boolean", "never", "number", "object", "string", "symbol",
                   "unknown"]
        return g
    }()

    static let python: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .python)
        g.lineComments = [["#"]]
        g.strings = [
            StringRule(open: Array("\"\"\""), close: Array("\"\"\""), multiline: true),
            StringRule(open: Array("'''"), close: Array("'''"), multiline: true),
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del",
            "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
            "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while",
            "with", "yield",
        ]
        g.types = ["bool", "bytearray", "bytes", "complex", "dict", "float", "frozenset", "int",
                   "list", "object", "set", "str", "tuple"]
        g.literals = ["True", "False", "None"]
        g.capitalizedAreTypes = true
        g.atWords = .attribute
        return g
    }()

    static let json: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .json)
        // JSONC comments are harmless in plain JSON, where they never appear.
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [StringRule(open: ["\""], close: ["\""])]
        g.literals = ["true", "false", "null"]
        g.stringKeys = true
        return g
    }()

    static let yaml: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .yaml)
        g.lineComments = [["#"]]
        g.commentNeedsWordStart = true
        g.strings = [
            StringRule(open: ["\""], close: ["\""]),
            // '' inside a single-quoted scalar closes and reopens, which lexes the same.
            StringRule(open: ["'"], close: ["'"], escape: nil),
        ]
        g.literals = ["true", "false", "null"]
        g.caseInsensitiveLiterals = true
        g.identifierContinue = ["_", "-"]
        return g
    }()

    static let shell: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .shell)
        g.lineComments = [["#"]]
        g.commentNeedsWordStart = true
        // `#` starts a comment at the start of a word, and these metacharacters end words. Not
        // parentheses: `$(cmd)#x` is one word, and zsh glob flags read `(#i)`.
        g.commentWordBreaks = [";", "&", "|", "<", ">"]
        g.strings = [
            StringRule(open: ["\""], close: ["\""], multiline: true),
            StringRule(open: ["'"], close: ["'"], escape: nil, multiline: true),
        ]
        g.keywords = [
            "alias", "break", "case", "continue", "declare", "do", "done", "elif", "else", "esac",
            "eval", "exec", "exit", "export", "fi", "for", "function", "if", "in", "local",
            "readonly", "return", "select", "set", "shift", "source", "then", "trap", "unset",
            "until", "while",
        ]
        g.shellVariables = true
        g.heredocs = true
        // Flags, paths, and file names (`--done`, `bin/if.sh`) are one word, never keywords.
        g.identifierContinue = ["_", "-", ".", "/"]
        return g
    }()

    static let cFamily: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .cFamily)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            // C
            "auto", "break", "case", "const", "continue", "default", "do", "else", "enum",
            "extern", "for", "goto", "if", "inline", "register", "restrict", "return", "sizeof",
            "static", "struct", "switch", "typedef", "union", "volatile", "while",
            // C++
            "alignas", "alignof", "catch", "class", "co_await", "co_return", "co_yield",
            "consteval", "constexpr", "constinit", "const_cast", "decltype", "delete",
            "dynamic_cast", "explicit", "export", "friend", "mutable", "namespace", "new",
            "noexcept", "operator", "private", "protected", "public", "reinterpret_cast",
            "static_assert", "static_cast", "template", "this", "thread_local", "throw", "try",
            "typeid", "typename", "using", "virtual",
            // Objective-C
            "self", "super",
        ]
        g.types = [
            "void", "char", "short", "int", "long", "float", "double", "signed", "unsigned",
            "bool", "_Bool", "size_t", "ssize_t", "ptrdiff_t", "intptr_t", "uintptr_t",
            "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t",
            "uint64_t", "wchar_t", "char8_t", "char16_t", "char32_t",
            "id", "instancetype", "BOOL", "SEL", "Class", "IMP",
        ]
        g.literals = ["true", "false", "NULL", "nullptr", "nil", "Nil", "YES", "NO"]
        g.capitalizedAreTypes = true
        g.quoteDigitSeparators = true
        g.atWords = .keyword   // @interface, @property, @end
        g.hashWords = .lineStart
        return g
    }()

    static let rust: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .rust)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.nestedBlockComments = true
        // Raw strings: `r"…"`, `r#"…"#`, `br##"…"##`. Characters and lifetimes, which share the
        // single quote, are told apart in `rustQuoteOrAttribute`.
        let rawStrings = (0...6).reversed().flatMap { count -> [StringRule] in
            let hashes = [Character](repeating: "#", count: count)
            return ["r", "br", "cr"].map { prefix in
                StringRule(open: Array(prefix) + hashes + ["\""], close: ["\""] + hashes, escape: nil,
                           multiline: true)
            }
        }
        g.strings = rawStrings + ["b\"", "c\"", "\""].map {
            StringRule(open: Array($0), close: ["\""], multiline: true)
        }
        g.keywords = [
            "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
            "extern", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut",
            "pub", "ref", "return", "self", "static", "struct", "super", "trait", "type", "unsafe",
            "use", "where", "while", "yield",
        ]
        g.types = [
            "Self", "bool", "char", "str", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize",
            "u8", "u16", "u32", "u64", "u128", "usize",
        ]
        g.literals = ["true", "false"]
        g.capitalizedAreTypes = true
        return g
    }()

    static let go: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .go)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [
            StringRule(open: ["`"], close: ["`"], escape: nil, multiline: true),
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
            "for", "func", "go", "goto", "if", "import", "interface", "map", "package", "range",
            "return", "select", "struct", "switch", "type", "var",
        ]
        // Capitalized names are just exported in Go, so only the predeclared types are colored.
        g.types = [
            "any", "bool", "byte", "comparable", "complex64", "complex128", "error", "float32",
            "float64", "int", "int8", "int16", "int32", "int64", "rune", "string", "uint", "uint8",
            "uint16", "uint32", "uint64", "uintptr",
        ]
        g.literals = ["true", "false", "nil", "iota"]
        return g
    }()

    static let java: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .java)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [
            StringRule(open: Array("\"\"\""), close: Array("\"\"\""), multiline: true),
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            "abstract", "assert", "break", "case", "catch", "class", "const", "continue", "default",
            "do", "else", "enum", "extends", "final", "finally", "for", "goto", "if", "implements",
            "import", "instanceof", "interface", "native", "new", "package", "permits", "private",
            "protected", "public", "return", "sealed", "static", "strictfp", "super", "switch",
            "synchronized", "this", "throw", "throws", "transient", "try", "var", "volatile",
            "while", "yield",
        ]
        g.types = ["boolean", "byte", "char", "double", "float", "int", "long", "short", "void"]
        g.literals = ["true", "false", "null"]
        g.capitalizedAreTypes = true
        g.atWords = .attribute
        g.identifierStart = ["_", "$"]
        g.identifierContinue = ["_", "$"]
        return g
    }()

    static let kotlin: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .kotlin)
        g.lineComments = cStyleComments.line
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.nestedBlockComments = true
        g.strings = [
            StringRule(open: Array("\"\"\""), close: Array("\"\"\""), escape: nil, multiline: true,
                       interpolation: Array("${"), quotesBeforeClose: true),
            StringRule(open: ["\""], close: ["\""], interpolation: Array("${")),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            "abstract", "as", "break", "by", "catch", "class", "companion", "const", "constructor",
            "continue", "crossinline", "do", "else", "enum", "final", "finally", "for",
            "fun", "if", "import", "in", "infix", "init", "inline", "interface", "internal", "is",
            "lateinit", "noinline", "object", "open", "operator", "override", "package", "private",
            "protected", "public", "reified", "return", "sealed", "super", "suspend", "tailrec",
            "this", "throw", "try", "typealias", "val", "var", "vararg", "when", "where", "while",
        ]
        g.literals = ["true", "false", "null"]
        g.capitalizedAreTypes = true
        g.atWords = .attribute
        g.identifierQuote = "`"   // fun `it's a test name`()
        return g
    }()

    static let ruby: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .ruby)
        g.lineComments = [["#"]]
        // Quoted strings may span lines, but a stray quote (`?"`, `$'`) is likelier than one that
        // does, so they stay on their line. `%w[…]` and friends are read in `rubyToken`.
        g.strings = [
            StringRule(open: ["\""], close: ["\""], interpolation: Array("#{")),
            StringRule(open: ["`"], close: ["`"], interpolation: Array("#{")),
            StringRule(open: ["'"], close: ["'"]),
        ]
        g.keywords = [
            "alias", "and", "attr_accessor", "attr_reader", "attr_writer", "begin", "break", "case",
            "class", "def", "defined", "do", "else", "elsif", "end", "ensure", "extend", "for", "if",
            "in", "include", "module", "next", "not", "or", "private", "protected", "public", "raise",
            "redo", "require", "require_relative", "rescue", "retry", "return", "self", "super",
            "then", "undef", "unless", "until", "when", "while", "yield",
        ]
        g.literals = ["true", "false", "nil"]
        g.capitalizedAreTypes = true
        g.atWords = .property   // @instance and @@class variables
        g.regexLiterals = true
        g.heredocs = true
        return g
    }()

    static let sql: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .sql)
        g.lineComments = [Array("--")]
        g.blockCommentOpen = cStyleComments.open
        g.blockCommentClose = cStyleComments.close
        g.strings = [
            // '' closes and reopens, which lexes the same. Dialects disagree on backslashes, so
            // strings stay on their line rather than risk running on from `'C:\'` or `'it\'s'`.
            StringRule(open: ["'"], close: ["'"], escape: nil),
            StringRule(open: ["\""], close: ["\""], escape: nil),
        ]
        g.keywords = [
            "add", "all", "alter", "analyze", "and", "any", "as", "asc", "begin", "between", "by",
            "cascade", "case", "check", "collate", "column", "commit", "conflict", "constraint",
            "create", "cross", "database", "declare", "default", "delete", "desc", "distinct", "do",
            "drop", "else", "end", "except", "exec", "execute", "exists", "explain", "fetch", "for",
            "foreign", "from", "full", "function", "grant", "group", "having", "if", "ilike", "in",
            "index", "inner", "insert", "intersect", "into", "is", "join", "key", "language",
            "lateral", "left", "like", "limit", "materialized", "natural", "not", "nothing",
            "offset", "on", "or", "order", "outer", "over", "partition", "primary", "procedure",
            "recursive", "references", "replace", "restrict", "returning", "returns", "revoke",
            "right", "rollback", "schema", "select", "sequence", "set", "table", "temporary", "then",
            "to", "transaction", "trigger", "truncate", "union", "unique", "update", "using",
            "values", "view", "when", "where", "window", "with",
        ]
        g.types = [
            "bigint", "bigserial", "binary", "bit", "blob", "boolean", "bytea", "char", "date",
            "datetime", "decimal", "double", "float", "int", "integer", "interval", "json", "jsonb",
            "nchar", "numeric", "nvarchar", "real", "serial", "smallint", "text", "time",
            "timestamp", "timestamptz", "tinyint", "uuid", "varbinary", "varchar",
        ]
        g.literals = ["true", "false", "null"]
        g.caseInsensitiveLiterals = true
        g.caseInsensitiveWords = true
        g.atWords = .property   // T-SQL and MySQL variables
        g.identifierQuote = "`"
        return g
    }()

    static let toml: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .toml)
        g.lineComments = [["#"]]
        g.strings = [
            StringRule(open: Array("\"\"\""), close: Array("\"\"\""), multiline: true,
                       quotesBeforeClose: true),
            StringRule(open: Array("'''"), close: Array("'''"), escape: nil, multiline: true,
                       quotesBeforeClose: true),
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"], escape: nil),
        ]
        g.literals = ["true", "false", "inf", "nan"]
        g.identifierContinue = ["_", "-"]
        return g
    }()

    /// Instructions are read in `dockerfileInstruction`; the rest of the line is mostly shell.
    static let dockerfile: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .dockerfile)
        g.lineComments = [["#"]]
        g.commentNeedsWordStart = true
        g.strings = [
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"], escape: nil),
        ]
        g.shellVariables = true
        g.heredocs = true
        g.identifierContinue = ["_", "-", ".", "/"]
        return g
    }()

    /// Targets, assignments, and directives are read in `makefileLineStart`.
    static let makefile: SyntaxGrammar = {
        var g = SyntaxGrammar(language: .makefile)
        g.lineComments = [["#"]]
        g.commentNeedsWordStart = true
        g.strings = [
            StringRule(open: ["\""], close: ["\""]),
            StringRule(open: ["'"], close: ["'"], escape: nil),
        ]
        g.identifierContinue = ["_", "-", ".", "/"]
        return g
    }()
}
