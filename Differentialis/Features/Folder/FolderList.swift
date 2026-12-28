import Foundation

/// What the folder list shows, worked out once when the entries or the filter change rather than on
/// every read: a render reads it many times, and a scan can list tens of thousands of files.
struct FolderList {
    struct Filter: Equatable {
        var changesOnly = true
        var query = ""
        var status: FolderStatus?

        /// Whether a query or status narrows the list (Changes / All alone doesn't count).
        var isActive: Bool { !query.isEmpty || status != nil }

        /// Drops the query and status, keeping Changes / All.
        mutating func clear() { self = Filter(changesOnly: changesOnly) }

        /// Picking Identical also leaves Changes, which would hide every match.
        mutating func select(_ newStatus: FolderStatus?) {
            status = newStatus
            if newStatus == .identical { changesOnly = false }
        }
    }

    struct Stats: Equatable {
        var added = 0
        var removed = 0
        var modified = 0
    }

    private(set) var entries: [FolderEntry] = []
    /// How many items the scan couldn't read.
    private(set) var issueCount = 0
    var filter = Filter() {
        didSet {
            guard filter != oldValue else { return }
            if filter.query != oldValue.query || filter.status != oldValue.status { collapsedInResults = [] }
            applyFilter()
        }
    }

    /// Tree groups the files under their folders; Flat lists them with their folder's path.
    enum Layout: String {
        case flat, tree

        static let key = "folderListLayout"
    }

    var layout = Layout.flat {
        didSet { if layout != oldValue { arrange() } }
    }
    /// The entries that pass the filter, top to bottom as listed, with those in collapsed folders.
    private(set) var visible: [FolderEntry] = []
    /// What's listed: `visible` in Flat, and in Tree the folders with what's in the open ones.
    private(set) var rows: [FolderTree.Row] = []
    private var matches: [FolderEntry] = []
    private var tree = FolderTree()
    private var sortKey = FolderSortKey.path
    private var sortAscending = true
    /// Folders collapsed by the person. A query or status filter starts with every folder open, so a
    /// match is never hidden, and what's collapsed meanwhile is forgotten with it.
    private var collapsed: Set<String> = []
    private var collapsedInResults: Set<String> = []
    /// Set only when `visible` is empty: says why, so identical folders don't read like a failed search.
    private(set) var placeholder: FolderListPlaceholder? = .empty
    private(set) var stats = Stats()
    private var changeCount = 0

    /// How many entries the Changes / All mode covers, before the query and status.
    var modeEntryCount: Int { filter.changesOnly ? changeCount : entries.count }

    /// `entries` arrive sorted by `key`, which also orders the tree's folders.
    mutating func replace(entries: [FolderEntry], issueCount: Int,
                          sortedBy key: FolderSortKey = .path, ascending: Bool = true) {
        self.entries = entries
        sortKey = key
        sortAscending = ascending
        self.issueCount = issueCount
        stats = Stats()
        changeCount = 0
        for entry in entries where entry.status.isChange {
            changeCount += 1
            switch entry.status {
            case .added: stats.added += 1
            case .removed: stats.removed += 1
            case .modified: stats.modified += 1
            case .unknown, .identical: break
            }
        }
        applyFilter()
    }

    private mutating func applyFilter() {
        matches = FolderListPlaceholder.filter(entries, changesOnly: filter.changesOnly, query: filter.query,
                                               statusFilter: filter.status)
        placeholder = matches.isEmpty
            ? FolderListPlaceholder.resolve(entries: entries, changesOnly: filter.changesOnly, query: filter.query,
                                            statusFilter: filter.status, issueCount: issueCount)
            : nil
        arrange()
    }

    private mutating func arrange() {
        switch layout {
        case .flat:
            tree = FolderTree()
            visible = matches
            rows = matches.map { FolderTree.Row(content: .file($0), depth: 0) }
        case .tree:
            tree = FolderTree(matches, sortedBy: sortKey, ascending: sortAscending)
            visible = tree.files
            updateRows()
        }
    }

    // MARK: Collapsing folders

    private var activeCollapsed: Set<String> {
        get { filter.isActive ? collapsedInResults : collapsed }
        set { if filter.isActive { collapsedInResults = newValue } else { collapsed = newValue } }
    }

    var canExpand: Bool { tree.folders.contains { $0.isCollapsed(in: activeCollapsed) } }
    var canCollapse: Bool { tree.folders.contains { !$0.isCollapsed(in: activeCollapsed) } }

    mutating func setCollapsed(_ isCollapsed: Bool, _ folder: FolderTree.Folder) {
        if isCollapsed { activeCollapsed.insert(folder.id) } else { activeCollapsed.subtract(folder.joinedIDs) }
        updateRows()
    }

