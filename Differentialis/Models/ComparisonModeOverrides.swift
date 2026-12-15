import Foundation

/// The "View as" choices made this session (Text / Image / Binary in a comparison's header),
/// keyed by the comparison's two sources rather than by a `Comparison` value. Changesets, the
/// repository view, and folder rows build a fresh `Comparison` each time a file is selected, so
/// keying by sources is what lets a file keep the view it was switched to after navigating away
/// and back. Held by `AppModel`; not persisted across launches.
struct ComparisonModeOverrides {
    struct Key: Hashable {
        var a: ComparisonSource
        var b: ComparisonSource

        init(_ comparison: Comparison) {
            a = comparison.a
            b = comparison.b
        }
    }

    private var overrides: [Key: Comparison.Mode] = [:]

    /// The mode `comparison` is shown in: its override if one applies, else its detected mode.
    func mode(for comparison: Comparison) -> Comparison.Mode {
        Comparison.resolvedMode(detected: comparison.mode, override: overrides[Key(comparison)])
    }

    /// Whether `comparison` is shown in a mode other than the detected one.
    func isOverridden(_ comparison: Comparison) -> Bool {
        mode(for: comparison) != comparison.mode
    }

    /// Shows `comparison` as `mode`. Choosing the detected mode, or a mode the detected one
    /// doesn't offer, clears the override instead of storing it.
    mutating func set(_ mode: Comparison.Mode, for comparison: Comparison) {
        let key = Key(comparison)
        if mode != comparison.mode, Comparison.viewAsModes(detected: comparison.mode).contains(mode) {
            overrides[key] = mode
        } else {
            overrides[key] = nil
        }
    }

    /// Forgets the choice for `comparison`'s sources.
    mutating func clear(for comparison: Comparison) {
        overrides[Key(comparison)] = nil
    }

    /// Closing a tab: reopening the same files later starts from the detected view again, unless
    /// a tab in `stillOpen` still compares them.
    mutating func closed(_ comparison: Comparison, stillOpen: [Comparison]) {
        let key = Key(comparison)
        guard !stillOpen.contains(where: { Key($0) == key }) else { return }
        overrides[key] = nil
    }

    var isEmpty: Bool { overrides.isEmpty }
}
