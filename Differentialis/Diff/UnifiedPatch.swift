import Foundation

/// Formats a two-way text comparison as a standard unified diff (`---` / `+++` / `@@`), the format
/// `git apply`, `patch`, and code review tools read.
///
/// The patch is always exact: it diffs the texts byte for byte (after decoding), whatever
/// line-matching options the view uses, because a patch that skips whitespace or case changes would
/// not apply. Lines split on LF only, as `diff` and git do, so a CR stays part of its line and a CRLF
/// file round-trips. A last line without a newline is followed by `\ No newline at end of file`.
enum UnifiedPatch {
    /// Unchanged lines kept around each change, as `diff -u` and `git diff` default to.
    static let defaultContext = 3

    /// How the two sides are named in the patch header.
    enum Header: Equatable {
        /// A git-style patch for one file in a repository: `diff --git a/<path> b/<path>`, with
        /// `a/` and `b/` prefixes so `git apply` (and `patch -p1`) can apply it from the
        /// repository's root. A nil path means that side is absent (`/dev/null`): the patch adds or
        /// deletes the file. Paths are relative to the repository root.
        ///
        /// `oldMode` and `newMode` are git's octal file modes (`100755` for an executable,
        /// `120000` for a symbolic link); nil when unknown.
        case git(oldPath: String?, newPath: String?, oldMode: String? = nil, newMode: String? = nil)
        /// A plain `diff -u` header with these labels on the `---` and `+++` lines, for files
        /// outside a repository and pasted text.
        case plain(oldLabel: String, newLabel: String)
    }

    /// One line of a text, without its terminator.
    struct Line: Hashable {
        var text: Substring
        /// False only for a final line that doesn't end with a newline.
        var hasNewline: Bool

        /// Byte equality. `Substring ==` treats canonically equivalent text as equal ("é" as one
        /// scalar or as "e" plus a combining accent), which would drop real changes from the patch.
        static func == (lhs: Line, rhs: Line) -> Bool {
            lhs.hasNewline == rhs.hasNewline && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    /// An ordinary, non-executable file.
    private static let defaultMode = "100644"

    /// One `@@` block: 0-based line offsets and counts on each side, and its formatted body lines.
    struct Hunk: Equatable {
        var oldStart: Int
        var oldCount: Int
        var newStart: Int
        var newCount: Int
        var body: [String]

        /// The `@@ -l,s +l,s @@` line. An empty range names the line before it (0 at the top), and
        /// a count of 1 is left out, as `diff -u` writes them.
        var header: String {
            "@@ -\(Self.range(oldStart, oldCount)) +\(Self.range(newStart, newCount)) @@"
        }

        private static func range(_ start: Int, _ count: Int) -> String {
            switch count {
            case 0: return "\(start),0"
            case 1: return "\(start + 1)"
            default: return "\(start + 1),\(count)"
            }
        }

        /// Whether the hunk covers 1-based line `line` on the old (A) or new (B) side. An empty
        /// side covers the line it sits after, so a pure insertion is found from the line above it.
        func contains(oldLine: Int?, newLine: Int?) -> Bool {
            if let oldLine, Self.covers(start: oldStart, count: oldCount, line: oldLine) { return true }
            if let newLine, Self.covers(start: newStart, count: newCount, line: newLine) { return true }
            return false
        }

        private static func covers(start: Int, count: Int, line: Int) -> Bool {
            count == 0 ? line == start : (start + 1...start + count).contains(line)
        }
    }

    /// Splits text into lines on LF, keeping CRs. Empty text has no lines.
    static func lines(_ text: String) -> [Line] {
        var result: [Line] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            // Search the UTF-8 view: a "\r\n" pair is one Character, so a Character search for
            // "\n" would miss every CRLF line ending.
            if let newline = rest.utf8.firstIndex(of: UInt8(ascii: "\n")) {
                result.append(Line(text: rest[..<newline], hasNewline: true))
                rest = rest[rest.utf8.index(after: newline)...]
            } else {
                result.append(Line(text: rest, hasNewline: false))
                rest = rest[rest.endIndex...]
            }
        }
        return result
    }

