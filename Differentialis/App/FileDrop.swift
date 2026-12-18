import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Opens files and folders dropped anywhere on the main window: one repository, two items to
/// compare, or three files to merge (the same rules as the command line, via `AppModel.open(urls:)`).
///
/// `RootView` takes drops on SwiftUI content with `.onDrop`. AppKit text views (the editors in a
/// pasted-text comparison, a file diff's Edit mode, and the merge Result) are drop targets of their
/// own, so a file dropped on one would otherwise be pasted in as its path; they read the
/// `appFileDrop` environment value and hand file drops to the same router instead.
struct AppFileDrop: Equatable {
    /// Held rather than closures, so the environment value compares equal across renders and
    /// doesn't invalidate the editors that read it.
    let model: AppModel

    @MainActor
    func open(_ urls: [URL]) { model.openDropped(urls: urls) }

    /// Shows or hides the window's drop highlight.
    @MainActor
    func setTargeted(_ targeted: Bool) {
        if model.isFileDropTargeted != targeted { model.isFileDropTargeted = targeted }
    }

    static func == (lhs: AppFileDrop, rhs: AppFileDrop) -> Bool { lhs.model === rhs.model }

    /// The file URLs a drag carries, in drag order; empty for a drag of text or anything else.
    @MainActor
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL]) ?? []
    }
}

extension EnvironmentValues {
    /// Set by `RootView` for its window. Nil elsewhere (Settings), where text views keep AppKit's
    /// own drop behavior.
    @Entry var appFileDrop: AppFileDrop? = nil
}

/// One slot per dropped item, each written only by its own load callback (guarded by a lock), so
/// the order stays the drop order: the first item is A, the second B.
final class DropURLCollector: @unchecked Sendable {
    private var values: [URL?]
    private let lock = NSLock()

    init(count: Int) {
        values = [URL?](repeating: nil, count: count)
    }

    func store(_ url: URL?, at index: Int) {
        lock.lock()
        values[index] = url
        lock.unlock()
    }

    /// Every URL in slot order, or nil while any slot is missing.
    func completedURLs() -> [URL]? {
        lock.lock()
        defer { lock.unlock() }
        guard values.allSatisfy({ $0 != nil }) else { return nil }
        return values.map { $0! }
    }
}

extension AppModel {
    /// The error shown for a drop of more than three items.
    static let tooManyDroppedItemsMessage = "Open one repository, two items to compare, or three files to merge."

    /// Opens file URLs dropped on the window (by an AppKit text view, which reads them itself).
    func openDropped(urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard urls.count <= 3 else {
            errorMessage = Self.tooManyDroppedItemsMessage
            return
        }
        Task { await open(urls: urls) }
    }

    /// Loads the file URLs from a SwiftUI drop and opens them. Returns whether the drop was taken.
    func openDropped(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        guard providers.count <= 3 else {
            errorMessage = Self.tooManyDroppedItemsMessage
            return true
        }
        let results = DropURLCollector(count: providers.count)
        let group = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                results.store(url, at: index)
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = results.completedURLs()
            Task { @MainActor in
                guard let urls else {
                    self.errorMessage = "One or more dropped items couldn’t be accessed."
                    return
                }
                await self.open(urls: urls)
            }
        }
        return true
    }
}
