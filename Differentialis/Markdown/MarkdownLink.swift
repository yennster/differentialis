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

    /// The text shows a web address, on another site than the link goes to.
    var isMisleading: Bool {
        // Invisible characters could break up an address without the reader seeing it.
        let visible = String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint
        }))
        let site = Self.host(address)
        return visible.split { $0.isWhitespace || "()[]<>\"'“”‘’,;".contains($0) }.contains { word in
            let start = [word.range(of: "http://"), word.range(of: "https://")].compactMap { $0?.lowerBound }.min()
            if let start { return Self.host(String(word[start...])) != site || site == nil }
            guard word.hasPrefix("www.") else { return false }
            return Self.host("https://" + word) != site || site == nil
        }
    }

    private static func host(_ address: String) -> String? {
        guard var host = URL(string: address)?.host()?.lowercased() else { return nil }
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
