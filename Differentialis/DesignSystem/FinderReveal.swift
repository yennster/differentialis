import AppKit

/// Reveal in Finder for a path that may be gone by the time it's chosen.
enum FinderReveal {
    @MainActor static func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: nearestExisting(to: path))])
    }

    /// `path`, or the closest folder above it that still exists. A broken symbolic link exists:
    /// Finder can select the link itself.
    static func nearestExisting(to path: String) -> String {
        var path = path
        while ComparisonSource.itemType(atPath: path) == nil {
            let parent = (path as NSString).deletingLastPathComponent
            guard !parent.isEmpty, parent != path else { break }
            path = parent
        }
        return path
    }
}
