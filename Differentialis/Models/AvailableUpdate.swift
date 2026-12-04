import Foundation

/// What the banner needs to know about a pending update, distilled from Sparkle's
/// `SUAppcastItem` (see `SparkleUpdater.swift`) so the UI layer never imports Sparkle directly.
struct AvailableUpdate: Equatable {
    let version: String     // marketing version, e.g. "0.2.0"
    let notes: String       // release-note text from the appcast (may be empty, Markdown, or HTML)
    let releaseURL: URL     // opened by the banner's "Notes" button

    /// Where the banner's "Notes" button goes when the appcast names no page for this release.
    static let releasesIndexURL = URL(string: "https://github.com/yennster/differentialis/releases")!

    init(version: String, notes: String, releaseURL: URL) {
        self.version = version
        self.notes = notes
        self.releaseURL = releaseURL
    }

    /// The page the "Notes" button opens, most specific first: the appcast's
    /// `<sparkle:fullReleaseNotesLink>`, then its `<link>` (Sparkle's `infoURL`), then
    /// `<sparkle:releaseNotesLink>`, and only then the generic releases index. The first two
    /// point at the release's GitHub page; a release-notes link is a bare notes file meant for
    /// Sparkle's own web view, so it comes after them.
    static func releaseURL(fullReleaseNotes: URL?, info: URL?, releaseNotes: URL?) -> URL {
        fullReleaseNotes ?? info ?? releaseNotes ?? releasesIndexURL
    }

    /// One line for the banner: the first meaningful line of the release notes, or a generic
    /// sentence when there are none.
    var summary: String { Self.summary(of: notes) }

    static let fallbackSummary = "A new version is ready to install."

    /// First meaningful line of release notes, which the appcast carries either as Markdown
    /// (the CHANGELOG section `release.yml` embeds) or as HTML. Headings, rules, list markers,
    /// emphasis, code spans, link targets, tags, and entities are removed.
    static func summary(of notes: String) -> String {
        let uncommented = notes.replacing(/(?s)<!--.*?-->/, with: "")
        let text = looksLikeHTML(uncommented) ? plainText(fromHTML: uncommented) : uncommented
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("---") || line.hasPrefix("***")
                || line.hasPrefix("===") { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                line.removeFirst(2)
            } else if let marker = line.firstMatch(of: /^\d+[.)]\s+/) {
                line.removeSubrange(marker.range)
            }
            line = stripMarkdownInline(line).trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line }
        }
        return fallbackSummary
    }

    // MARK: - Helpers

    private static func looksLikeHTML(_ s: String) -> Bool {
        s.contains(/<\/?[A-Za-z][A-Za-z0-9]*(\s[^>]*)?\/?>/)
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
            .replacing(/(?is)<(?:head|style|script|title)\b[^>]*>.*?<\/(?:head|style|script|title)\s*>/, with: "")
            .replacing(/(?is)<h[1-6]\b[^>]*>.*?<\/h[1-6]\s*>/, with: "\n")
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<\/?(p|div|li|ul|ol|tr|table|blockquote|pre|section|article|body|html)\b[^>]*>/, with: "\n")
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
