import Foundation

/// What a folder scan leaves out, besides `.git` directories (always skipped). Patterns come from
/// Settings ▸ Folders; ignored paths are pruned during the scan, so an ignored directory such as
/// `node_modules` is never walked.
struct FolderScanOptions: Sendable, Equatable {
    var ignorePatterns: [String]
    var honorGitignore: Bool

    static let ignorePatternsKey = "folderIgnorePatterns"
    static let honorGitignoreKey = "folderHonorGitignore"

    /// `.git` directories are always skipped and aren't listed here.
    static let defaultIgnorePatterns = [".DS_Store", "node_modules", ".build", "DerivedData"]
    /// The Settings text-field form of `defaultIgnorePatterns`: one pattern per line.
    static let defaultIgnorePatternsText = defaultIgnorePatterns.joined(separator: "\n")
    static let defaultHonorGitignore = true

    /// Built-in patterns, without `.gitignore` (which needs git and a repository).
    static let standard = FolderScanOptions(ignorePatterns: defaultIgnorePatterns, honorGitignore: false)
    static let unfiltered = FolderScanOptions(ignorePatterns: [], honorGitignore: false)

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
/// - Not supported: `**` (it acts like `*`) and `!` negation.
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
            // fnmatch compares bytes, so compare precomposed (NFC) forms on both sides.
            var pattern = raw.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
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
        guard !rules.isEmpty else { return false }
        let path = relativePath.precomposedStringWithCanonicalMapping
        let name = (path as NSString).lastPathComponent
        return rules.contains { rule in
            if rule.directoryOnly && !isDirectory { return false }
            if rule.matchesPath {
                return fnmatch(rule.pattern, path, FNM_PATHNAME) == 0
            }
            return fnmatch(rule.pattern, name, 0) == 0
        }
    }
}

/// Paths git ignores (per `.gitignore`, `.git/info/exclude`, and `core.excludesFile`) in one
/// compared folder, relative to it. Tracked files are never ignored, matching git. These describe
/// only that folder; the scanner decides how they combine with the other side.
struct GitIgnoredPaths: Sendable, Equatable {
    var files: Set<String> = []
    var directories: Set<String> = []

    var isEmpty: Bool { files.isEmpty && directories.isEmpty }

    /// Whether git ignores `relativePath`, directly or because a folder above it is ignored.
    func ignores(relativePath rawPath: String, isDirectory: Bool) -> Bool {
        guard !isEmpty else { return false }
        let relativePath = rawPath.precomposedStringWithCanonicalMapping
        if isDirectory ? directories.contains(relativePath) : files.contains(relativePath) { return true }
        guard !directories.isEmpty else { return false }
        var ancestor = Substring(relativePath)
        while let slash = ancestor.lastIndex(of: "/") {
            ancestor = ancestor[..<slash]
            if directories.contains(String(ancestor)) { return true }
        }
        return false
    }

    /// Parses `git ls-files -z --others --ignored --exclude-standard --directory`, run in the
    /// compared folder. Directories end in `/`. `./` means the folder itself is ignored; that is
    /// dropped, because the person chose that folder on purpose and ignoring it would hide
    /// everything. With `--directory` git also lists an untracked directory whose *current*
    /// contents are all ignored as the directory itself; that is true of this folder only, which
    /// is why the scanner never applies these paths to the other side.
    static func parse(lsFilesOutput output: String) -> GitIgnoredPaths {
        var result = GitIgnoredPaths()
        for record in output.split(separator: "\0", omittingEmptySubsequences: true) {
            // Git on macOS reports precomposed (NFC) paths; lookups use NFC too.
            var path = String(record).precomposedStringWithCanonicalMapping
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
    /// work tree; throws when it is but git fails. Git only runs when a `.git` entry exists in
    /// `root` or above it, so plain folders never launch git (or the developer-tools prompt).
    static func load(root: URL) throws -> GitIgnoredPaths? {
        guard hasGitEntry(atOrAbove: root), GitRepository.isRepository(root) else { return nil }
        let repo = GitRepository(url: root)
        // A folder inside an ignored folder (repo/build/v1) is one the person chose on purpose, so
        // it is compared in full; ls-files would also fail there ("not superset of prefix").
        // check-ignore exits 0 only when the path is ignored.
        if (try? repo.run(["check-ignore", "-q", "."])) != nil { return nil }
        let data = try repo.runData(
            ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
            timeout: 30)
        return parse(lsFilesOutput: String(decoding: data, as: UTF8.self))
    }

    static func hasGitEntry(atOrAbove root: URL) -> Bool {
        // Walk path strings, not URLs: on macOS, deleting the last component of file:/// yields
        // file:///../ (and so on forever) instead of stopping at the root.
        var directory = root.resolvingSymlinksInPath().standardizedFileURL.path
        while true {
            let candidate = (directory as NSString).appendingPathComponent(".git")
            if FileManager.default.fileExists(atPath: candidate) { return true }
            let parent = (directory as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == directory { return false }
            directory = parent
        }
    }
}

enum FolderSortKey: String, CaseIterable, Identifiable, Sendable {
    case path, name, status, size, modified, tests

    var id: String { rawValue }

    var label: String {
        switch self {
        case .path: return "Path"
        case .name: return "Name"
        case .status: return "Status"
        case .size: return "Size"
        case .modified: return "Date Modified"
        case .tests: return "Tests First"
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
        case .unknown: return 3
        case .identical: return 4
        }
    }
}

extension FolderEntry {
    /// Sorts for the folder file list. Path order is plain code-point order (folders stay together,
    /// as before sorting existed); name order is Finder-like. Ties fall back to path order,
    /// whatever the direction, so the order is stable. Entries without a size or date
    /// (unreadable) always sort last. Can be slow for very large folders: call it off the main
    /// actor.
    static func sorted(_ entries: [FolderEntry], by key: FolderSortKey, ascending: Bool) -> [FolderEntry] {
        func directed(_ result: ComparisonResult) -> ComparisonResult {
            guard !ascending else { return result }
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }
        func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
            lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
        }
        func compareOptional<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
            switch (lhs, rhs) {
            case let (l?, r?): return directed(compare(l, r))
            case (nil, nil): return .orderedSame
            case (nil, _): return .orderedDescending   // missing values last in both directions
            case (_, nil): return .orderedAscending
            }
        }

        if key == .tests {
            // Named once per file rather than once per comparison. Descending puts tests last.
            let byPath = entries.sorted { $0.relativePath < $1.relativePath }
            let tests = Set(byPath.map(\.relativePath).filter(TestFile.isTest))
            let isTest = byPath.filter { tests.contains($0.relativePath) }
            let isNot = byPath.filter { !tests.contains($0.relativePath) }
            return ascending ? isTest + isNot : isNot + isTest
        }

        return entries.sorted { lhs, rhs in
            let primary: ComparisonResult
            switch key {
            case .path, .tests:
                return ascending ? lhs.relativePath < rhs.relativePath : lhs.relativePath > rhs.relativePath
            case .name:
                primary = directed(lhs.name.localizedStandardCompare(rhs.name))
            case .status:
                primary = directed(compare(lhs.status.sortRank, rhs.status.sortRank))
            case .size:
                primary = compareOptional(lhs.size, rhs.size)
            case .modified:
                primary = compareOptional(lhs.modified, rhs.modified)
            }
            if primary != .orderedSame { return primary == .orderedAscending }
            return lhs.relativePath < rhs.relativePath
        }
    }
}
