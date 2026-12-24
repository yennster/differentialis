import SwiftUI

extension EnvironmentValues {
    /// Set by a view that watches everything under it itself (`RepositoryView`), so the diffs it
    /// shows don't watch the same files a second time.
    @Entry var filesWatchedByAncestor = false
}

extension View {
    /// Runs `onChange` after one of `sources`' files changes on disk (editor saves, `git checkout`),
    /// while Settings ▸ General ▸ Refresh Automatically is on. Sources without a file (git blobs,
    /// pasted text, an absent side) aren't watched. Several quick writes run it once.
    func onSourceFilesChange(_ sources: [ComparisonSource],
                             perform onChange: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(SourceFilesWatcher(sources: sources, onChange: onChange))
    }
}

private struct SourceFilesWatcher: ViewModifier {
    let sources: [ComparisonSource]
    let onChange: @MainActor @Sendable () async -> Void
    @AppStorage(AutoRefresh.key) private var enabled = AutoRefresh.defaultEnabled
    @Environment(\.filesWatchedByAncestor) private var watchedByAncestor

    private struct Key: Equatable {
        let sources: [ComparisonSource]
        let active: Bool
    }

    /// Only the sources that can read a file: pasted text would restart the watcher per keystroke.
    private var fileSources: [ComparisonSource] {
        sources.filter { source in
            switch source {
            case .file, .symlink, .workingCopy: return true
            case .text, .gitBlob, .empty: return false
            }
        }
    }

    func body(content: Content) -> some View {
        content.task(id: Key(sources: fileSources, active: enabled && !watchedByAncestor)) {
            guard enabled, !watchedByAncestor else { return }
            let sources = fileSources
            guard !sources.isEmpty else { return }
            // Resolving paths and the first fingerprints are file-system calls: keep them off-main.
            var files = await offMain { WatchedFiles(paths: sources.compactMap { $0.watchedPath }) }
            guard !files.paths.isEmpty, !Task.isCancelled else { return }
            for await batch in DirectoryWatcher.batches(watching: files.directories, onlyPaths: files.pathKeys) {
                let current = files
                let (updated, changed) = await offMain { () -> (WatchedFiles, Bool) in
                    var next = current
                    let changed = next.update(with: batch)
                    return (next, changed)
                }
                files = updated
                guard changed, !Task.isCancelled else { continue }
                await onChange()
            }
        }
    }
}
