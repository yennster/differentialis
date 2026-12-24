import Foundation
import UniformTypeIdentifiers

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

    var name: String { (relativePath as NSString).lastPathComponent }
    var directory: String { (relativePath as NSString).deletingLastPathComponent }
}

struct FolderScanResult {
    var entries: [FolderEntry]
    var issues: [String]
    /// Relative paths left out by ignore patterns or `.gitignore`, from either side, sorted. An
    /// ignored directory that was skipped counts once; its contents are never walked.
    var ignored: [String] = []
}

enum FolderScanner {
    static func scan(a: URL, b: URL, options: FolderScanOptions = .standard) -> [FolderEntry] {
        scanDetailed(a: a, b: b, options: options).entries
    }

    /// Scans both folders. Checks `Task.isCancelled` as it goes; a cancelled scan returns early
    /// with partial results that the caller must discard.
    static func scanDetailed(a: URL, b: URL, options: FolderScanOptions = .standard) -> FolderScanResult {
        // Resolve symlinks on the root folders up front: FileManager's enumerator resolves them on
        // macOS (e.g. /tmp -> /private/tmp), so an unresolved prefix would drop every entry.
        let resolvedA = a.resolvingSymlinksInPath().standardizedFileURL
        let resolvedB = b.resolvingSymlinksInPath().standardizedFileURL
        let rules = FolderIgnoreRules(patterns: options.ignorePatterns)
        // Each side's .gitignore describes only that side: a path is left out when it is ignored on
        // every side that has it. So a file one checkout ignores but the other tracks is still
        // compared, and a folder outside any repository never has files ignored by git.
        var gitIgnored: [GitIgnoredPaths?] = [nil, nil]
        var issues: [String] = []
        if options.honorGitignore {
            for (index, (root, side)) in [(resolvedA, "A"), (resolvedB, "B")].enumerated() {
                do {
                    gitIgnored[index] = try GitIgnoredPaths.load(root: root)
                } catch {
                    issues.append("Side \(side) · couldn’t read .gitignore rules: \(error.localizedDescription)")
                }
            }
        }
        let aSide = Side(root: resolvedA, label: "A", gitIgnored: gitIgnored[0])
        let bSide = Side(root: resolvedB, label: "B", gitIgnored: gitIgnored[1])
        let aInventory = relativeFiles(side: aSide, other: bSide, rules: rules)
        let bInventory = relativeFiles(side: bSide, other: aSide, rules: rules)
        var ignored = aInventory.ignored.union(bInventory.ignored)
        var allPaths: [String] = []
        for path in Set(aInventory.files.keys).union(bInventory.files.keys) {
            let inA = aInventory.files[path], inB = bInventory.files[path]
            if (inA?.gitIgnored ?? true) && (inB?.gitIgnored ?? true) {
                ignored.insert(path)
            } else {
                allPaths.append(path)
            }
        }
        allPaths.sort()

        var entries: [FolderEntry] = []
        var compareErrors: [String] = []
        entries.reserveCapacity(allPaths.count)
        for path in allPaths {
            if Task.isCancelled { break }
            let inA = aInventory.files[path]
            let inB = bInventory.files[path]
            let status: FolderStatus
            var readError: String?
            var unreadableReason: String?
            switch (inA, inB) {
            case let (lhs?, rhs?):
                do {
                    status = try filesEqual(lhs.url, rhs.url) ? .identical : .modified
                } catch {
                    status = .modified
                    readError = "Couldn’t compare \(path): \(error.localizedDescription)"
                }
            case (_?, nil):
                if let reason = bInventory.unreadableReason(covering: path) {
                    status = .unknown
                    unreadableReason = reason
                } else {
                    status = .removed
                }
            case (nil, _?):
                if let reason = aInventory.unreadableReason(covering: path) {
                    status = .unknown
                    unreadableReason = reason
                } else {
                    status = .added
                }
            case (nil, nil):
                status = .identical
            }
            let info = inB ?? inA
            if let readError { compareErrors.append(readError) }
            entries.append(FolderEntry(relativePath: path, status: status, isImage: isImage(path),
                                       error: readError ?? unreadableReason,
                                       size: info?.size, modified: info?.modified,
                                       aURL: inA?.url, bURL: inB?.url,
                                       aIsSymlink: inA?.isSymlink ?? false,
                                       bIsSymlink: inB?.isSymlink ?? false))
        }
        // A row under an unreadable folder points at that folder's scan issue; it isn't an issue of
        // its own, so a large unreadable folder still counts once.
        return FolderScanResult(entries: entries,
                                issues: issues + aInventory.issues + bInventory.issues + compareErrors,
                                ignored: ignored.sorted())
    }

