import Foundation

/// A named regular expression whose matches don't count as differences: timestamps, UUIDs,
/// addresses, comments. Text a filter matches is left out of the line-matching keys (and out of
/// a changed line's highlights), but it is still shown, so nothing is hidden silently.
struct TextFilter: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// Read as a noun phrase in "ignoring …", e.g. "UUIDs".
    var name: String
    /// An ICU regular expression, matched within one line at a time.
    var pattern: String
    var isEnabled: Bool

    init(id: String = UUID().uuidString, name: String, pattern: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey { case id, name, pattern, isEnabled }

    /// Only `pattern` is required, so a stored filter missing a field still loads instead of
    /// taking the whole list with it.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pattern = try container.decode(String.self, forKey: .pattern)
        // Without a stored id, one made from the pattern, so it stays the same on every decode.
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "custom.pattern.\(pattern)"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? pattern
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
    }

    /// The name, or the pattern when the name is blank.
    var displayName: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? pattern : name
    }

    /// Built-ins can be turned on and off but not edited or removed.
    var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }

    /// Filters offered from the start, all off until turned on. Each matches within one line, so
    /// they are deliberately narrow: a filter that eats real code would hide real changes.
    /// Whitespace runs are anchored at their start (`(?<!\s)`), so a long run of spaces costs one
    /// pass rather than one per space.
    static let builtIns: [TextFilter] = [
        TextFilter(id: "builtin.isoTimestamp", name: "ISO 8601 timestamps",
                   pattern: #"(?<!\d)(?<!\d-)\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}(?::?\d{2})?(?!\d))?"#,
                   isEnabled: false),
        TextFilter(id: "builtin.uuid", name: "UUIDs",
                   pattern: #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#,
                   isEnabled: false),
        // Nine or more digits: 64-bit pointers, not hex constants such as 0xFF or 0xFFFFFFFF.
        TextFilter(id: "builtin.hexAddress", name: "memory addresses (0x…)",
                   pattern: #"\b0x[0-9A-Fa-f]{9,16}\b"#,
                   isEnabled: false),
        // `//` not preceded by ":" or "/" so URLs (https://…, file:///…) aren't taken for
        // comments. The whitespace before a trailing comment goes with it, so "x = 1 // a" matches
        // "x = 1". A /* */ comment is matched only when it closes on the same line.
        TextFilter(id: "builtin.slashComment", name: "// comments",
                   pattern: #"(?<!\s)\s*(?<![:/])//.*$|/\*.*?\*/"#,
                   isEnabled: false),
        // "#" followed by whitespace or the line's end: a whole-line comment (but not a spaced-out
        // C preprocessor directive such as "#  define"), or a trailing one after whitespace. So
        // shebangs, #define, Swift macros (#expect), Rust attributes (#[…]), "##" headings,
        // "color: #fff", and "a#b" all stay.
        TextFilter(id: "builtin.hashComment", name: "# comments",
                   pattern: #"^\s*#(?=\s|$)(?!\s*(?:include|import|define|undef|if|ifdef|ifndef|elif|else|endif|pragma|error|warning|line)\b).*$|(?<!\s)\s+#(?=\s|$).*$"#,
                   isEnabled: false),
    ]

    /// Why `pattern` can't be used, or nil when it compiles.
    static func validationError(for pattern: String) -> String? {
        if pattern.isEmpty { return "Enter a regular expression." }
        do {
            _ = try NSRegularExpression(pattern: pattern)
            return nil
        } catch {
            return "Not a valid regular expression."
        }
    }

    // MARK: Storage

    /// The `UserDefaults` key holding the filter list as JSON.
    static let storageKey = "textFilters"

    /// Decodes a stored list, adding any built-in it lacks (one added in a later version) in the
    /// built-ins' order and keeping each stored built-in's on/off state. Unreadable or empty
    /// storage yields the built-ins.
    static func decode(_ stored: String) -> [TextFilter] {
        // Entry by entry, so one unreadable filter doesn't drop the others.
        let decoded = stored.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode([Lenient].self, from: $0) }?
            .compactMap(\.filter) ?? []
        var result: [TextFilter] = builtIns.map { builtIn in
            guard let saved = decoded.first(where: { $0.id == builtIn.id }) else { return builtIn }
            var filter = builtIn
            filter.isEnabled = saved.isEnabled
            return filter
        }
        var seen = Set(result.map(\.id))
        for filter in decoded where !seen.contains(filter.id) {
            seen.insert(filter.id)
            result.append(filter)
        }
        return result
    }

    private struct Lenient: Decodable {
        let filter: TextFilter?
        init(from decoder: Decoder) throws { filter = try? TextFilter(from: decoder) }
    }

    static func encode(_ filters: [TextFilter]) -> String {
        guard let data = try? JSONEncoder().encode(filters) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The enabled, valid filters of a list, compiled once. Equal when the same patterns (and names,
/// which the summary uses) are active, so it can sit in `LineMatchOptions` and load keys.
struct TextFilterSet: Hashable, Sendable {
    let patterns: [String]
    let names: [String]
    private let compiled: CompiledPatterns

    static let empty = TextFilterSet([])

    /// Lines longer than this (in UTF-16 units) aren't filtered: a user's pattern can backtrack
    /// badly, and NSRegularExpression has no time limit. Such lines compare as they are.
    static let maxLineLength = 20_000

    /// Keeps the filters that are on and compile; the rest are skipped.
    init(_ filters: [TextFilter]) {
        var patterns: [String] = [], names: [String] = [], regexes: [NSRegularExpression] = []
        for filter in filters where filter.isEnabled {
            guard let regex = try? NSRegularExpression(pattern: filter.pattern) else { continue }
            patterns.append(filter.pattern)
            names.append(filter.displayName)
            regexes.append(regex)
        }
        self.patterns = patterns
        self.names = names
        compiled = CompiledPatterns(regexes)
    }

    var isEmpty: Bool { patterns.isEmpty }

    static func == (lhs: TextFilterSet, rhs: TextFilterSet) -> Bool {
        lhs.patterns == rhs.patterns && lhs.names == rhs.names
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(patterns)
        hasher.combine(names)
    }

    /// The non-empty spans any filter matches in `line`, sorted and merged where they overlap or
    /// touch. Each filter searches the original line, so the order of filters doesn't matter.
    func matches(in line: String) -> [Range<String.Index>] {
        guard !isEmpty, !line.isEmpty, line.utf16.count <= Self.maxLineLength else { return [] }
        let whole = NSRange(line.startIndex..., in: line)
        let text = line as NSString
        var spans: [Range<String.Index>] = []
        for regex in compiled.regexes {
            for match in regex.matches(in: line, range: whole) where match.range.length > 0 {
                // Widen a match that splits a character (a combining mark, one emoji of a family)
                // to the whole character, so offsets stay on `Character` boundaries.
                let widened = text.rangeOfComposedCharacterSequences(for: match.range)
                if let range = Range(widened, in: line) { spans.append(range) }
            }
        }
        guard spans.count > 1 else { return spans }
        spans.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = [spans[0]]
        for span in spans.dropFirst() {
            let last = merged[merged.count - 1]
            if span.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// `line` without the text the filters match, or nil when nothing matches.
    func filtered(_ line: String) -> String? {
        let spans = matches(in: line)
        guard !spans.isEmpty else { return nil }
        var result = ""
        var position = line.startIndex
        for span in spans {
            result += line[position..<span.lowerBound]
            position = span.upperBound
        }
        result += line[position...]
        return result
    }

    /// The matched spans as `Character` offsets, the units of `DiffRow` highlights.
    func characterRanges(in line: String) -> [Range<Int>] {
        matches(in: line).compactMap { span in
            let lower = line.distance(from: line.startIndex, to: span.lowerBound)
            let upper = line.distance(from: line.startIndex, to: span.upperBound)
            return lower < upper ? lower..<upper : nil
        }
    }
}

extension TextFilterSet {
    /// The enabled filters of a stored list (the `TextFilter.storageKey` value). Views ask on every
    /// render, so the last list's compiled set is kept rather than compiling each time.
    static func enabled(inStored stored: String) -> TextFilterSet {
        StoredFilterCache.shared.set(for: stored)
    }
}

private final class StoredFilterCache: @unchecked Sendable {
    static let shared = StoredFilterCache()
    private let lock = NSLock()
    private var last: (stored: String, set: TextFilterSet)?

    func set(for stored: String) -> TextFilterSet {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.stored == stored { return last.set }
        let set = TextFilterSet(TextFilter.decode(stored))
        last = (stored, set)
        return set
    }
}

/// `NSRegularExpression` is immutable and safe to share between threads once made.
private final class CompiledPatterns: @unchecked Sendable {
    let regexes: [NSRegularExpression]
    init(_ regexes: [NSRegularExpression]) { self.regexes = regexes }
}

extension TextFilterSet {
    /// `ranges` with every offset inside `masks` taken out. Both are sorted and non-overlapping.
    static func subtracting(_ masks: [Range<Int>], from ranges: [Range<Int>]) -> [Range<Int>] {
        guard !masks.isEmpty else { return ranges }
        var result: [Range<Int>] = []
        for range in ranges {
            var lower = range.lowerBound
            for mask in masks where mask.upperBound > lower && mask.lowerBound < range.upperBound {
                if mask.lowerBound > lower { result.append(lower..<mask.lowerBound) }
                lower = max(lower, mask.upperBound)
            }
            if lower < range.upperBound { result.append(lower..<range.upperBound) }
        }
        return result
    }
}
