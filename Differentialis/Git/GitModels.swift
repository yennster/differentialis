import Foundation

struct GitCommit: Identifiable, Hashable {
    let id: String          // full SHA
    var shortSHA: String
    var summary: String
    var author: String
    var date: Date
    var parents: [String]
    /// The branches and tags pointing at the commit (`git log`'s `%D`), in git's order. Empty
    /// where the history wasn't read with decorations, such as a file's history.
    var labels: [GitCommitLabel] = []
    /// When the commit was made, which a rebase, amend, or cherry-pick moves past `date` (the
    /// author date). Nil where it wasn't read.
    var committerDate: Date? = nil

    var firstParent: String? { parents.first }

    /// A name for the commit's exported patch, such as `1a2b3c4-Fix-the-parser.patch`. Only the
    /// subject's letters and digits are kept, so no subject can name a folder or a hidden file.
    var patchFileName: String {
        let words = summary.unicodeScalars.prefix(500).split { !CharacterSet.alphanumerics.contains($0) }
        let subject = words.map { String($0) }.joined(separator: "-").unicodeScalars.prefix(52)
        let name = "\(shortSHA)-\(String(subject))"
        return name.trimmingCharacters(in: CharacterSet(charactersIn: "-")) + ".patch"
    }
}

/// A branch, remote branch, tag, or detached HEAD pointing at a commit, as History shows it in a
/// small capsule. `isHead` marks the branch HEAD has checked out (`HEAD -> main`); a detached HEAD
/// is its own label, of kind `.head`.
struct GitCommitLabel: Hashable {
    var name: String
    var fullName: String
    var kind: GitRefKind
    var isHead = false

    var symbol: String { GitRef(name: name, fullName: fullName, kind: kind).symbol }

    /// What VoiceOver reads for the capsule, such as "tag v1.0" or "current branch main".
    var accessibilityDescription: String {
        switch kind {
        case .head: return "detached HEAD"
        case .branch: return isHead ? "current branch \(name)" : "branch \(name)"
        case .remoteBranch: return "remote branch \(name)"
        case .tag: return "tag \(name)"
        }
    }
}

