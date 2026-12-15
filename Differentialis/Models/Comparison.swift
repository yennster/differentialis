import Foundation

/// A single open comparison tab.
struct Comparison: Identifiable, Hashable {
    enum Mode: Hashable { case text, image, folder, merge, binary, pasted }

    let id = UUID()
    var mode: Mode
    var title: String
    var a: ComparisonSource
    var b: ComparisonSource
    var base: ComparisonSource?   // only for `.merge`
    var pasted: PastedTextDocument?   // only for `.pasted`
    var mergeSession: MergeSession?   // only for `.merge`
    /// Set when `differentialis --wait` opened it: the launcher blocks until it is closed.
    var waitToken: String?

    var symbol: String { Self.symbol(for: mode) }

    static func symbol(for mode: Mode) -> String {
        switch mode {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .folder: return "folder"
        case .merge: return "arrow.triangle.merge"
        case .binary: return "doc"
        case .pasted: return "doc.on.clipboard"
        }
    }

    /// The modes the "View as" menu offers for a comparison detected as `detected`, in menu order;
    /// empty when the mode can't be overridden (folders, merges, pasted text). Any bytes can be read
    /// as text (`decodeText` falls back to Latin-1) or summarized as binary, so text and binary are
    /// always alternatives. Image is offered for images and for binary detections (an image under
    /// an unknown extension sniffs as binary; `ImageComparisonView` shows a decode failure if it
    /// isn't one), not for text, which is almost never an image.
    static func viewAsModes(detected: Mode) -> [Mode] {
        switch detected {
        case .text: return [.text, .binary]
        case .image, .binary: return [.text, .image, .binary]
        case .folder, .merge, .pasted: return []
        }
    }

    /// The mode a comparison is shown in: the chosen `override` when the detected mode offers it
    /// (see `viewAsModes(detected:)`), otherwise the detected mode.
    static func resolvedMode(detected: Mode, override: Mode?) -> Mode {
        guard let override, viewAsModes(detected: detected).contains(override) else { return detected }
        return override
    }

    /// Text larger than this, forced on a comparison not detected as text, asks before loading:
    /// `TextComparisonView` reads and line-diffs both sides whole.
    static let largeForcedTextBytes: Int64 = 8 * 1024 * 1024

    /// Whether showing `shown` should first ask, because text was forced on files of `sizes`
    /// (nil where unknown) that weren't detected as text and one of which is over the limit.
    static func needsLargeTextConfirmation(detected: Mode, shown: Mode, sizes: [Int64?]) -> Bool {
        guard shown == .text, detected != .text else { return false }
        return sizes.contains { ($0 ?? 0) > largeForcedTextBytes }
    }

    /// Auto-detect the best comparison mode from two sources.
    static func mode(for a: ComparisonSource, _ b: ComparisonSource) -> Mode {
        if a.isDirectory || b.isDirectory { return .folder }
        if a.kind == .image || b.kind == .image { return .image }
        if a.kind == .binary || b.kind == .binary { return .binary }
        return .text
    }

    static func make(a: ComparisonSource, b: ComparisonSource, title: String? = nil) -> Comparison {
        let mode = mode(for: a, b)
        let resolvedTitle = title ?? "\(a.displayName) ↔ \(b.displayName)"
        return Comparison(mode: mode, title: resolvedTitle, a: a, b: b, base: nil)
    }

    static func merge(base: ComparisonSource, left: ComparisonSource, right: ComparisonSource,
                      output: URL? = nil, title: String? = nil) -> Comparison {
        Comparison(mode: .merge,
                   title: title ?? "Merge: \(output?.lastPathComponent ?? left.displayName)",
                   a: left, b: right, base: base,
                   mergeSession: MergeSession(base: base, left: left, right: right, output: output))
    }

    /// A comparison of two texts typed or pasted straight into the app — no files involved.
    static func pasted(title: String, document: PastedTextDocument = PastedTextDocument()) -> Comparison {
        Comparison(mode: .pasted, title: title,
                   a: .text(content: "", name: "Original"),
                   b: .text(content: "", name: "Modified"),
                   base: nil, pasted: document)
    }
}
