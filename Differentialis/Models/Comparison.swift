import Foundation

/// A single open comparison tab.
struct Comparison: Identifiable, Hashable {
    enum Mode: Hashable { case text, markdown, image, folder, merge, binary, pasted }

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

    /// Either side is a Markdown file or a notebook by name, so View As offers its rendered preview.
    var hasPreview: Bool { [a, b].contains { $0.syntaxLanguage == .markdown || $0.isNotebook } }

    static func symbol(for mode: Mode) -> String {
        switch mode {
        case .text: return "text.alignleft"
        case .markdown: return "doc.richtext"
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
    /// isn't one), not for text, which is almost never an image. Markdown and notebooks also have a preview.
    static func viewAsModes(detected: Mode, hasPreview: Bool = false) -> [Mode] {
        switch detected {
        case .text: return hasPreview ? [.text, .markdown, .binary] : [.text, .binary]
        case .image, .binary: return [.text, .image, .binary]
        case .folder, .merge, .pasted, .markdown: return []
        }
    }

    /// The mode a comparison is shown in: the chosen `override` when the detected mode offers it
    /// (see `viewAsModes(detected:)`), otherwise the detected mode.
    static func resolvedMode(detected: Mode, override: Mode?, hasPreview: Bool = false) -> Mode {
        guard let override, viewAsModes(detected: detected, hasPreview: hasPreview).contains(override) else { return detected }
        return override
    }

    /// A file larger than this, forced into the text view (or a binary one into the image view),
    /// asks before loading: those views read both sides whole.
    static let largeForcedViewBytes: Int64 = 8_000_000

    /// Whether `shown` was forced on files the detected mode wouldn't load whole: text on a
    /// non-text comparison, or an image view on a binary one.
    static func isForcedWholeFileView(detected: Mode, shown: Mode) -> Bool {
        (shown == .text && detected != .text) || (shown == .image && detected == .binary)
    }

    /// Whether showing `shown` should first ask: it was forced (`isForcedWholeFileView`) on files of
    /// `sizes` (nil where unknown), one of which is over `largeForcedViewBytes`.
    static func needsLargeFileConfirmation(detected: Mode, shown: Mode, sizes: [Int64?]) -> Bool {
        guard isForcedWholeFileView(detected: detected, shown: shown) else { return false }
        return sizes.contains { ($0 ?? 0) > largeForcedViewBytes }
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
