import Foundation

/// The order open comparisons and changesets appear in the sidebar, and which one to select when
/// the selected one closes. Pure, so it can be tested without an `AppModel`.
enum SidebarOrder {
    enum Item: Hashable {
        case comparison(UUID)
        case changeset(UUID)
    }

    /// Top to bottom as `SidebarView` lists them: each project's open changesets, in project order,
    /// then the Open section (comparisons, then changesets whose repository isn't a project).
    static func openItems(projectPaths: [String], comparisons: [UUID],
                          changesets: [(id: UUID, repoPath: String)]) -> [Item] {
        var items: [Item] = []
        var listed = Set<String>()
        for path in projectPaths where listed.insert(path).inserted {
            items += changesets.filter { $0.repoPath == path }.map { .changeset($0.id) }
        }
        items += comparisons.map { .comparison($0) }
        items += changesets.filter { !listed.contains($0.repoPath) }.map { .changeset($0.id) }
        return items
    }

    /// The item to select after `closing` closes: the one below it, else the one above, else nil
    /// (nothing left open, or `closing` isn't in `order`).
    static func neighbor<T: Equatable>(afterClosing closing: T, in order: [T]) -> T? {
        guard let index = order.firstIndex(of: closing) else { return nil }
        if index + 1 < order.count { return order[index + 1] }
        return index > 0 ? order[index - 1] : nil
    }
}
