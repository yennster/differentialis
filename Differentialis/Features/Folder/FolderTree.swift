import Foundation

/// The folder list as a tree: every folder's rows follow it, folders before files. A folder that holds
/// nothing but one other folder shares its row (`Sources/Rocket`), so deep trees stay narrow.
struct FolderTree {
    /// What's in a folder and everything below it, by the badge each file's row has.
    struct Counts: Equatable {
        var added = 0
        var removed = 0
        var modified = 0
        /// Files that couldn't be compared, whatever their status.
        var problems = 0

        mutating func add(_ entry: FolderEntry) {
            if entry.error != nil || entry.status == .unknown {
                problems += 1
                return
            }
            switch entry.status {
            case .added: added += 1
            case .removed: removed += 1
            case .modified: modified += 1
            case .identical, .unknown: break
            }
        }

        mutating func add(_ other: Counts) {
            added += other.added
            removed += other.removed
            modified += other.modified
            problems += other.problems
        }
    }

    struct Folder: Identifiable, Equatable {
        /// The folders on this row, outermost first. The first names the row, so it stays the same row
        /// when a filter changes which folders are joined.
        var joinedIDs: [String]
        /// Each joined folder's own name.
        var names: [String]
        var relativePath: String
        var counts = Counts()

        /// Ends in `/`: a file on one side can have the path of a folder on the other.
        var id: String { joinedIDs[0] }
        var name: String { names.joined(separator: "/") }

        func isCollapsed(in collapsed: Set<String>) -> Bool {
            !collapsed.isEmpty && joinedIDs.contains(where: collapsed.contains)
        }
    }

    struct Row: Identifiable, Equatable {
        enum Content: Equatable {
            case folder(Folder, isCollapsed: Bool)
            case file(FolderEntry)
        }

        var content: Content
        var depth: Int

        var id: String {
            switch content {
            case .folder(let folder, _): return folder.id
            case .file(let entry): return entry.id
            }
        }
    }

    private enum Item {
        /// `end` is the index after the folder's last descendant.
        case folder(Folder, depth: Int, end: Int)
        case file(FolderEntry, depth: Int)
    }

    /// Every row, top to bottom, as if no folder were collapsed.
    private var items: [Item] = []
    private(set) var folders: [Folder] = []
    private(set) var files: [FolderEntry] = []

    init() {}

    /// `entries` arrive sorted, and files keep that order within their folder. Folders sort by their own
    /// name for Path and Name. For any other key a folder goes where its first file does, so the one
    /// with the largest or newest file comes first.
    init(_ entries: [FolderEntry], sortedBy key: FolderSortKey, ascending: Bool) {
        let root = Node(path: "", name: "")
        var nodes = ["": root]
        func node(_ path: String) -> Node {
            if let known = nodes[path] { return known }
            let (directory, name) = FolderEntry.split(path)
            let parent = node(directory)
            let new = Node(path: path, name: name)
            nodes[path] = new
            parent.folders.append(new)
            return new
        }
        for entry in entries { node(entry.directory).files.append(entry) }
        items.reserveCapacity(entries.count + nodes.count)
        files.reserveCapacity(entries.count)
        append(root, depth: 0, order: Self.order(key, ascending: ascending))
    }

    func rows(collapsed: Set<String>) -> [Row] {
        var rows: [Row] = []
        rows.reserveCapacity(items.count)
        var index = 0
        while index < items.count {
            switch items[index] {
            case .folder(let folder, let depth, let end):
                let isCollapsed = folder.isCollapsed(in: collapsed)
                rows.append(Row(content: .folder(folder, isCollapsed: isCollapsed), depth: depth))
                index = isCollapsed ? end : index + 1
            case .file(let entry, let depth):
                rows.append(Row(content: .file(entry), depth: depth))
                index += 1
            }
        }
        return rows
    }

    static func isFolder(_ id: Row.ID) -> Bool { id.utf8.last == UInt8(ascii: "/") }

    static func folderIDs(above entryID: FolderEntry.ID) -> [String] {
        entryID.utf8.indices.filter { entryID.utf8[$0] == UInt8(ascii: "/") }
            .map { String(entryID[..<$0]) + "/" }
    }

    // MARK: Building

    private final class Node {
        let path: String
        let name: String
        var folders: [Node] = []
        var files: [FolderEntry] = []

        init(path: String, name: String) {
            self.path = path
            self.name = name
        }
    }

    private static func order(_ key: FolderSortKey, ascending: Bool) -> ((Node, Node) -> Bool)? {
        switch key {
        case .path:
            return { ascending ? $0.name < $1.name : $0.name > $1.name }
        case .name:
            return { lhs, rhs in
                switch lhs.name.localizedStandardCompare(rhs.name) {
                case .orderedSame: return lhs.name < rhs.name
                case .orderedAscending: return ascending
                case .orderedDescending: return !ascending
                }
            }
        case .status, .size, .modified, .tests:
            return nil
        }
    }

    @discardableResult
    private mutating func append(_ node: Node, depth: Int, order: ((Node, Node) -> Bool)?) -> Counts {
        var counts = Counts()
        for child in order.map({ node.folders.sorted(by: $0) }) ?? node.folders {
            var last = child
            var folder = Folder(joinedIDs: [child.path + "/"], names: [child.name], relativePath: child.path)
            while last.files.isEmpty, last.folders.count == 1 {
                last = last.folders[0]
                folder.joinedIDs.append(last.path + "/")
                folder.names.append(last.name)
                folder.relativePath = last.path
            }
            let index = items.count, folderIndex = folders.count
            items.append(.folder(folder, depth: depth, end: index))
            folders.append(folder)
            folder.counts = append(last, depth: depth + 1, order: order)
            items[index] = .folder(folder, depth: depth, end: items.count)
            folders[folderIndex] = folder
            counts.add(folder.counts)
        }
        for entry in node.files {
            items.append(.file(entry, depth: depth))
            files.append(entry)
            counts.add(entry)
        }
        return counts
    }
}
