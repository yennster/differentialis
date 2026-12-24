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

    /// The text is itself a web address, on another site than the link goes to.
    var isMisleading: Bool {
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isAddress = shown.hasPrefix("http://") || shown.hasPrefix("https://")
        guard isAddress || shown.hasPrefix("www.") else { return false }
        guard let host = Self.host(isAddress ? shown : "https://" + shown) else { return true }
        return host != Self.host(address)
    }

    private static func host(_ address: String) -> String? {
        let word = address.prefix { !$0.isWhitespace }
        guard let host = URL(string: String(word))?.host()?.lowercased() else { return nil }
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
