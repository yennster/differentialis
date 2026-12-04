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
    let releaseURL: URL     // opened by the banner's "Notes" button
    /// One line for the banner, computed once from the appcast's release notes (see
    /// `summary(of:format:)`), or a generic sentence when there are none.
    let summary: String

    /// Where the banner's "Notes" button goes when the appcast names no page for this release.
    static let releasesIndexURL = URL(string: "https://github.com/yennster/differentialis/releases")!

    init(version: String, notes: String, format: NotesFormat, releaseURL: URL) {
        self.version = version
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

    /// Characters of release notes considered for the summary.
    static let maxNotesLength = 4_000

    /// The first paragraph or list item of release notes as one line of plain text.
    /// Markdown (the CHANGELOG section `release.yml` embeds) loses headings, rules, block
    /// markers, emphasis, code spans, and link targets, and its hard-wrapped lines are joined.
    /// HTML loses headings, tags, and entities; source line breaks inside a block don't count.
    static func summary(of notes: String, format: NotesFormat) -> String {
        // Only the opening of the notes matters, and a cap keeps the regex passes cheap on the
        // main actor however long a release's notes get.
        let head = String(notes.prefix(maxNotesLength))
        let uncommented = head.replacing(/(?s)<!--.*?-->/, with: "")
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

    private static func isHeading(_ line: String) -> Bool {
        line.firstMatch(of: /^#{1,6}(\s|$)/) != nil
    }

    /// A thematic break (`---`, `***`, `___`) or setext underline (`===`, `---`).
    private static func isRule(_ line: String) -> Bool {
        line.wholeMatch(of: /([-*_=]\s*){3,}/) != nil
    }

    /// Removes a block marker (quote, bullet with optional task box, ordered-list number) and
    /// reports whether the line starts a list item.
    private static func strippingBlockMarker(_ line: inout String) -> (marker: Bool, listItem: Bool) {
        var marker = false
        while let quote = line.firstMatch(of: /^>\s?/) {
            line.removeSubrange(quote.range); marker = true
        }
        if let bullet = line.firstMatch(of: /^[-*+](\s+(\[[ xX]\]\s+)?|$)/) {
            line.removeSubrange(bullet.range); return (true, true)
        } else if let number = line.firstMatch(of: /^\d+[.)]\s+/) {
            line.removeSubrange(number.range); return (true, true)
        }
        return (marker, false)
    }

    /// The summary of Markdown notes: the first list item if there is one (a CHANGELOG section
    /// may open with intro prose that only makes sense above its list), else the first
    /// paragraph. Hard-wrapped lines are joined. An item that opens with a bold sentence
    /// (`**Copy as patch.** In a text…`, the CHANGELOG's style) is summarized by that sentence.
    private static func firstMarkdownBlock(_ text: String) -> String? {
        var parts: [String] = []
        var partsAreListItem = false
        var firstParagraph: String?
        var fence: Substring?

        /// Ends the current block; returns its summary if it is a list item.
        func finish() -> String? {
            defer { parts.removeAll() }
            guard let summary = blockSummary(parts.joined(separator: " ")) else { return nil }
            if partsAreListItem { return summary }
            if firstParagraph == nil { firstParagraph = summary }
            return nil
        }

        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = line.prefix(3)
                if fence == nil { fence = marker } else if fence == marker { fence = nil }
                if let item = finish() { return item }
                continue
            }
            if fence != nil { continue }
            if isRule(line), !partsAreListItem, !parts.isEmpty {
                parts.removeAll()   // setext underline: the lines above were a heading
                continue
            }
            if line.isEmpty || isHeading(line) || isRule(line) || line.hasPrefix("|") {
                if let item = finish() { return item }
                continue
            }
            let (marker, listItem) = strippingBlockMarker(&line)
            if marker || parts.isEmpty {
                if let item = finish() { return item }
                partsAreListItem = listItem
            }
            parts.append(line)
        }
        return finish() ?? firstParagraph
    }

    private static func blockSummary(_ block: String) -> String? {
        var text = block
        if let lead = block.firstMatch(of: /^\*\*([^*]+?[.!?])\*\*(\s|$)/) {
            text = String(lead.output.1)
        }
        let summary = collapsingWhitespace(stripMarkdownInline(text))
        return summary.isEmpty ? nil : summary
    }

    /// Code spans keep their contents verbatim; links and images become their text; `**`,
    /// `__`, `*x*`, and `_x_` emphasis goes.
    private static func stripMarkdownInline(_ line: String) -> String {
        var spans: [String] = []
        let protected = line.replacing(/(`+)(.+?)\1/) { match in
            spans.append(String(match.output.2).trimmingCharacters(in: .whitespaces))
            return "\u{E000}\(spans.count - 1)\u{E001}"
        }
        let stripped = protected
            .replacing(/!?\[([^\[\]]*)\]\([^)\s]*\)/) { String($0.output.1) }
            .replacing("**", with: "")
            .replacing("__", with: "")
            .replacing(/(^|[^\w*])\*([^*\s](?:[^*]*[^*\s])?)\*(?=[^\w*]|$)/) { "\($0.output.1)\($0.output.2)" }
            .replacing(/(^|[^\w_])_([^_\s](?:[^_]*[^_\s])?)_(?=[^\w_]|$)/) { "\($0.output.1)\($0.output.2)" }
        return stripped.replacing(/\x{E000}(\d+)\x{E001}/) { match in
            Int(match.output.1).flatMap { spans.indices.contains($0) ? spans[$0] : nil } ?? ""
        }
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
                if let value, value >= 0x20, let scalar = Unicode.Scalar(value) {
                    return String(Character(scalar))
                }
                return String(match.output.0)
            }
            return namedEntities[name] ?? String(match.output.0)
        }
    }
}