    /// The hunks that turn `old` into `new`, each with up to `context` unchanged lines around its
    /// changes. Changes closer together than twice the context share a hunk, as in `diff -u`.
    static func hunks(_ old: String, _ new: String, context: Int = defaultContext) -> [Hunk] {
        let a = lines(old), b = lines(new)
        let edits = ChangeSlider.slide(myersDiff(a, b), a, b, text: \.text)
        let context = max(0, context)

        // Each edit with the 0-based line positions on both sides it sits at.
        struct Step { let edit: Edit; let oldIndex: Int; let newIndex: Int }
        var steps: [Step] = []
        steps.reserveCapacity(edits.count)
        var oldIndex = 0, newIndex = 0
        for edit in edits {
            steps.append(Step(edit: edit, oldIndex: oldIndex, newIndex: newIndex))
            switch edit {
            case .equal: oldIndex += 1; newIndex += 1
            case .delete: oldIndex += 1
            case .insert: newIndex += 1
            }
        }

        // Group change positions into hunk spans over `steps`, joined when the unchanged run
        // between them is short enough that their context would touch or overlap.
        var spans: [Range<Int>] = []
        var lastChange: Int?
        var spanStart = 0
        for (index, step) in steps.enumerated() {
            if case .equal = step.edit { continue }
            if let previous = lastChange {
                if index - previous - 1 > 2 * context {
                    spans.append(spanStart..<previous + 1)
                    spanStart = index
                }
            } else {
                spanStart = index
            }
            lastChange = index
        }
        if let lastChange { spans.append(spanStart..<lastChange + 1) }

        func formatted(_ marker: Character, _ line: Line) -> [String] {
            let text = String(marker) + line.text
            return line.hasNewline ? [text] : [text, "\\ No newline at end of file"]
        }

        return spans.map { span in
            let lower = max(0, span.lowerBound - context)
            let upper = min(steps.count, span.upperBound + context)
            var body: [String] = []
            var oldCount = 0, newCount = 0
            for step in steps[lower..<upper] {
                switch step.edit {
                case .equal(let i, _):
                    body += formatted(" ", a[i]); oldCount += 1; newCount += 1
                case .delete(let i):
                    body += formatted("-", a[i]); oldCount += 1
                case .insert(let j):
                    body += formatted("+", b[j]); newCount += 1
                }
            }
            let first = steps[lower]
            // An empty side's start is the line before the hunk, which is its 0-based index.
            return Hunk(oldStart: first.oldIndex, oldCount: oldCount,
                        newStart: first.newIndex, newCount: newCount, body: body)
        }
    }

