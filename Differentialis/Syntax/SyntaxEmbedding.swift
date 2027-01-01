import Foundation

/// Code in another language inside a document: a Markdown fence, an HTML `<script>` or `<style>`.
/// `state` is that code's own multi-line state, apart from the document's around it.
struct EmbeddedSyntax: Hashable, Sendable {
    var language: SyntaxLanguage
    var state = SyntaxLineState.normal

    /// Tokens for the part of a line this code covers, at that line's offsets.
    mutating func tokenize(_ part: ArraySlice<Character>) -> [SyntaxToken] {
        var grammar = SyntaxGrammar.grammar(for: language)
        grammar.isEmbedded = true
        let offset = part.startIndex
        return grammar.tokenizeLine(Array(part), state: &state).map {
            SyntaxToken(range: ($0.range.lowerBound + offset)..<($0.range.upperBound + offset), kind: $0.kind)
        }
    }
}

/// An HTML element whose content isn't markup, while its start tag is being read.
struct RawTextElement: Hashable, Sendable {
    /// `script` or `style`.
    var name: String
    /// What its content is written in; nil for content that stays plain, such as a template.
    var language: SyntaxLanguage?
    /// The last attribute name read, lowercased, whose value comes next.
    var attribute = ""

    /// Nil unless `name` (lowercased) is such an element.
    init?(name: String) {
        switch name {
        case "script": language = .javaScript
        case "style": language = .css
        default: return nil
        }
        self.name = name
    }

    /// Takes the value of `attribute` into account: `type="application/json"`, `lang="ts"`.
    mutating func read(value: ArraySlice<Character>) {
        guard attribute == "type" || attribute == "lang" else { return }
        // A MIME type may have parameters: `text/javascript; charset=utf-8`.
        let value = String(value.prefix(64)).lowercased().prefix { $0 != ";" }
            .trimmingCharacters(in: .whitespaces)
        if attribute == "lang" {
            if let named = SyntaxLanguage(codeName: value),
               [.javaScript, .typeScript, .json, .css, .scss].contains(named) { language = named }
        } else if value.hasSuffix("json") || value == "importmap" || value == "speculationrules" {
            language = .json
        } else if value.hasSuffix("typescript") {
            language = .typeScript
        } else if value.hasSuffix("scss") || value.hasSuffix("less") {
            language = .scss
        } else if !value.isEmpty, value != "module", value != "text/css",
                  !["javascript", "ecmascript", "jscript", "babel", "jsx"].contains(where: value.contains) {
            language = nil   // `text/template`, `x-shader/x-vertex`, …
        }
    }
}

extension SyntaxLanguage {
    /// The language a Markdown fence's info string names: `swift`, `js {1,3}`, `rust,ignore`,
    /// `{.python .numberLines}`.
    init?(fenceInfo info: ArraySlice<Character>) {
        let word = info.drop { $0.isWhitespace || $0 == "{" || $0 == "." }
            .prefix { !$0.isWhitespace && !",{}:".contains($0) }
        guard word.count <= 32 else { return nil }
        self.init(codeName: String(word))
    }

    /// A language by a name people give it, or by a file extension.
    init?(codeName: String) {
        let name = codeName.lowercased()
        guard let language = Self.byCodeName[name] ?? Self.byExtension[name] else { return nil }
        self = language
    }

    /// Names that aren't file extensions. `console` and the like are left out: a transcript's
    /// output isn't shell, and an apostrophe in it would open a string.
    private static let byCodeName: [String: SyntaxLanguage] = [
        "javascript": .javaScript, "node": .javaScript, "typescript": .typeScript,
        "python": .python, "python3": .python, "py3": .python,
        "json5": .json, "jsonl": .json, "shell": .shell, "objc": .cFamily, "objective-c": .cFamily,
        "objectivec": .cFamily, "objective-c++": .cFamily, "objcpp": .cFamily,
        "rust": .rust, "golang": .go, "kotlin": .kotlin, "ruby": .ruby,
        "postgres": .sql, "postgresql": .sql, "mysql": .sql, "sqlite": .sql, "plsql": .sql,
        "docker": .dockerfile, "containerfile": .dockerfile, "make": .makefile, "makefile": .makefile,
        "udiff": .diff,
    ]
}

extension SyntaxLineState {
    /// The state after `line`, which is too long to color. Only what could end this state for the
    /// lines below is looked for: inlined minified code often ends on its own long line, `…</style>`.
    func skipping(_ line: String) -> SyntaxLineState {
        switch self {
        case .rawText(let element, _):
            guard let open = SyntaxGrammar.rawTextElement(after: line, startingIn: element) else { return .normal }
            // One that opened on this line had a `type` nobody read.
            return open.reopened ? .rawText(element: open.name, code: nil) : self
        case .fencedCode(let fence, let indent, var code?):
            code.state = code.state.skipping(line)
            return .fencedCode(fence: fence, indent: indent, code: code)
        case .diffHunk(let old, let new):
            return Self.diffHunk(old: old, new: new, after: line.first) ?? .normal
        default:
            return self
        }
    }

    /// Whether `skipping` has to read the line, rather than leave the state as it is.
    var readsLongLines: Bool {
        switch self {
        case .rawText, .diffHunk: return true
        case .fencedCode(_, _, let code): return code?.state.readsLongLines ?? false
        default: return false
        }
    }

