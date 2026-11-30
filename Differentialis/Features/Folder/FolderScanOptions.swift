import Foundation

/// What a folder scan leaves out. Patterns come from Settings ▸ Folders; ignored paths are pruned
/// during the scan, so an ignored directory such as `node_modules` is never walked.
struct FolderScanOptions: Sendable, Equatable {
    var ignorePatterns: [String]
    var honorGitignore: Bool

    static let ignorePatternsKey = "folderIgnorePatterns"
    static let honorGitignoreKey = "folderHonorGitignore"

    static let defaultIgnorePatterns = [".DS_Store", ".git", "node_modules", ".build", "DerivedData"]
    /// The Settings text-field form of `defaultIgnorePatterns`: one pattern per line.
    static let defaultIgnorePatternsText = defaultIgnorePatterns.joined(separator: "\n")
    static let defaultHonorGitignore = true

    /// Built-in patterns, without `.gitignore` (which needs git and a repository).
    static let standard = FolderScanOptions(ignorePatterns: defaultIgnorePatterns, honorGitignore: false)
    static let none = FolderScanOptions(ignorePatterns: [], honorGitignore: false)

    init(ignorePatterns: [String], honorGitignore: Bool) {
        self.ignorePatterns = ignorePatterns
        self.honorGitignore = honorGitignore
    }

    /// Parses the Settings text: one pattern per line; blank lines and `#` comments are skipped.
    init(patternsText: String, honorGitignore: Bool) {
        self.init(ignorePatterns: Self.parsePatterns(patternsText), honorGitignore: honorGitignore)
    }

    static func parsePatterns(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}

/// Glob-style ignore patterns, in the spirit of `.gitignore` but deliberately smaller:
/// - `*`, `?`, and `[…]` wildcards (`fnmatch`).
/// - A pattern without `/` matches a file or directory **name** at any depth (`*.log`, `.DS_Store`).
/// - A pattern containing `/` matches the path relative to the compared folder (`docs/build`);
///   a leading `/` is allowed and means the same thing. `*` does not cross `/`.
/// - A trailing `/` matches directories only (`build/`).
struct FolderIgnoreRules: Sendable {
    private struct Rule: Sendable {
        var pattern: String
        var matchesPath: Bool
        var directoryOnly: Bool
    }

    private let rules: [Rule]

    var isEmpty: Bool { rules.isEmpty }

    init(patterns: [String]) {
        rules = patterns.compactMap { raw in
            var pattern = raw.trimmingCharacters(in: .whitespaces)
            var directoryOnly = false
            while pattern.hasSuffix("/") {
                directoryOnly = true
                pattern.removeLast()
            }
            var matchesPath = pattern.contains("/")
            while pattern.hasPrefix("/") {
                matchesPath = true
                pattern.removeFirst()
            }
            guard !pattern.isEmpty else { return nil }
            return Rule(pattern: pattern, matchesPath: matchesPath, directoryOnly: directoryOnly)
        }
    }

    /// Whether `relativePath` (no leading `/`) is ignored.
    func matches(relativePath: String, isDirectory: Bool) -> Bool {
        let name = (relativePath as NSString).lastPathComponent
        return rules.contains { rule in
            if rule.directoryOnly && !isDirectory { return false }
            if rule.matchesPath {
                return fnmatch(rule.pattern, relativePath, FNM_PATHNAME) == 0
            }
            return fnmatch(rule.pattern, name, 0) == 0
        }
    }
}

/// Paths git ignores (per `.gitignore`, `.git/info/exclude`, and `core.excludesFile`), relative to
/// one compared folder. Tracked files are never ignored, matching git.
struct GitIgnoredPaths: Sendable, Equatable {
    var files: Set<String> = []
    var directories: Set<String> = []

    var isEmpty: Bool { files.isEmpty && directories.isEmpty }

    mutating func formUnion(_ other: GitIgnoredPaths) {
        files.formUnion(other.files)
        directories.formUnion(other.directories)
    }