    /// The complete patch, or an empty string when the texts are identical. `onlyHunkCovering`
    /// keeps just the hunk that covers that 1-based line on either side (the current change), which
    /// still applies on its own; it yields an empty string when no hunk covers it.
    static func format(_ old: String, _ new: String, header: Header,
                       context: Int = defaultContext,
                       onlyHunkCovering line: (old: Int?, new: Int?)? = nil) -> String {
        if replacesFile(header), case let .git(oldPath?, newPath?, oldMode, newMode) = header {
            // A file that became a link (or back): git can't edit one into the other, so like
            // `git diff` this deletes the old one and adds the new. One hunk can't stand alone.
            return format(old, "", header: .git(oldPath: oldPath, newPath: nil, oldMode: oldMode), context: context)
                + format("", new, header: .git(oldPath: nil, newPath: newPath, newMode: newMode), context: context)
        }
        var header = header
        if line != nil, case let .git(oldPath?, newPath?, _, _) = header {
            // One change of an edited file doesn't bring its permission change along.
            header = .git(oldPath: oldPath, newPath: newPath)
        }
        var hunks = hunks(old, new, context: context)
        if let line {
            hunks = hunks.filter { $0.contains(oldLine: line.old, newLine: line.new) }.prefix(1).map { $0 }
        }
        guard !hunks.isEmpty else {
            // An added or deleted empty file, or a rename or new permissions with no edits, is still a
            // change git can apply: its extended header lines alone describe it, with no ---/+++ lines.
            guard line == nil, case let .git(oldPath, newPath, oldMode, newMode) = header,
                  oldPath != newPath || modeChange(oldMode, newMode) != nil else { return "" }
            return headerLines(header).filter { !$0.hasPrefix("--- ") && !$0.hasPrefix("+++ ") }
                .joined(separator: "\n") + "\n"
        }
        var out = headerLines(header)
        for hunk in hunks {
            out.append(hunk.header)
            out += hunk.body
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Whether the sides are different kinds of entry (a file that became a link, or back), which a
    /// patch writes as a deletion and an addition of the whole contents.
    static func replacesFile(_ header: Header) -> Bool {
        guard case let .git(_?, _?, oldMode?, newMode?) = header else { return false }
        return oldMode.prefix(3) != newMode.prefix(3)
    }

    /// The modes on each side when both are known and differ.
    private static func modeChange(_ old: String?, _ new: String?) -> (old: String, new: String)? {
        guard let old, let new, old != new else { return nil }
        return (old, new)
    }

    private static func headerLines(_ header: Header) -> [String] {
        switch header {
        case let .plain(oldLabel, newLabel):
            return ["--- " + fileName(oldLabel), "+++ " + fileName(newLabel)]
        case let .git(oldPath, newPath, oldMode, newMode):
            // git requires a name on both sides of the `diff --git` line, even for an added or
            // deleted file; it uses the side that exists.
            let oldName = oldPath ?? newPath ?? "file"
            let newName = newPath ?? oldPath ?? "file"
            var lines = ["diff --git " + quoted("a/" + oldName) + " " + quoted("b/" + newName)]
            if oldPath == nil {
                lines.append("new file mode \(newMode ?? defaultMode)")
            } else if newPath == nil {
                lines.append("deleted file mode \(oldMode ?? defaultMode)")
            } else if let modes = modeChange(oldMode, newMode) {
                lines += ["old mode \(modes.old)", "new mode \(modes.new)"]
            }
            if oldPath != nil, newPath != nil, oldName != newName {
                lines += ["rename from " + quoted(oldName), "rename to " + quoted(newName)]
            }
            lines.append("--- " + (oldPath == nil ? "/dev/null" : fileName("a/" + oldName)))
            lines.append("+++ " + (newPath == nil ? "/dev/null" : fileName("b/" + newName)))
            return lines
        }
    }

    /// A name for a `---` / `+++` line. Like git, a name with a space ends with a tab, which is
    /// where GNU `patch` stops reading it (without one, it would stop at the first space).
    static func fileName(_ path: String) -> String {
        let name = quoted(path)
        return name.contains(" ") ? name + "\t" : name
    }

    /// Quotes a path the way git does when it holds a character that would break the header
    /// (a control character, `"` or `\`): in double quotes with C escapes. Other paths, including
    /// those with spaces or non-ASCII letters, are written as they are, which git also reads.
    static func quoted(_ path: String) -> String {
        let needsQuoting = path.unicodeScalars.contains { $0.value < 0x20 || $0 == "\"" || $0 == "\\" || $0.value == 0x7F }
        guard needsQuoting else { return path }
        var bytes: [UInt8] = [UInt8(ascii: "\"")]
        func escape(_ text: String) { bytes += Array(text.utf8) }
        for byte in path.utf8 {
            switch byte {
            case UInt8(ascii: "\""): escape("\\\"")
            case UInt8(ascii: "\\"): escape("\\\\")
            case 0x07: escape("\\a")
            case 0x08: escape("\\b")
            case 0x09: escape("\\t")
            case 0x0A: escape("\\n")
            case 0x0B: escape("\\v")
            case 0x0C: escape("\\f")
            case 0x0D: escape("\\r")
            case 0..<0x20, 0x7F:
                let octal = String(byte, radix: 8)
                escape("\\" + String(repeating: "0", count: 3 - octal.count) + octal)
            default: bytes.append(byte)   // includes UTF-8 bytes of non-ASCII letters, which git reads as they are
            }
        }
        bytes.append(UInt8(ascii: "\""))
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Decodes a side's bytes for a patch. Unlike the view's decoding, valid UTF-8 keeps a leading
    /// byte order mark, so a patch touching the first line of a BOM file still applies.
    /// Nil for anything that isn't UTF-8 (Latin-1, UTF-16): the patch is UTF-8 text, so the
    /// re-encoded lines would never match the file's bytes and the patch couldn't apply.
    static func text(from data: Data) -> String? {
        String(validating: data, as: UTF8.self)
    }

    /// Converts a 1-based line number as the diff view counts lines (`LineDiff.split`: LF, CRLF,
    /// and a lone CR each end a line) to the patch's numbering, where only LF ends a line.
    static func patchLine(forViewLine viewLine: Int, in text: String) -> Int {
        var viewLines = 1, patchLines = 1
        var bytes = text.utf8.makeIterator()
        var pending = bytes.next()
        while viewLines < viewLine, let byte = pending {
            pending = bytes.next()
            if byte == UInt8(ascii: "\n") {
                viewLines += 1; patchLines += 1
            } else if byte == UInt8(ascii: "\r") {
                viewLines += 1
                // CRLF ends one line in both numberings.
                if pending == UInt8(ascii: "\n") { patchLines += 1; pending = bytes.next() }
            }
        }
        return patchLines
    }
}
