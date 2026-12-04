import Foundation

/// What the banner needs to know about a pending update, distilled from Sparkle's
/// `SUAppcastItem` (see `SparkleUpdater.swift`) so the UI layer never imports Sparkle directly.
struct AvailableUpdate: Equatable {
    /// How the appcast's `<description>` is written (Sparkle's `itemDescriptionFormat`).
    enum NotesFormat: Equatable {
        case html, markdown, plainText

        /// Sparkle's `sparkle:format` value; anything else, including none, means HTML.
        init(sparkleFormat: String?) {
            switch sparkleFormat?.lowercased() {
            case "markdown": self = .markdown
            case "plain-text": self = .plainText
            default: self = .html
            }
        }
    }

    let version: String     // marketing version, e.g. "0.2.0"
    let notes: String       // release-note text from the appcast (may be empty)
    let releaseURL: URL     // opened by the banner's "Notes" button
    /// One line for the banner, computed once: the first paragraph or list item of the notes,
    /// or a generic sentence when there is none.
    let summary: String

    /// Where the banner's "Notes" button goes when the appcast names no page for this release.
    static let releasesIndexURL = URL(string: "https://github.com/yennster/differentialis/releases")!

    init(version: String, notes: String, format: NotesFormat, releaseURL: URL) {
        self.version = version
        self.notes = notes
        self.releaseURL = releaseURL
        self.summary = Self.summary(of: notes, format: format)
    }

    /// The page the "Notes" button opens, most specific first: the appcast's `<link>`
    /// (Sparkle's `infoURL`, this release's GitHub page), then
    /// `<sparkle:fullReleaseNotesLink>` (the whole changelog), then
    /// `<sparkle:releaseNotesLink>` (a bare notes file meant for Sparkle's own web view), and
    /// only then the generic releases index.
    static func releaseURL(info: URL?, fullReleaseNotes: URL?, releaseNotes: URL?) -> URL {
        info ?? fullReleaseNotes ?? releaseNotes ?? releasesIndexURL
    }

    static let fallbackSummary = "A new version is ready to install."

    /// The first paragraph or list item of release notes as one line of plain text.
    /// Markdown (the CHANGELOG section `release.yml` embeds) loses headings, rules, block
    /// markers, emphasis, code spans, and link targets, and its hard-wrapped lines are joined.
    /// HTML loses headings, tags, and entities; source line breaks inside a block don't count.
    static func summary(of notes: String, format: NotesFormat) -> String {
        let uncommented = notes.replacing(/(?s)<!--.*?-->/, with: "")
        let line: String? = switch format {
        case .markdown: firstMarkdownBlock(uncommented)
        case .html: firstLine(of: plainText(fromHTML: uncommented))
        case .plainText: firstParagraph(of: uncommented)
        }
        return line ?? fallbackSummary
    }

    // MARK: - Helpers

    private static func collapsingWhitespace(_ s: String) -> String {
        s.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func firstLine(of text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = collapsingWhitespace(String(raw))
            if !line.isEmpty { return line }
        }
        return nil
    }

    private static func firstParagraph(of text: String) -> String? {
        var parts: [String] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !parts.isEmpty { break }
                continue
            }
            parts.append(line)
        }
        let joined = collapsingWhitespace(parts.joined(separator: " "))
        return joined.isEmpty ? nil : joined
    }

    /// Lines that never hold summary text: headings, thematic breaks/setext underlines, code
    /// fences, and table rows.
    private static func isSkippableMarkdown(_ line: String) -> Bool {
        line.hasPrefix("#") || line.hasPrefix("```") || line.hasPrefix("~~~") || line.hasPrefix("|")
            || line.wholeMatch(of: /([-*_=]\s*){3,}/) != nil
    }

    /// Removes a block marker (quote, bullet with optional task box, ordered-list number) and
    /// reports whether there was one, i.e. whether this line starts a new block.
    private static func strippingBlockMarker(_ line: inout String) -> Bool {
        var found = false
        while let quote = line.firstMatch(of: /^>\s?/) {
            line.removeSubrange(quote.range); found = true
        }
        if let bullet = line.firstMatch(of: /^[-*+](\s+(\[[ xX]\]\s+)?|$)/) {
            line.removeSubrange(bullet.range); found = true
        } else if let number = line.firstMatch(of: /^\d+[.)]\s+/) {
            line.removeSubrange(number.range); found = true
        }
        return found
    }

    private static func firstMarkdownBlock(_ text: String) -> String? {
        var parts: [String] = []
        var inFence = false
        func finish() -> String? {
            let joined = collapsingWhitespace(stripMarkdownInline(parts.joined(separator: " ")))
            parts.removeAll()
            return joined.isEmpty ? nil : joined
        }
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle() }
            if inFence || line.isEmpty || isSkippableMarkdown(line) {
                if !parts.isEmpty, let block = finish() { return block }
                continue
            }
            let startsBlock = strippingBlockMarker(&line)
            if startsBlock, !parts.isEmpty, let block = finish() { return block }
            parts.append(line)
        }
        return parts.isEmpty ? nil : finish()
    }

    /// Markdown links/images become their text; `**`, `__`, `*x*`, `_x_`, and backticks go.
    private static func stripMarkdownInline(_ line: String) -> String {
        line
            .replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
            .replacing("**", with: "")
            .replacing("__", with: "")
            .replacing("`", with: "")
            .replacing(/(^|[^\w*])\*([^*\s](?:[^*]*[^*\s])?)\*(?=[^\w*]|$)/) { "\($0.output.1)\($0.output.2)" }
            .replacing(/(^|[^\w_])_([^_\s](?:[^_]*[^_\s])?)_(?=[^\w_]|$)/) { "\($0.output.1)\($0.output.2)" }
    }

    /// Plain text from an HTML fragment, one block element per line. Headings and the contents
    /// of `<head>`, `<style>`, `<script>`, and `<title>` are dropped, like Markdown headings are.
    private static func plainText(fromHTML html: String) -> String {
        let s = html
            .replacing(/\s+/, with: " ")
            .replacing(/(?is)<(?:head|style|script|title)\b[^>]*>.*?<\/(?:head|style|script|title)\s*>/, with: "")
            .replacing(/(?is)<h[1-6]\b[^>]*>.*?<\/h[1-6]\s*>/, with: "\n")
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<\/?(p|div|li|ul|ol|dl|dt|dd|tr|table|blockquote|pre|section|article|body|html|hr)\b[^>]*>/, with: "\n")
            .replacing(/(?i)<\/?(td|th)\b[^>]*>/, with: " ")
            .replacing(/<[^>]*>/, with: "")
        return decodeEntities(s)
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "rarr": "→", "larr": "←", "middot": "·", "bull": "•",
    ]

    private static func decodeEntities(_ s: String) -> String {
        s.replacing(/&(#[0-9]+|#[xX][0-9A-Fa-f]+|[A-Za-z]+);/) { match in
            let name = String(match.output.1)
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16)
                    : UInt32(digits)
                if let value, let scalar = Unicode.Scalar(value) { return String(Character(scalar)) }
                return String(match.output.0)
            }
            return namedEntities[name] ?? String(match.output.0)
        }
    }
}