    /// The state after a hunk line starting with `marker`, given the lines each side had left
    /// before it. Nil when such a line can't be in a hunk.
    static func diffHunk(old: Int, new: Int, after marker: Character?) -> SyntaxLineState? {
        let left: (old: Int, new: Int)
        switch marker {
        case "-": left = (old - 1, new)
        case "+": left = (old, new - 1)
        case " ", "\t", nil: left = (old - 1, new - 1)   // Some tools trim an empty line's space.
        case "\\": left = (old, new)                    // `\ No newline at end of file`
        default: return nil
        }
        return left.old > 0 || left.new > 0 ? .diffHunk(old: left.old, new: left.new) : .normal
    }
}

// MARK: - Diffs and patches

extension SyntaxGrammar {
    /// Unified diffs, with git's headers and merge (`@@@`) hunks. Added lines read as strings and
    /// removed ones as literals, which every theme colors apart.
    func diffLine(_ c: [Character], state: inout SyntaxLineState) -> [SyntaxToken] {
        func whole(_ kind: SyntaxTokenKind) -> [SyntaxToken] {
            c.isEmpty ? [] : [SyntaxToken(range: 0..<c.count, kind: kind)]
        }
        func starts(_ prefix: String) -> Bool { Self.matches(c, 0, Array(prefix)) }
        /// The line is `dashes` and nothing else but trailing whitespace.
        func isDashes(_ dashes: String) -> Bool {
            starts(dashes) && c[dashes.count...].allSatisfy(\.isWhitespace)
        }

        switch state {
        case .diffHunk(let old, let new):
            // Counting lines is what tells a removed `-- comment` from a `--- file` header.
            if let next = SyntaxLineState.diffHunk(old: old, new: new, after: c.first) {
                state = next
                switch c.first {
                case "+": return whole(.string)
                case "-": return whole(.literal)
                case "\\": return whole(.comment)
                default: return []
                }
            }
            state = .normal
        case .diffMergeHunk(let parents):
            // One marker column per parent. Nothing in the hunk starts with a letter or `@`.
            if c.isEmpty || " +-\\".contains(c[0]) {
                if c.first == "\\" { return whole(.comment) }
                let markers = c.prefix(parents)
                return markers.contains("+") ? whole(.string) : markers.contains("-") ? whole(.literal) : []
            }
            state = .normal
        case .diffMessage:
            // A commit message, and any notes after its `---`, whose `- item` lines remove nothing.
            // Only a file or hunk header ends it: prose can start with "diff " or be underlined
            // with dashes.
            guard starts("diff -") || starts("Index: ") || starts("--- ") && !isDashes("---")
                    || starts("@@") && Self.diffHunkHeader(c) != nil else {
                return isDashes("---") ? whole(.comment) : []
            }
            state = .normal
        default:
            break
        }

        if starts("@@"), let (end, next) = Self.diffHunkHeader(c) {
            state = next
            return [SyntaxToken(range: 0..<end, kind: .attribute)]
        }
        if Self.diffFileHeaders.contains(where: starts) { return whole(.heading) }
        if Self.diffNotes.contains(where: starts) { return whole(.comment) }
        // `git format-patch`: a message, `---`, the patch, then `-- ` and git's version.
        // Not in a Markdown fence, where `Description: x` is more likely an unmarked context line.
        if !isEmbedded, Self.diffMessageStarts.contains(where: starts) {
            state = .diffMessage
            return whole(.comment)
        }
        if isDashes("---") || isDashes("--") { return whole(.comment) }
        switch c.first {
        case "+", ">": return whole(.string)
        case "-", "<": return whole(.literal)
        default: return []
        }
    }

    private static let diffFileHeaders = ["diff ", "Index: ", "--- ", "+++ ", "*** "]
    /// First lines of mail, Mercurial, and Debian patches, which describe the change in prose.
    private static let diffMessageStarts = ["From ", "From: ", "Subject: ", "Description: ", "# HG changeset patch"]
    private static let diffNotes = [
        "index ", "old mode ", "new mode ", "new file mode ", "deleted file mode ", "similarity index ",
        "dissimilarity index ", "rename from ", "rename to ", "copy from ", "copy to ", "Binary files ",
        "GIT binary patch", "=====", "\\ ",
    ]

    /// `@@ -1,5 +1,6 @@` or, for a merge, `@@@ -1,5 -1,5 +1,6 @@@`: where it ends and the state of
    /// the hunk it starts.
    private static func diffHunkHeader(_ c: [Character]) -> (Int, SyntaxLineState)? {
        let signs = c.prefix { $0 == "@" }.count
        var ranges: [Int] = []
        var i = signs
        while i < c.count, c[i] != "@" {
            guard c[i] == "-" || c[i] == "+" else {
                guard c[i] == " " else { return nil }
                i += 1
                continue
            }
            let range = c[(i + 1)...].prefix { isDigit($0) || $0 == "," }
            let parts = range.split(separator: ",", omittingEmptySubsequences: false)
            guard !range.isEmpty, parts.count <= 2 else { return nil }
            // `-3` alone is one line.
            guard let count = parts.count == 2 ? Int(String(parts[1])) : 1 else { return nil }
            ranges.append(count)
            i = range.endIndex
        }
        guard ranges.count == signs, matches(c, i, Array(repeating: "@", count: signs)) else { return nil }
        if signs > 2 { return (i + signs, .diffMergeHunk(parents: signs - 1)) }
        let (old, new) = (ranges[0], ranges[1])
        return (i + signs, old > 0 || new > 0 ? .diffHunk(old: old, new: new) : .normal)
    }
}
