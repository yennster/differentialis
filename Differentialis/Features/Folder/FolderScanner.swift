import Foundation
import UniformTypeIdentifiers

enum FolderStatus: Hashable, CaseIterable {
    case identical, modified, added, removed

    var label: String {
        switch self {
        case .identical: return "Identical"
        case .modified: return "Modified"
        case .added: return "Added"
        case .removed: return "Removed"
        }
    }
    var isChange: Bool { self != .identical }
}

struct FolderEntry: Identifiable, Hashable {
    var relativePath: String
    var status: FolderStatus
    var isImage: Bool
    var error: String? = nil
    /// Size and content-modification date for sorting: side B's when the file is there (the newer
    /// side), otherwise side A's. Nil when unreadable.
    var size: Int64? = nil
    var modified: Date? = nil
    /// Exact on-disk URLs from each side's inventory (preserving filesystem spelling, e.g. NFC vs
    /// NFD, even though `relativePath` is canonically precomposed).
    var aURL: URL? = nil
    var bURL: URL? = nil

    var id: String { relativePath }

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
        entries.reserveCapacity(allPaths.count)
        for path in allPaths {
            if Task.isCancelled { break }
            let inA = aInventory.files[path]
            let inB = bInventory.files[path]
            let status: FolderStatus
            var readError: String?
            switch (inA, inB) {
            case let (lhs?, rhs?):
                do {
                    status = try filesEqual(lhs.url, rhs.url) ? .identical : .modified
                } catch {
                    status = .modified
                    readError = "Couldn’t compare \(path): \(error.localizedDescription)"
                }
            case (_?, nil):
                status = .removed
            case (nil, _?):
                status = .added
            case (nil, nil):
                status = .identical
            }
            let info = inB ?? inA
            entries.append(FolderEntry(relativePath: path, status: status, isImage: isImage(path),
                                       error: readError, size: info?.size, modified: info?.modified,
                                       aURL: inA?.url, bURL: inB?.url))
        }
        return FolderScanResult(entries: entries,
                                issues: issues + aInventory.issues + bInventory.issues
                                    + entries.compactMap(\.error),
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
        /// Git ignores this file on its own side; it is left out only if the other side's copy
        /// (if any) is ignored too.
        var gitIgnored = false
    }

    private struct Inventory {
        var files: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
    }

    private static func relativeFiles(side: Side, other: Side, rules: FolderIgnoreRules) -> Inventory {
        var result: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
        let label = side.label
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
                                      .fileSizeKey, .contentModificationDateKey]
        // Show hidden files and package contents. Treating packages as opaque made two folders that
        // differed only inside an app/bundle package appear identical.
        guard let enumerator = FileManager.default.enumerator(
            at: side.root, includingPropertiesForKeys: keys,
            options: [], errorHandler: { url, error in
                issues.append("Side \(label) · \(url.path): \(error.localizedDescription)")
                return true
            }) else {
            return Inventory(issues: ["Side \(label) couldn’t be read: \(side.root.path)"])
        }

        let rootPath = side.root.standardizedFileURL.path
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: Set(keys))
            } catch {
                issues.append("Side \(label) · \(url.path): \(error.localizedDescription)")
                continue
            }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(prefix) else { continue }
            // Canonicalize to NFC so paths from HFS+/archives (NFD) and APFS (NFC) pair
            // deterministically and match FolderIgnoreRules / GitIgnoredPaths.
            let relative = String(full.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping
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
                }
                continue
            }
            let isRegular = values.isRegularFile == true
            let isSymlink = values.isSymbolicLink == true
            guard isRegular || isSymlink else { continue }
            result[relative] = FileInfo(url: url, size: values.fileSize.map(Int64.init),
                                        modified: values.contentModificationDate,
                                        gitIgnored: gitIgnored)
        }
        return Inventory(files: result, issues: issues, ignored: ignored)
    }

    private static func filesEqual(_ a: URL, _ b: URL) throws -> Bool {
        let aLink = try a.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
        let bLink = try b.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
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

extension FolderStatus {
    var letter: String {
        switch self {
        case .identical: return "="
        case .modified: return "M"
        case .added: return "A"
        case .removed: return "D"
        }
    }
}
