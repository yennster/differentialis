import Foundation

/// A link as the reader sees it. A document can come from anyone, so what a link says isn't trusted.
struct MarkdownLink: Hashable, Sendable {
    var text: String
    var address: String

    /// Where a click goes. A link that runs a script, opens a local file, or starts another app stays
    /// plain text.
    static func openable(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    /// The link is part of an address that goes on in the text or links beside it, on another site.
    var isInMisleadingAddress = false

    /// The text shows a web address, on another site than the link goes to.
    var isMisleading: Bool {
        isInMisleadingAddress || text.split(whereSeparator: Self.endsWord).contains { isMisleading(besides: $0) }
    }

    func isMisleading(besides word: Substring) -> Bool {
        guard let shown = Self.shownSite(word) else { return false }
        return shown != URL(string: address)?.host().map(Self.site)
    }

    static func endsWord(_ character: Character) -> Bool {
        character.isWhitespace || "()[]<>\"'“”‘’,;".contains(character)
    }

    /// The site of the web address a word shows a reader.
    private static func shownSite(_ word: Substring) -> String? {
        guard word.utf8.count >= 4, word.contains("/") || word.contains(".") else { return nil }
        // Invisible characters could break up an address without the reader seeing it.
        let visible = String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint
        }))
        let schemes = [visible.range(of: "http://"), visible.range(of: "https://")].compactMap { $0?.upperBound }
        var start = schemes.min()
        var search = visible.startIndex
        while start == nil, let range = visible.range(of: "www.", range: search..<visible.endIndex) {
            let isStart = range.lowerBound == visible.startIndex
                || !visible[visible.index(before: range.lowerBound)].isLetter
                && !visible[visible.index(before: range.lowerBound)].isNumber
            if isStart { start = range.lowerBound }
            search = range.upperBound
        }
        guard let start else { return nil }
        let authority = visible[start...].prefix { !"/?#\\".contains($0) }
        let host = authority[(authority.lastIndex(of: "@").map(authority.index(after:)) ?? authority.startIndex)...]
            .prefix { $0.isLetter || $0.isNumber || "-._".contains($0) }
        return host.isEmpty ? nil : site(String(host))
    }

    private static func site(_ host: String) -> String {
        var host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Lines saying where links go: misleading ones first, and how many there wasn't room for.
    static func summary(_ links: [MarkdownLink], limit: Int = 6) -> String {
        func cut(_ text: String, _ length: Int) -> String {
            text.count > length ? text.prefix(length) + "…" : text
        }
        let ordered = links.filter(\.isMisleading) + links.filter { !$0.isMisleading }
        var lines = ordered.prefix(limit).map { link in
            let address = cut(link.address, 200)
            if link.text == link.address || link.text.isEmpty { return address }
            let text = cut(link.text.split(whereSeparator: \.isWhitespace).joined(separator: " "), 60)
            return "\(text) → \(address)"
        }
        if ordered.count > limit { lines.append("and \(ordered.count - limit) more") }
        return lines.joined(separator: "\n")
    }
}
