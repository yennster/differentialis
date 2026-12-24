import SwiftUI

/// The open comparison's file mode change, looked up by `ComparisonDetailView` and read by the views
/// inside it. Tied to the sources it was looked up for, so another file never shows the last one's.
@MainActor @Observable
final class FileModeStatus {
    private var sources: [ComparisonSource] = []
    private var loaded: FileModeChange?
    /// The view shows A and B swapped (an image's Swap A / B), so the banner must too.
    var swapped = false
    /// Counts `refresh()` calls; part of the lookup's task key.
    private(set) var refreshes = 0

    func change(_ a: ComparisonSource, _ b: ComparisonSource) -> FileModeChange? {
        sources == [a, b] ? loaded : nil
    }

    /// Whether the modes of these sources have been looked up yet.
    func isLoaded(_ a: ComparisonSource, _ b: ComparisonSource) -> Bool { sources == [a, b] }

    /// Looks the modes up again, for a view that reloads its own files (⌘R outside a changeset).
    func refresh() { refreshes &+= 1 }

    /// Looks up both modes off the main actor, as it runs git. The last answer for the same sources
    /// stays up until the new one is in.
    func load(_ a: ComparisonSource, _ b: ComparisonSource) async {
        let change = await offMain { ComparisonPatch.modeChange(a: a, b: b) }
        guard !Task.isCancelled else { return }
        // Only when it differs: every write redraws the open diff.
        if sources != [a, b] { sources = [a, b] }
        if loaded != change { loaded = change }
    }
}

extension EnvironmentValues {
    /// Set by `ComparisonDetailView` for the view it shows; nil where modes aren't compared.
    @Entry var fileModeStatus: FileModeStatus? = nil
}

/// Above a comparison whose two sides have different git file modes, which its contents don't show.
struct FileModeBanner: View {
    let change: FileModeChange

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.doc").foregroundStyle(Theme.modified)
            Text(change.title).font(.system(size: 12.5, weight: .semibold))
            Text(change.explanation).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .help("\(change.title)\n\(change.explanation)")
    }
}
