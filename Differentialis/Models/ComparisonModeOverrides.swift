import Foundation

/// The "View as" choices made this session (Text / Image / Binary in a comparison's header),
/// keyed by the comparison's two sources rather than by a `Comparison` value. Changesets, the
/// repository view, and folder rows build a fresh `Comparison` each time a file is selected, so
/// keying by sources is what lets a file keep the view it was switched to after navigating away
/// and back. Held by `AppModel` for the rest of the session (closing a tab doesn't clear it); not
/// persisted across launches.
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
    /// Source pairs whose large-file prompt was answered "View Anyway" (see `ComparisonDetailView`).
    private var confirmedLargeFiles: Set<Key> = []

    /// Whether loading `comparison`'s large files in a forced view was already confirmed.
    func isLargeFileConfirmed(_ comparison: Comparison) -> Bool {
        confirmedLargeFiles.contains(Key(comparison))
    }

    mutating func confirmLargeFile(for comparison: Comparison) {
        confirmedLargeFiles.insert(Key(comparison))
    }

    /// The mode `comparison` is shown in: its override if one applies, else its detected mode.
    func mode(for comparison: Comparison) -> Comparison.Mode {
        Comparison.resolvedMode(detected: comparison.mode, override: overrides[Key(comparison)],
                                isMarkdown: comparison.isMarkdown)
    }

    /// Shows `comparison` as `mode`. Choosing the detected mode, or a mode the detected one
    /// doesn't offer, clears the override instead of storing it.
    mutating func set(_ mode: Comparison.Mode, for comparison: Comparison) {
        let key = Key(comparison)
        if mode != comparison.mode, Comparison.viewAsModes(detected: comparison.mode, isMarkdown: comparison.isMarkdown).contains(mode) {
            overrides[key] = mode
        } else {
            overrides[key] = nil
        }
    }
}