    private struct Side {
        var root: URL
        var label: String
        /// Nil when not honoring .gitignore or the folder isn't in a git work tree.
        var gitIgnored: GitIgnoredPaths?

        func gitIgnores(_ relativePath: String, isDirectory: Bool) -> Bool {
            gitIgnored?.ignores(relativePath: relativePath, isDirectory: isDirectory) ?? false
        }

        func hasDirectory(_ relativePath: String) -> Bool {
            FolderScanner.directoryExists(root.appendingPathComponent(relativePath, isDirectory: true))
        }
    }

    private static func directoryExists(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private struct FileInfo {
        var url: URL
        var size: Int64?
        var modified: Date?
        var isSymlink = false
        /// Git ignores this file on its own side; it is left out only if the other side's copy
        /// (if any) is ignored too.
        var gitIgnored = false
    }

    private struct Inventory {
        var files: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
        /// Relative paths (directories, or files whose details couldn't be read) that this side
        /// failed to enumerate, mapped to the row text shown for files under them. "" is the root.
        var unreadable: [String: String] = [:]

        /// Why a file missing from this side may still exist here: it lies at or under a path this
        /// side couldn't read. Nil when this side's listing can be trusted for `path`.
        func unreadableReason(covering path: String) -> String? {
            guard !unreadable.isEmpty else { return nil }
            if let reason = unreadable[""] ?? unreadable[path] { return reason }
            var parent = path
            while let slash = parent.lastIndex(of: "/") {
                parent = String(parent[..<slash])
                if let reason = unreadable[parent] { return reason }
            }
            return nil
        }
    }

    private static func relativeFiles(side: Side, other: Side, rules: FolderIgnoreRules) -> Inventory {
        var result: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
        var unreadable: [String: String] = [:]
        let label = side.label
        let rootPath = side.root.standardizedFileURL.path
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        // Canonicalize to NFC so paths from HFS+/archives (NFD) and APFS (NFC) pair
        // deterministically and match FolderIgnoreRules / GitIgnoredPaths.
        func relativePath(_ url: URL) -> String? {
            let full = url.standardizedFileURL.path
            if full == rootPath { return "" }
            guard full.hasPrefix(prefix) else { return nil }
            return String(full.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping
        }
        func markUnreadable(_ url: URL) {
            guard let relative = relativePath(url) else { return }
            unreadable[relative] = unreadableNote(side: label, relativePath: relative)
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
                                      .fileSizeKey, .contentModificationDateKey]
        // Show hidden files and package contents. Treating packages as opaque made two folders that
        // differed only inside an app/bundle package appear identical.
        guard let enumerator = FileManager.default.enumerator(
            at: side.root, includingPropertiesForKeys: keys,
            options: [], errorHandler: { url, error in
                issues.append("Side \(label) · \(url.path): \(error.localizedDescription)")
                markUnreadable(url)
                return true
            }) else {
            return Inventory(issues: ["Side \(label) couldn’t be read: \(side.root.path)"],
                             unreadable: ["": unreadableNote(side: label, relativePath: "")])
        }

        // Folders actually walked, swept afterwards for broken links (see below).
        var walkedDirectories: [URL] = [side.root]
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: Set(keys))
            } catch {
                issues.append("Side \(label) · \(url.path): \(error.localizedDescription)")
                markUnreadable(url)
                continue
            }
            guard let relative = relativePath(url), !relative.isEmpty else { continue }
            // A symlink to a directory is not walked by the enumerator, so it is matched as a file.
            let isDirectory = values.isDirectory == true && values.isSymbolicLink != true
            // Prune ignored directories before descending: walking .git or node_modules would
            // swamp the scan. .git directories are always skipped, whatever the patterns say.
            if isDirectory && url.lastPathComponent == ".git" {
                // Not counted as "ignored": it is never part of a comparison, patterns or not.
                enumerator.skipDescendants()
                continue
            }
            if rules.matches(relativePath: relative, isDirectory: isDirectory) {
                if isDirectory { enumerator.skipDescendants() }
                ignored.insert(relative)
                continue
            }
            let gitIgnored = side.gitIgnores(relative, isDirectory: isDirectory)
            if isDirectory {
                // Skip a git-ignored directory only when the other side can't contribute files
                // under it: it has nothing there, or git ignores it there too.
                if gitIgnored, !other.hasDirectory(relative) || other.gitIgnores(relative, isDirectory: true) {
                    enumerator.skipDescendants()
                    ignored.insert(relative)
                } else {
                    walkedDirectories.append(url)
                }
                continue
            }
            let isRegular = values.isRegularFile == true
            // A broken link reports neither key, so ask `lstat` directly rather than drop it.
            let isSymlink = values.isSymbolicLink == true
                || (!isRegular && ComparisonSource.itemType(atPath: url.path) == .typeSymbolicLink)
            guard isRegular || isSymlink else { continue }
            result[relative] = FileInfo(url: url, size: values.fileSize.map(Int64.init),
                                        modified: values.contentModificationDate,
                                        isSymlink: isSymlink, gitIgnored: gitIgnored)
        }
        // The enumerator leaves out a symbolic link whose destination doesn't exist, without an
        // error. Such a link is still part of the folder, so list each walked folder's entries and
        // add the links it missed.
        let fm = FileManager.default
        for directory in walkedDirectories {
            if Task.isCancelled { break }
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names {
                let url = directory.appendingPathComponent(name, isDirectory: false)
                guard let relative = relativePath(url), !relative.isEmpty, result[relative] == nil,
                      !ignored.contains(relative),
                      ComparisonSource.itemType(atPath: url.path) == .typeSymbolicLink else { continue }
                if rules.matches(relativePath: relative, isDirectory: false) {
                    ignored.insert(relative)
                    continue
                }
                let attributes = try? fm.attributesOfItem(atPath: url.path)
                result[relative] = FileInfo(url: url, size: (attributes?[.size] as? NSNumber)?.int64Value,
                                            modified: attributes?[.modificationDate] as? Date,
                                            isSymlink: true,
                                            gitIgnored: side.gitIgnores(relative, isDirectory: false))
            }
        }
        return Inventory(files: result, issues: issues, ignored: ignored, unreadable: unreadable)
    }

    private static func unreadableNote(side: String, relativePath: String) -> String {
        let shown = relativePath.isEmpty ? "the folder" : "“\(relativePath)”"
        return "Not compared: side \(side) couldn’t read \(shown). See scan issues."
    }

    private static func filesEqual(_ a: URL, _ b: URL) throws -> Bool {
        // `lstat`: resource values report nothing for a broken link.
        let aLink = ComparisonSource.itemType(atPath: a.path) == .typeSymbolicLink
        let bLink = ComparisonSource.itemType(atPath: b.path) == .typeSymbolicLink
        if aLink || bLink {
            // Compare link destinations rather than following the links.
            guard aLink == bLink else { return false }
            let aDest = try FileManager.default.destinationOfSymbolicLink(atPath: a.path)
            let bDest = try FileManager.default.destinationOfSymbolicLink(atPath: b.path)
            return aDest == bDest
        }
        return try contentsEqual(a, b)
    }

    /// Streams both files in 1 MB chunks, bailing at the first mismatch — constant memory and an
    /// early exit, instead of loading each entire file into RAM to hash it.
    private static func contentsEqual(_ a: URL, _ b: URL) throws -> Bool {
        let aSize = try a.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let bSize = try b.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let aSize, let bSize, aSize != bSize { return false }
        let fa = try FileHandle(forReadingFrom: a)
        let fb = try FileHandle(forReadingFrom: b)
        defer { try? fa.close(); try? fb.close() }
        let chunk = 1 << 20
        while true {
            // A superseded scan stops mid-file; its result is discarded anyway.
            if Task.isCancelled { return false }
            let da = try fa.read(upToCount: chunk) ?? Data()
            let db = try fb.read(upToCount: chunk) ?? Data()
            if da != db { return false }
            if da.isEmpty { return true }   // both reached EOF together with all chunks equal
        }
    }

    private static func isImage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        // SVG opens as a text diff (see `ComparisonSource.kind`), so it gets the text icon too.
        guard let type = UTType(filenameExtension: ext), !type.conforms(to: .svg) else { return false }
        return type.conforms(to: .image)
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