extension Array where Element == GitCommitLabel {
    /// HEAD first (the checked-out branch, or a detached HEAD), then local branches, tags, and
    /// remote branches, each group in git's order.
    var sortedForDisplay: [GitCommitLabel] {
        func rank(_ label: GitCommitLabel) -> Int {
            if label.isHead { return 0 }
            switch label.kind {
            case .head: return 0
            case .branch: return 1
            case .tag: return 2
            case .remoteBranch: return 3
            }
        }
        return enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// A slice of `git log`, as the Repository view's history pages through it.
struct GitHistoryPage: Hashable {
    var commits: [GitCommit]
    /// Older commits remain past this page.
    var hasMore: Bool
}

/// One commit in a single file's history (`git log --follow`), with what that commit did to the
/// file. Paths are repository-relative and follow renames: `path` is the file's name in this
/// commit, `oldPath` its name in the first parent when this commit renamed it.
struct GitFileRevision: Identifiable, Hashable {
    var commit: GitCommit
    /// Added, modified, deleted, renamed, or type changed (a file turned into a link, say).
    var status: GitFileStatus
    var path: String
    var oldPath: String?
    /// Either side is a symbolic link or a submodule, which compare as text (see `GitChangedFile`).
    var isLinkOrSubmodule = false

    var id: String { commit.id }

    /// The file's name in the first parent, where the "previous version" is read from.
    var parentPath: String { oldPath ?? path }

    /// The file as this commit left it; nil when the commit deleted it.
    var side: GitSide? { status == .deleted ? nil : .ref(commit.id) }

    /// The file as it was before this commit; nil when the commit added it (or is a root commit).
    var parentSide: GitSide? {
        guard status != .added, let parent = commit.firstParent else { return nil }
        return .ref(parent)
    }
}

/// What Show File History lists: `path`'s history from `start` (a ref or commit; `startLabel` is
/// how the view names it, such as `HEAD` or a short SHA). `path` is the file's name at `start`,
/// except that a working row's name may be a staged rename's new name: for a history from HEAD
/// the view looks up the name HEAD has (`GitRepository.headPath(forIndexPath:)`) and keeps `path`
/// when there is none.
struct FileHistoryTarget: Hashable {
    var path: String
    var start: String
    var startLabel: String
    /// For a row from the working changes, the file's name in the working copy, which Compare with
    /// Working Copy reads; nil when the row isn't one or the working copy has no such file.
    var workingPath: String? = nil
}

/// A slice of one file's history, as the File History view pages through it.
struct GitFileHistoryPage: Hashable {
    var revisions: [GitFileRevision]
    /// Older revisions remain past this page.
    var hasMore: Bool
}

enum GitFileStatus: String, Hashable {
    case added, modified, deleted, renamed, copied, untracked, conflicted, typeChanged

    init(letter: Character) {
        switch letter {
        case "A": self = .added
        case "M": self = .modified
        case "D": self = .deleted
        case "R": self = .renamed
        case "C": self = .copied
        case "T": self = .typeChanged
        case "U": self = .conflicted
        case "?": self = .untracked
        default: self = .modified
        }
    }

    var label: String { rawValue.capitalized }
    var letter: String {
        switch self {
        case .added: return "A"
        case .modified: return "M"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .untracked: return "?"
        case .conflicted: return "U"
        case .typeChanged: return "T"
        }
    }
}

struct GitChangedFile: Identifiable, Hashable {
    var path: String
    var oldPath: String?
    var status: GitFileStatus
    /// Optional snapshot pair for working-tree rows whose meaningful endpoints differ from the
    /// changeset-wide defaults. This keeps a single coherent row per path while still exposing the
    /// index layer, and lets unresolved conflicts point at index stages 2/3 without running git
    /// from a SwiftUI view body. A nil side represents an absent file at that snapshot.
    var comparison: GitFileComparison? = nil
    /// Which working-tree layer a Working Copy row comes from. Nil for commit and ref-to-ref rows.
    var layer: GitWorkingLayer? = nil
    /// Added/deleted line counts (`git diff --numstat`), where they were asked for.
    var lineStat: GitLineStat? = nil
    /// Either side is a symbolic link (mode 120000) or a submodule (gitlink, mode 160000). Their
    /// contents are the text git stores for them (a link's destination, `Subproject commit <sha>`),
    /// so the row always opens as a text comparison, whatever its file name's extension suggests.
    var isLinkOrSubmodule = false
    /// What git records for the two sides the row compares, from the listing it was parsed from.
    /// Nil where that carried none. Reviewed marks are keyed to it (see `ReviewItem`).
    var entries: GitEntryPair? = nil
    /// On a checkpoint's row for a file it didn't have: HEAD doesn't have the file either, so there is
    /// no history to show. Other working rows say so with their `layer`.
    var isNewSinceHead = false

    // Content-derived identity so the same file keeps its ID across reloads/refreshes — otherwise a
    // fresh UUID per parse reset the list selection and scroll position on every refresh.
    var id: String { "\(status.letter)\u{1f}\(oldPath ?? "")\u{1f}\(path)" }
}

extension GitChangedFile {
    /// The row to select after a file list is reloaded: the same row when it is still listed;
    /// otherwise the row for the same path, since a refresh can change a file's status (an
    /// untracked file becomes added once staged) and with it the row's ID; otherwise the first row.
    static func selection(keeping selection: ID?, path: String?, in files: [GitChangedFile]) -> ID? {
        if let selection, files.contains(where: { $0.id == selection }) { return selection }
        if let path, let samePath = files.first(where: { $0.path == path }) { return samePath.id }
        return files.first?.id
    }
}

/// One tree or index entry, as `git ls-tree` / `git ls-files --stage` list it.
struct GitEntry: Hashable, Codable {
    static let fileMode = "100644"
    static let executableMode = "100755"
    static let symlinkMode = "120000"
    static let submoduleMode = "160000"

    /// The octal mode git prints, such as `100644`, `120000` or `160000`.
    let mode: String
    /// The blob, or for a submodule the commit it records.
    let object: String

    /// Whether this is a working-copy file, listed without its object (`git diff --raw` prints zeros).
    var isUnread: Bool { object.allSatisfy { $0 == "0" } }

    var isSymlink: Bool { mode == Self.symlinkMode }
    var isSubmodule: Bool { mode == Self.submoduleMode }

    static func isLinkOrSubmoduleMode<S: StringProtocol>(_ mode: S) -> Bool {
        mode == symlinkMode || mode == submoduleMode
    }

    /// What `git diff` shows for a submodule: the commit it records, with `-dirty` when its working
    /// tree has changes of its own.
    static func submoduleText(commit: String, dirty: Bool = false) -> String {
        "Subproject commit \(commit)\(dirty ? "-dirty" : "")\n"
    }
}

/// The entries on either side of a changed file; nil for a side that has no file.
struct GitEntryPair: Hashable {
    var before: GitEntry?
    var after: GitEntry?

    init(before: GitEntry?, after: GitEntry?) {
        self.before = before
        self.after = after
    }

    /// The first four fields of a `git diff --raw` status token:
    /// `<old mode> <new mode> <old object> <new object>`, mode `000000` for an absent side.
    init?(rawFields fields: [Substring]) {
        guard fields.count >= 4 else { return nil }
        func entry(mode: Substring, object: Substring) -> GitEntry? {
            mode == "000000" ? nil : GitEntry(mode: String(mode), object: String(object))
        }
        self.init(before: entry(mode: fields[0], object: fields[2]),
                  after: entry(mode: fields[1], object: fields[3]))
    }
}

struct GitFileComparison: Hashable {
    var a: GitSide?
    var aPath: String
    var aLabel: String
    var b: GitSide?
    var bPath: String
    var bLabel: String
    /// Only for an unresolved conflict: the common ancestor's stage 1, nil when it is missing
    /// (an add/add conflict has no base). With `a` (stage 2) and `b` (stage 3) it is what
    /// `GitRepository.conflictMerge(for:)` opens as a 3-way merge.
    var base: GitSide? = nil

    /// The endpoints a row shows, such as "HEAD → Index".
    var endpointsLabel: String { "\(aLabel) → \(bLabel)" }
}

/// The working-tree layer a Working Copy row compares: reference → index (staged), index →
/// working copy (unstaged, untracked included), both at once, or an unresolved conflict.
enum GitWorkingLayer: Hashable {
    case staged, unstaged, stagedAndUnstaged, conflict

    var label: String {
        switch self {
        case .staged: return "Staged"
        case .unstaged: return "Unstaged"
        case .stagedAndUnstaged: return "Staged + Unstaged"
        case .conflict: return "Conflict"
        }
    }
}

/// A file's added and deleted line counts. Both are nil for a binary file, which git reports as
/// `-` in `--numstat`.
struct GitLineStat: Hashable {
    var added: Int?
    var deleted: Int?

    var isBinary: Bool { added == nil && deleted == nil }
}

enum GitRefKind: Hashable { case head, branch, remoteBranch, tag }

struct GitRef: Identifiable, Hashable {
    var id: String { fullName }
    var name: String
    var fullName: String
    var kind: GitRefKind

    var symbol: String {
        switch kind {
        case .head: return "smallcircle.filled.circle"
        case .branch: return "arrow.triangle.branch"
        case .remoteBranch: return "cloud"
        case .tag: return "tag"
        }
    }
}

/// One side of a git comparison.
enum GitSide: Hashable {
    case ref(String)        // SHA or ref name
    case index              // the staged snapshot (stage-0 entries)
    case indexStage(Int)    // an unmerged index stage (2 = ours, 3 = theirs)
    case workingCopy
    /// The copy a checkpoint kept of a working-copy file, at this location in the app's cache.
    case checkpoint(URL)
}

/// Which working-copy changes to include in a comparison.
enum WorkingScope: String, Codable, Hashable, CaseIterable {
    case all, staged, unstaged

    var label: String {
        switch self {
        case .all: return "All Changes"
        case .staged: return "Staged"
        case .unstaged: return "Unstaged"
        }
    }
}

enum GitError: LocalizedError {
    case notARepository(URL)
    case commandFailed(String)
    case unknownRevision(String)
    case missingRevision
    case noCommonAncestor(String, String)
    case shallowHistory

    var errorDescription: String? {
        switch self {
        case .notARepository(let url): return "Not a git repository: \(url.path)"
        case .commandFailed(let message): return message
        case .unknownRevision(let ref): return "Unknown commit or reference “\(ref)”."
        case .missingRevision: return "Enter a commit hash or choose a reference."
        case .noCommonAncestor(let a, let b):
            return "“\(a)” and “\(b)” have no common ancestor, so there is no “since common ancestor” comparison. Compare them directly instead."
        case .shallowHistory:
            return "The common ancestor isn't in this shallow clone. Fetch more history (git fetch --unshallow) to compare since the common ancestor."
        }
    }
}

/// A Git LFS pointer file: the small text blob git stores in place of an LFS-tracked file.
/// Only the declared size is kept; it lets callers learn how big the real file is without
/// running the smudge filter. https://github.com/git-lfs/git-lfs/blob/main/docs/spec.md
struct GitLFSPointer: Equatable {
    /// The spec caps pointer files at 1024 bytes.
    static let maximumSize: Int64 = 1_024
    /// Larger LFS objects are compared as their pointer rather than downloaded into memory.
    static let smudgeLimit: Int64 = 256 * 1_024 * 1_024

    let size: Int64
    /// The file's SHA-256.
    let oid: String

    init?(data: Data) {
        guard Int64(data.count) <= Self.maximumSize,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first, first.hasPrefix("version https://git-lfs.github.com/spec/") else {
            return nil
        }
        var size: Int64?
        var oid: String?
        for line in lines.dropFirst() {
            if line.hasPrefix("oid ") { oid = String(line.split(separator: ":").last ?? "") }
            if line.hasPrefix("size "), let value = Int64(line.dropFirst(5)), value >= 0 { size = value }
        }
        guard let oid, let size else { return nil }
        self.size = size
        self.oid = oid
    }
}
