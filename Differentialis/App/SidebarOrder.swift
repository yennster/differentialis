import Foundation

/// The order open comparisons and changesets appear in the sidebar, and which one to select when
/// the selected one closes. Pure, so it can be tested without an `AppModel`.
enum SidebarOrder {
    enum Item: Hashable {
        case comparison(UUID)
        case changeset(UUID)
        case fileHistory(UUID)
    }

    /// Top to bottom as `SidebarView` lists them: each project's open changesets and then its file
    /// histories, in project order, then the Open section (comparisons, then changesets and file
    /// histories whose repository isn't a project).
    static func openItems(projectPaths: [String], comparisons: [UUID],
                          changesets: [(id: UUID, repoPath: String)],
                          fileHistories: [(id: UUID, repoPath: String)] = []) -> [Item] {
        var items: [Item] = []
        var listed = Set<String>()
        for path in projectPaths where listed.insert(path).inserted {
            items += changesets.filter { $0.repoPath == path }.map { .changeset($0.id) }
            items += fileHistories.filter { $0.repoPath == path }.map { .fileHistory($0.id) }
        }
        items += comparisons.map { .comparison($0) }
        items += changesets.filter { !listed.contains($0.repoPath) }.map { .changeset($0.id) }
        items += fileHistories.filter { !listed.contains($0.repoPath) }.map { .fileHistory($0.id) }
        return items
    }

    /// The item to select when `current` is among the `closing` items: the nearest item below it
    /// that stays open, else the nearest above, else nil (nothing stays open, or `current` isn't in
    /// `order`).
    static func neighbor<T: Hashable>(of current: T, afterClosing closing: Set<T>, in order: [T]) -> T? {
        guard let index = order.firstIndex(of: current) else { return nil }
        if let below = order[(index + 1)...].first(where: { !closing.contains($0) }) { return below }
        return order[..<index].last(where: { !closing.contains($0) })
    }
}