    mutating func collapseAll() {
        activeCollapsed.formUnion(tree.folders.map(\.id))
        updateRows()
    }

    mutating func expandAll() {
        activeCollapsed.subtract(tree.folders.flatMap(\.joinedIDs))
        updateRows()
    }

    /// Opens the folders above an entry, so its row is listed.
    mutating func reveal(_ id: FolderEntry.ID) {
        let hiding = activeCollapsed.intersection(FolderTree.folderIDs(above: id))
        guard !hiding.isEmpty else { return }
        activeCollapsed.subtract(hiding)
        updateRows()
    }

    /// ← on a row: closes an open folder, or else goes to the folder the row is in. Returns the row to
    /// select, or nil if there's nothing to do.
    mutating func stepOut(from id: FolderTree.Row.ID) -> FolderTree.Row.ID? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        if case .folder(let folder, isCollapsed: false) = rows[index].content {
            setCollapsed(true, folder)
            return id
        }
        return rows[..<index].last { $0.depth < rows[index].depth }?.id
    }

    /// → on a row: opens a collapsed folder, or else goes to an open one's first row.
    mutating func stepIn(from id: FolderTree.Row.ID) -> FolderTree.Row.ID? {
        guard let index = rows.firstIndex(where: { $0.id == id }),
              case .folder(let folder, let isCollapsed) = rows[index].content else { return nil }
        guard isCollapsed else { return rows[index + 1].id }
        setCollapsed(false, folder)
        return id
    }

    private mutating func updateRows() { rows = tree.rows(collapsed: activeCollapsed) }
}

/// What the folder list has selected: the open file, and in Tree maybe a folder, which takes the
/// highlight while the file stays open.
struct FolderSelection: Equatable {
    var file: FolderEntry.ID?
    var folder: FolderTree.Folder.ID?

    var row: FolderTree.Row.ID? { folder ?? file }

    /// A pick in the list; nil when the list deselects.
    mutating func pick(_ id: FolderTree.Row.ID?, in list: FolderList) {
        if let id {
            if FolderTree.isFolder(id) { folder = id } else { self = FolderSelection(file: id) }
        } else if !isRowListed(in: list) {
            // The highlighted row went away with its collapsed folder.
        } else if folder != nil {
            folder = nil
        } else {
            file = nil
        }
    }

    /// Drops a highlighted folder that's no longer listed, and moves off a file the filter hides.
    mutating func update(for list: FolderList) {
        if folder != nil, !isRowListed(in: list) { folder = nil }
        if !list.visible.contains(where: { $0.id == file }) { file = list.visible.first?.id }
    }

    private func isRowListed(in list: FolderList) -> Bool { list.rows.contains { $0.id == row } }
}

/// Why the folder file list is empty. Resolved only when no entry passes the current mode and filters.
enum FolderListPlaceholder: Equatable {
    /// Changes mode with no filters and no differences: every file matches.
    case identical(fileCount: Int)
    /// No differences among what was read, but some items couldn't be read, so "identical" can't be claimed.
    case noDifferencesFound(issueCount: Int)
    /// Neither folder contains any files.
    case empty
    /// A search query or status filter matches only unchanged files, which Changes mode hides.
    case hiddenByChangesMode(matchCount: Int)
    /// A search query or status filter hides every entry.
    case noMatches

    /// True when the list is empty because of a query or status filter, not because of the folders.
    var isFilterResult: Bool {
        switch self {
        case .hiddenByChangesMode, .noMatches: return true
        case .identical, .noDifferencesFound, .empty: return false
        }
    }

    /// The entries the folder list shows for a mode, search query, and status filter.
    static func filter(_ entries: [FolderEntry], changesOnly: Bool, query: String,
                       statusFilter: FolderStatus?) -> [FolderEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return entries.filter { entry in
            if changesOnly && !entry.status.isChange { return false }
            if let statusFilter, entry.status != statusFilter { return false }
            return needle.isEmpty || entry.relativePath.localizedLowercase.contains(needle)
        }
    }

    /// Why the list is empty, or nil when `filter` would show at least one entry.
    static func resolve(entries: [FolderEntry], changesOnly: Bool, query: String,
                        statusFilter: FolderStatus?, issueCount: Int) -> FolderListPlaceholder? {
        guard filter(entries, changesOnly: changesOnly, query: query, statusFilter: statusFilter).isEmpty
        else { return nil }
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuery || statusFilter != nil {
            let hidden = changesOnly
                ? filter(entries, changesOnly: false, query: query, statusFilter: statusFilter).count : 0
            return hidden > 0 ? .hiddenByChangesMode(matchCount: hidden) : .noMatches
        }
        if issueCount > 0 { return .noDifferencesFound(issueCount: issueCount) }
        if entries.isEmpty { return .empty }
        return .identical(fileCount: entries.count)
    }
}