    func contains(relativePath: String, isDirectory: Bool) -> Bool {
        isDirectory ? directories.contains(relativePath) : files.contains(relativePath)
    }

    /// Parses `git ls-files -z --others --ignored --exclude-standard --directory`, run in the
    /// compared folder. Directories end in `/`. `./` means the folder itself is ignored; that is
    /// dropped, because the person chose that folder on purpose and ignoring it would hide
    /// everything. With `--directory` git lists an untracked directory whose contents are all
    /// ignored as the directory itself, which prunes exactly the same files.
    static func parse(lsFilesOutput output: String) -> GitIgnoredPaths {
        var result = GitIgnoredPaths()
        for record in output.split(separator: "\0", omittingEmptySubsequences: true) {
            var path = String(record)
            if path.hasSuffix("/") {
                path.removeLast()
                if path.isEmpty || path == "." { continue }
                result.directories.insert(path)
            } else {
                result.files.insert(path)
            }
        }
        return result
    }

    /// Asks git which paths under `root` are ignored. Returns nil when `root` isn't inside a git
    /// work tree; throws when it is but git fails.
    static func load(root: URL) throws -> GitIgnoredPaths? {
        let repo = GitRepository(url: root)
        guard GitRepository.isRepository(root) else { return nil }
        let data = try repo.runData(
            ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
            timeout: 30)
        return parse(lsFilesOutput: String(decoding: data, as: UTF8.self))
    }
}

enum FolderSortKey: String, CaseIterable, Identifiable, Sendable {
    case path, name, status, size, modified

    var id: String { rawValue }

    var label: String {
        switch self {
        case .path: return "Path"
        case .name: return "Name"
        case .status: return "Status"
        case .size: return "Size"
        case .modified: return "Date Modified"
        }
    }

    /// Largest and newest first; names and paths A to Z.
    var defaultAscending: Bool { self != .size && self != .modified }
}

extension FolderStatus {
    /// Sort rank: the changes that usually need attention first.
    var sortRank: Int {
        switch self {
        case .modified: return 0
        case .added: return 1
        case .removed: return 2
        case .identical: return 3
        }
    }
}

extension FolderEntry {
    /// Sorts for the folder file list. Ties fall back to the path, A to Z, whatever the direction,
    /// so the order is stable. Entries without a size or date (unreadable) always sort last.
    static func sorted(_ entries: [FolderEntry], by key: FolderSortKey, ascending: Bool) -> [FolderEntry] {
        func pathOrder(_ lhs: FolderEntry, _ rhs: FolderEntry) -> ComparisonResult {
            lhs.relativePath.localizedStandardCompare(rhs.relativePath)
        }
        func directed(_ result: ComparisonResult) -> ComparisonResult {
            guard !ascending else { return result }
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }

        func compareOptional<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
            switch (lhs, rhs) {
            case let (l?, r?):
                if l == r { return .orderedSame }
                return directed(l < r ? .orderedAscending : .orderedDescending)
            case (nil, nil): return .orderedSame
            case (nil, _): return .orderedDescending   // missing values last in both directions
            case (_, nil): return .orderedAscending
            }
        }
        return entries.sorted { lhs, rhs in
            let primary: ComparisonResult
            switch key {
            case .path:
                primary = directed(pathOrder(lhs, rhs))
            case .name:
                primary = directed(lhs.name.localizedStandardCompare(rhs.name))
            case .status:
                primary = directed(lhs.status.sortRank == rhs.status.sortRank ? .orderedSame
                    : (lhs.status.sortRank < rhs.status.sortRank ? .orderedAscending : .orderedDescending))
            case .size:
                primary = compareOptional(lhs.size, rhs.size)
            case .modified:
                primary = compareOptional(lhs.modified, rhs.modified)
            }
            if primary != .orderedSame { return primary == .orderedAscending }
            let tie = pathOrder(lhs, rhs)
            if tie != .orderedSame { return tie == .orderedAscending }
            return lhs.relativePath < rhs.relativePath   // distinct paths can compare equal when localized
        }
    }
}
