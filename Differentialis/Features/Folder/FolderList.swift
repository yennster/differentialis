import Foundation

/// What the folder list shows, worked out once when the entries or the filter change rather than on
/// every read: a render reads it many times, and a scan can list tens of thousands of files. The view
/// changes it through `FolderListing`, which works `Contents` out off the main actor.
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

    /// Tree groups the files under their folders; Flat lists them with their folder's path.
    enum Layout: String {
        case flat, tree

        static let key = "folderListLayout"
    }

    struct Order: Equatable {
        var key = FolderSortKey.path
        var ascending = true
    }

    /// Everything the list is worked out from.
    struct Request {
        var entries: [FolderEntry] = []
        /// The order `entries` are in, sorted again if it isn't `order`.
        var entriesOrder = Order()
        /// How many items the scan couldn't read.
        var issueCount = 0
        /// Also orders the tree's folders.
        var order = Order()
        var filter = Filter()
        var layout = Layout.flat
        /// The folders collapsed when this was asked for. `show` checks whether they still are.
        var collapsed: Set<String> = []
    }

    /// The slow part, which needs nothing from the list on screen: `FolderListing` works it out off the
    /// main actor.
    struct Contents {
        /// With its entries in order.
        let request: Request
        /// The entries that pass the filter, top to bottom as listed, with those in collapsed folders.
        let visible: [FolderEntry]
        /// Set only when `visible` is empty: says why, so identical folders don't read like a failed search.
        let placeholder: FolderListPlaceholder?
        let stats: Stats
        fileprivate let rows: [FolderTree.Row]
        fileprivate let tree: FolderTree
        fileprivate let changeCount: Int

        init(_ request: Request) {
            var request = request
            if request.entriesOrder != request.order {
                request.entries = FolderEntry.sorted(request.entries, by: request.order.key,
                                                     ascending: request.order.ascending)
                request.entriesOrder = request.order
            }
            self.request = request

            var stats = Stats(), changeCount = 0
            for entry in request.entries where entry.status.isChange {
                changeCount += 1
                switch entry.status {
                case .added: stats.added += 1
                case .removed: stats.removed += 1
                case .modified: stats.modified += 1
                case .unknown, .identical: break
                }
            }
            self.stats = stats
            self.changeCount = changeCount

            let filter = request.filter
            let matches = FolderListPlaceholder.filter(request.entries, changesOnly: filter.changesOnly,
                                                       query: filter.query, statusFilter: filter.status)
            placeholder = matches.isEmpty
                ? FolderListPlaceholder.resolve(entries: request.entries, changesOnly: filter.changesOnly,
                                                query: filter.query, statusFilter: filter.status,
                                                issueCount: request.issueCount)
                : nil
            switch request.layout {
            case .flat:
                tree = FolderTree()
                visible = matches
                rows = matches.map { FolderTree.Row(content: .file($0), depth: 0) }
            case .tree:
                tree = FolderTree(matches, sortedBy: request.order.key, ascending: request.order.ascending)
                visible = tree.files
                rows = tree.rows(collapsed: request.collapsed)
            }
        }
    }

    private var contents = Contents(Request())
    /// What's listed: `visible` in Flat, and in Tree the folders with what's in the open ones.
    private(set) var rows: [FolderTree.Row] = []
    /// Folders collapsed by the person. A query or status filter starts with every folder open, so a
    /// match is never hidden, and what's collapsed meanwhile is forgotten with it.
    private var collapsed: Set<String> = []
    private var collapsedInResults: Set<String> = []

    var entries: [FolderEntry] { contents.request.entries }
    var issueCount: Int { contents.request.issueCount }
    var visible: [FolderEntry] { contents.visible }
    var placeholder: FolderListPlaceholder? { contents.placeholder }
    var stats: Stats { contents.stats }
    /// How many entries the Changes / All mode covers, before the query and status.
    var modeEntryCount: Int { filter.changesOnly ? contents.changeCount : entries.count }

    /// Setting this or `layout`, or calling `replace`, works the list out before returning. For tests: the
    /// view asks `FolderListing`.
    var filter: Filter {
        get { contents.request.filter }
        set { if newValue != filter { change { $0.filter = newValue } } }
    }

    var layout: Layout {
        get { contents.request.layout }
        set { if newValue != layout { change { $0.layout = newValue } } }
    }

    /// `entries` arrive sorted by path.
    mutating func replace(entries: [FolderEntry], issueCount: Int) {
        change {
            $0.entries = entries
            $0.entriesOrder = Order()
            $0.issueCount = issueCount
        }
    }

    private mutating func change(_ edit: (inout Request) -> Void) {
        var request = contents.request
        edit(&request)
        request.collapsed = collapsed(under: request.filter)
        show(Contents(request))
    }

    /// The folders that are collapsed once `newFilter` is in place.
    func collapsed(under newFilter: Filter) -> Set<String> {
        guard newFilter.isActive else { return collapsed }
        return newFilter.query == filter.query && newFilter.status == filter.status ? collapsedInResults : []
    }

    /// Shows new contents, with the folders that are collapsed by now.
    mutating func show(_ contents: Contents) {
        collapsedInResults = contents.request.filter.isActive ? collapsed(under: contents.request.filter) : []
        self.contents = contents
        if activeCollapsed == contents.request.collapsed { rows = contents.rows } else { updateRows() }
    }

    // MARK: Collapsing folders

    private var activeCollapsed: Set<String> {
        get { filter.isActive ? collapsedInResults : collapsed }
        set { if filter.isActive { collapsedInResults = newValue } else { collapsed = newValue } }
    }

    var canExpand: Bool { contents.tree.folders.contains { $0.isCollapsed(in: activeCollapsed) } }
    var canCollapse: Bool { contents.tree.folders.contains { !$0.isCollapsed(in: activeCollapsed) } }

    mutating func setCollapsed(_ isCollapsed: Bool, _ folder: FolderTree.Folder) {
        if isCollapsed { activeCollapsed.insert(folder.id) } else { activeCollapsed.subtract(folder.joinedIDs) }
        updateRows()
    }

    mutating func collapseAll() {
        activeCollapsed.formUnion(contents.tree.folders.map(\.id))
        updateRows()
    }

    mutating func expandAll() {
        activeCollapsed.subtract(contents.tree.folders.flatMap(\.joinedIDs))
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
    /// select, or nil if there's nothing to do. From a row that a collapsed folder hides, that's the folder.
    mutating func stepOut(from id: FolderTree.Row.ID) -> FolderTree.Row.ID? {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return closestRow(above: id) }
        if case .folder(let folder, isCollapsed: false) = rows[index].content {
            setCollapsed(true, folder)
            return id
        }
        return rows[..<index].last { $0.depth < rows[index].depth }?.id
    }

    /// → on a row: opens a collapsed folder, or else goes to an open one's first row. From a row that a
    /// collapsed folder hides, opens that folder.
    mutating func stepIn(from id: FolderTree.Row.ID) -> FolderTree.Row.ID? {
        let listed = rows.contains { $0.id == id } ? id : closestRow(above: id)
        guard let index = rows.firstIndex(where: { $0.id == listed }),
              case .folder(let folder, let isCollapsed) = rows[index].content else { return nil }
        guard isCollapsed else { return rows[index + 1].id }
        setCollapsed(false, folder)
        return listed
    }

    /// The deepest listed folder above a row that a collapsed folder hides.
    func closestRow(above id: FolderTree.Row.ID) -> FolderTree.Row.ID? {
        let above = Set(FolderTree.folderIDs(above: id))
        return rows.last { row in
            guard case .folder(let folder, isCollapsed: true) = row.content else { return false }
            return folder.joinedIDs.contains(where: above.contains)
        }?.id
    }

    private mutating func updateRows() {
        rows = layout == .tree ? contents.tree.rows(collapsed: activeCollapsed) : contents.rows
    }
}

/// What the folder list has selected: the open file, and in Tree maybe a folder, which takes the
/// highlight while the file stays open.
struct FolderSelection: Equatable {
    var file: FolderEntry.ID?
    var folder: FolderTree.Folder.ID?

    var row: FolderTree.Row.ID? { folder ?? file }

    /// A pick in the list. Nil, from a click below the rows or a collapsed folder taking the highlighted
    /// row away, leaves the file open.
    mutating func pick(_ id: FolderTree.Row.ID?) {
        if let id, FolderTree.isFolder(id) { folder = id } else { self = FolderSelection(file: id ?? file) }
    }

    /// Moves off a highlighted folder that's no longer listed, to the collapsed one that hides it if there
    /// is one, and moves off a file the filter hides.
    mutating func update(for list: FolderList) {
        if let folder, !list.rows.contains(where: { $0.id == folder }) {
            self.folder = list.closestRow(above: folder)
        }
        if !list.visible.contains(where: { $0.id == file }) { file = list.visible.first?.id }
    }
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
