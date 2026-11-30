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

    var id: String { relativePath }

    var name: String { (relativePath as NSString).lastPathComponent }
    var directory: String { (relativePath as NSString).deletingLastPathComponent }
}

struct FolderScanResult {
    var entries: [FolderEntry]
    var issues: [String]
    /// Relative paths left out by ignore patterns or `.gitignore`, from either side, sorted. An
    /// ignored directory counts once; its contents are never walked.
    var ignored: [String] = []
}

enum FolderScanner {
    static func scan(a: URL, b: URL, options: FolderScanOptions = .standard) -> [FolderEntry] {
        scanDetailed(a: a, b: b, options: options).entries
    }

    static func scanDetailed(a: URL, b: URL, options: FolderScanOptions = .standard) -> FolderScanResult {
        let rules = FolderIgnoreRules(patterns: options.ignorePatterns)
        // Each side's .gitignore applies to both sides, so a build folder ignored in one checkout
        // doesn't show up as "added" from a plain copy of it on the other side.
        var gitIgnored = GitIgnoredPaths()
        var issues: [String] = []
        if options.honorGitignore {
            for (root, side) in [(a, "A"), (b, "B")] {
                do {
                    if let paths = try GitIgnoredPaths.load(root: root) { gitIgnored.formUnion(paths) }
                } catch {
                    issues.append("Side \(side) · couldn’t read .gitignore rules: \(error.localizedDescription)")
                }
            }
        }
        let filter = IgnoreFilter(rules: rules, gitIgnored: gitIgnored)
        let aInventory = relativeFiles(root: a, side: "A", filter: filter)
        let bInventory = relativeFiles(root: b, side: "B", filter: filter)
        let allPaths = Set(aInventory.files.keys).union(bInventory.files.keys).sorted()

        let entries = allPaths.map { path in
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
            return FolderEntry(relativePath: path, status: status, isImage: isImage(path), error: readError,
                               size: info?.size, modified: info?.modified)
        }
        return FolderScanResult(entries: entries,
                                issues: issues + aInventory.issues + bInventory.issues
                                    + entries.compactMap(\.error),
                                ignored: aInventory.ignored.union(bInventory.ignored).sorted())
    }

    private struct FileInfo {
        var url: URL
        var size: Int64?
        var modified: Date?
    }

    private struct Inventory {
        var files: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
    }

    private struct IgnoreFilter {
        var rules: FolderIgnoreRules
        var gitIgnored: GitIgnoredPaths

        func ignores(_ relativePath: String, isDirectory: Bool) -> Bool {
            rules.matches(relativePath: relativePath, isDirectory: isDirectory)
                || gitIgnored.contains(relativePath: relativePath, isDirectory: isDirectory)
        }
    }

    private static func relativeFiles(root: URL, side: String, filter: IgnoreFilter) -> Inventory {
        var result: [String: FileInfo] = [:]
        var issues: [String] = []
        var ignored: Set<String> = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
                                      .fileSizeKey, .contentModificationDateKey]
        // Show hidden files and package contents. Treating packages as opaque made two folders that
        // differed only inside an app/bundle package appear identical.
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [], errorHandler: { url, error in
                issues.append("Side \(side) · \(url.path): \(error.localizedDescription)")
                return true
            }) else {
            return Inventory(issues: ["Side \(side) couldn’t be read: \(root.path)"])
        }

        let prefix = root.standardizedFileURL.path + "/"
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: Set(keys))
            } catch {
                issues.append("Side \(side) · \(url.path): \(error.localizedDescription)")
                continue
            }
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(prefix) else { continue }
            let relative = String(full.dropFirst(prefix.count))
            // A symlink to a directory is not walked by the enumerator, so it is matched as a file.
            let isDirectory = values.isDirectory == true && values.isSymbolicLink != true
            // Prune ignored directories (.git, node_modules, …) before descending: walking them
            // would swamp the scan.
            if filter.ignores(relative, isDirectory: isDirectory) {
                if isDirectory { enumerator.skipDescendants() }
                ignored.insert(relative)
                continue
            }
            let isRegular = values.isRegularFile == true
            let isSymlink = values.isSymbolicLink == true
            guard isRegular || isSymlink else { continue }
            result[relative] = FileInfo(url: url, size: values.fileSize.map(Int64.init),
                                        modified: values.contentModificationDate)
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
            let da = try fa.read(upToCount: chunk) ?? Data()
            let db = try fb.read(upToCount: chunk) ?? Data()
            if da != db { return false }
            if da.isEmpty { return true }   // both reached EOF together with all chunks equal
        }
    }

    private static func isImage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return UTType(filenameExtension: ext)?.conforms(to: .image) ?? false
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
