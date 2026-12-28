import Foundation

enum FolderStatus: Hashable, CaseIterable {
    /// `unknown`: the file is on one side, but the other side's folder that would hold it couldn't
    /// be read, so it is neither known to be added/removed nor known to match.
    case identical, modified, added, removed, unknown

    var label: String {
        switch self {
        case .identical: return "Identical"
        case .modified: return "Modified"
        case .added: return "Added"
        case .removed: return "Removed"
        case .unknown: return "Unknown"
        }
    }
    var isChange: Bool { self != .identical }
}

struct FolderEntry: Identifiable, Hashable {
    var relativePath: String
    var status: FolderStatus
    var isImage: Bool
    /// Why the row can't be trusted: a compare error (also a scan issue), or for `.unknown` a note
    /// naming the folder the other side couldn't read (that folder is the scan issue).
    var error: String? = nil
    /// Size and content-modification date for sorting: side B's when the file is there (the newer
    /// side), otherwise side A's. Nil when unreadable.
    var size: Int64? = nil
    var modified: Date? = nil
    /// Exact on-disk URLs from each side's inventory (preserving filesystem spelling, e.g. NFC vs
    /// NFD, even though `relativePath` is canonically precomposed).
    var aURL: URL? = nil
    var bURL: URL? = nil
    /// Whether each side's item is a symbolic link (false for a side that has no item).
    var aIsSymlink = false
    var bIsSymlink = false

    var id: String { relativePath }
    var isSymlink: Bool { aIsSymlink || bIsSymlink }
    /// Whether the row opens a link's destination path rather than file contents (see
    /// `comparison(aRoot:bRoot:)`). Only these rows show the link icon: `--dir-diff` links to
    /// working-tree files open their contents and look like ordinary files.
    var opensLinkPath: Bool {
        guard let url = aURL ?? bURL else { return false }
        if aIsSymlink && bIsSymlink { return true }
        if aIsSymlink { return Self.source(at: url, isSymlink: true, otherIsSymlink: false) != .file(url) }
        if bIsSymlink, let bURL { return Self.source(at: bURL, isSymlink: true, otherIsSymlink: false) != .file(bURL) }
        return false
    }

    var name: String { Self.split(relativePath).name }
    var directory: String { Self.split(relativePath).directory }

    /// Splits at the last `/` byte: a name starting with a combining mark forms one `Character` with it.
    static func split(_ path: String) -> (directory: String, name: String) {
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")) else { return ("", path) }
        return (String(path[..<slash]), String(path[path.utf8.index(after: slash)...]))
    }
}

extension FolderEntry {
    /// The comparison a row opens. A symbolic link compares its destination path (`.symlink`), as
    /// the scan's status does, so a link to a folder never opens a nested folder comparison and a
    /// broken link still opens. The exception is a link to a file facing a non-link (or nothing):
    /// `git difftool --dir-diff` puts links to working-tree files on one side, and those must
    /// compare the files' contents.
    func comparison(aRoot: URL, bRoot: URL) -> Comparison {
        let aURL = aURL ?? aRoot.appendingPathComponent(relativePath)
        let bURL = bURL ?? bRoot.appendingPathComponent(relativePath)
        let a = Self.source(at: aURL, isSymlink: aIsSymlink, otherIsSymlink: bIsSymlink)
        let b = Self.source(at: bURL, isSymlink: bIsSymlink, otherIsSymlink: aIsSymlink)
        switch status {
        case .added:
            return Comparison.make(a: .empty(name: name), b: b, title: relativePath)
        case .removed:
            return Comparison.make(a: a, b: .empty(name: name), title: relativePath)
        case .modified, .identical, .unknown:
            // An unknown entry's missing side is in a folder that couldn't be read: opening it shows
            // that read error instead of presenting the file as added or removed.
            return Comparison.make(a: a, b: b, title: relativePath)
        }
    }

    /// What the row compares on each side; nil for an absent one.
    var reviewSources: (a: ComparisonSource?, b: ComparisonSource?) {
        (aURL.map { Self.source(at: $0, isSymlink: aIsSymlink, otherIsSymlink: bIsSymlink) },
         bURL.map { Self.source(at: $0, isSymlink: bIsSymlink, otherIsSymlink: aIsSymlink) })
    }

    fileprivate static func source(at url: URL, isSymlink: Bool, otherIsSymlink: Bool) -> ComparisonSource {
        guard isSymlink else { return .file(url) }
        if !otherIsSymlink {
            // `fileExists` follows the link: true and not a folder means it reaches a file.
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                return .file(url)
            }
        }
        return .symlink(url)
    }
}

extension FolderStatus {
    var letter: String {
        switch self {
        case .identical: return "="
        case .modified: return "M"
        case .added: return "A"
        case .removed: return "D"
        case .unknown: return "?"
        }
    }
}
