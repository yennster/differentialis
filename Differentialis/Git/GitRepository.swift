import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A thin wrapper that drives the system `git` binary via `Process`.
struct GitRepository: Sendable {
    let url: URL          // working directory (any path inside the repo)

    static let gitPath = "/usr/bin/git"

    private struct WorkingLayers {
        var staged: GitChangedFile?
        var unstaged: GitChangedFile?
        var untracked: GitChangedFile?
    }

    static func isRepository(_ url: URL) -> Bool { repositoryStatus(url) == .repository }

    enum RepositoryStatus: Equatable {
        case repository
        /// No working tree there: an ordinary, missing or unmounted folder, or a bare repository.
        case notARepository
        /// Git refused or couldn't run, with its own explanation: a repository owned by another
        /// user (`safe.directory`), a broken config file, command line tools that need setting up.
        case failed(String)
    }

    /// Whether `url` is inside a git working tree, and git's reason when it can't tell.
    static func repositoryStatus(_ url: URL) -> RepositoryStatus {
        do {
            let answer = try GitRepository(url: url).run(["rev-parse", "--is-inside-work-tree"])
            return answer.trimmingCharacters(in: .whitespacesAndNewlines) == "true" ? .repository : .notARepository
        } catch {
            return repositoryStatus(failureMessage: error.localizedDescription)
        }
    }

    /// Git's messages are in English here (`LC_ALL=C`, see `runData`). A folder that exists but
    /// can't be entered (macOS privacy settings, permissions) is a failure, not a missing one, and so
    /// is a `.git` file whose repository is gone ("not a git repository: <path>").
    static func repositoryStatus(failureMessage message: String) -> RepositoryStatus {
        let isMissing = message.isEmpty || message.contains("not a git repository (or any")
            || (message.contains("cannot change to")
                && (message.hasSuffix("No such file or directory") || message.hasSuffix("Not a directory")))
        guard !isMissing else { return .notARepository }
        return .failed(message.hasPrefix("fatal: ") ? String(message.dropFirst("fatal: ".count)) : message)
    }

    func root() throws -> URL {
        // Only git's own line ending goes: a folder's name can itself end in a space.
        let path = try run(["rev-parse", "--show-toplevel"]).unicodeScalars
        return URL(fileURLWithPath: String(path.last == "\n" ? path.dropLast() : path[...]))
    }

    func displayName() -> String {
        ((try? root()) ?? url).lastPathComponent
    }

    // MARK: - Commits

    /// The commit a history listing starts from: `ref` resolved to a full SHA, so later pages can
    /// keep paging from the same commit even after new commits land on the branch. Nil for an
    /// unborn HEAD (an empty history, not an error); any other ref that doesn't name a commit
    /// throws `unknownRevision`.
    func historyStart(_ ref: String = "HEAD") throws -> String? {
        if ref == "HEAD", (try? run(["rev-parse", "--verify", "--quiet", "HEAD"])) == nil { return nil }
        guard !ref.isEmpty else { throw GitError.missingRevision }
        guard !CustomSide.isOptionLike(ref) else { throw GitError.unknownRevision(ref) }
        let out: String
        do {
            out = try run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"])
        } catch GitError.commandFailed(let message) where message.isEmpty {
            // `--verify --quiet` exits non-zero without a word only when the ref doesn't name a
            // commit. Failures that carry a message (git couldn't launch, a broken repository)
            // are rethrown as they are, so callers don't mistake them for a deleted ref.
            throw GitError.unknownRevision(ref)
        }
        let sha = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sha.isEmpty else { throw GitError.unknownRevision(ref) }
        return sha
    }

    /// Up to `limit` commits of `git log <ref>`, after skipping the newest `skip`. With a fixed
    /// start (see `historyStart`) consecutive pages neither repeat nor miss a commit.
    func commits(from ref: String = "HEAD", skip: Int = 0, limit: Int = 200) throws -> [GitCommit] {
        guard limit > 0 else { return [] }
        // `git log` exits non-zero in a valid repository whose HEAD is still unborn. Treat that as
        // an empty history; working/index comparisons remain fully usable before the first commit.
        guard let start = try historyStart(ref) else { return [] }
        return try log(from: start, skip: skip, limit: limit)
    }

    /// One page of history for the Repository view: `limit` commits from `start` (a SHA from
    /// `historyStart`) after `skip`, and whether any older commit remains (one extra is read).
    func historyPage(from start: String, skip: Int = 0, limit: Int) throws -> GitHistoryPage {
        guard limit > 0 else { return GitHistoryPage(commits: [], hasMore: false) }
        guard !CustomSide.isOptionLike(start) else { throw GitError.unknownRevision(start) }
        let read = try log(from: start, skip: skip, limit: limit + 1)
        return GitHistoryPage(commits: Array(read.prefix(limit)), hasMore: read.count > limit)
    }

    /// Output is read as UTF-8, whatever `i18n.logOutputEncoding` or `i18n.commitEncoding` says.
    private static let logEncoding = "--encoding=UTF-8"

    /// `git log` from an already resolved, non-option `start`.
    private func log(from start: String, skip: Int, limit: Int) throws -> [GitCommit] {
        // Suppress signature verification output when the user has log.showSignature = true,
        // otherwise git prepends gpg lines before %H and corrupts commit.id. `--decorate=full`
        // makes `%D` name refs in full, so branches, remote branches, and tags can be told apart.
        let out = try run(["log", "--no-show-signature", Self.logEncoding, "--decorate=full",
                           "--pretty=tformat:\(Self.logFormat)",
                           "--skip=\(max(skip, 0))", "-n", "\(limit)", "--end-of-options", start, "--"])
        return Self.parseLog(out)
    }

    /// Fields separated by US (0x1f), records terminated by RS (0x1e). The subject goes last,
    /// so nothing after it can be thrown off by what a message holds.
    static let logFormat = "%H\u{1f}%h\u{1f}%an\u{1f}%aI\u{1f}%cI\u{1f}%P\u{1f}%D\u{1f}%s\u{1e}"

    /// Parses `log`'s output (see `logFormat`).
    static func parseLog(_ out: String) -> [GitCommit] {
        let iso = ISO8601DateFormatter()
        return out.components(separatedBy: "\u{1e}").compactMap { record in
            let trimmed = record.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let fields = trimmed.split(separator: "\u{1f}", maxSplits: 7, omittingEmptySubsequences: false)
                .map(String.init)
            guard fields.count == 8 else { return nil }
            return GitCommit(id: fields[0], shortSHA: fields[1], summary: fields[7],
                             author: fields[2], date: iso.date(from: fields[3]) ?? .distantPast,
                             parents: fields[5].split(separator: " ").map(String.init),
                             labels: parseDecorations(fields[6]),
                             committerDate: iso.date(from: fields[4]))
        }
    }

    /// Parses `%D` written with `--decorate=full`, such as
    /// `HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v1.0`, into the labels
    /// History shows. A ref name can't hold a space, so `, ` and ` -> ` only ever separate. Remote
    /// HEADs (`refs/remotes/<remote>/HEAD`, which only repeat a remote branch) and refs outside
    /// branches and tags (the stash, notes) are left out.
    static func parseDecorations(_ field: String) -> [GitCommitLabel] {
        var labels: [GitCommitLabel] = []
        for item in field.components(separatedBy: ", ") {
            var ref = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ref.isEmpty else { continue }
            if ref == "HEAD" {
                labels.append(GitCommitLabel(name: "HEAD", fullName: "HEAD", kind: .head))
                continue
            }
            var isHead = false
            if ref.hasPrefix("HEAD -> ") {
                isHead = true
                ref.removeFirst("HEAD -> ".count)
            }
            if ref.hasPrefix("tag: ") { ref.removeFirst("tag: ".count) }
            if let name = ref.removing(prefix: "refs/heads/") {
                labels.append(GitCommitLabel(name: name, fullName: ref, kind: .branch, isHead: isHead))
            } else if let name = ref.removing(prefix: "refs/remotes/") {
                let parts = name.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 2, parts[1] == "HEAD" { continue }
                labels.append(GitCommitLabel(name: name, fullName: ref, kind: .remoteBranch))
            } else if let name = ref.removing(prefix: "refs/tags/") {
                labels.append(GitCommitLabel(name: name, fullName: ref, kind: .tag))
            }
        }
        return labels
    }

    // MARK: - File history

    /// One page of `path`'s history from `start` (a SHA from `historyStart`): the commits that
    /// changed it, newest first, following it back through renames (`git log --follow`), each with
    /// what the commit did to the file. `path` is the file's name at `start`. Merges aren't listed:
    /// the commits they brought in are. (`--diff-merges=first-parent` would list them, but a rename
    /// made on a merged branch then shows at the merge, and `--follow` switches to the old name
    /// there and loses the branch's commits.) `--root` lists the commit that created the file
    /// whatever `log.showRoot` says. `--follow` tracks one name at a time, so the order commits
    /// come out in decides which names they are matched against: plain log order can reach the
    /// root after a merged branch's rename when timestamps tie (dropping it), and `--topo-order`
    /// lists a merged branch before the mainline's rename (dropping the branch's edits under the
    /// old name). `--date-order` keeps every parent after its children and otherwise goes by date,
    /// which handles both.
    ///
    /// `--skip` is unreliable with `--follow` (git counts commits it later filters out), so each
    /// page reads the first `skip + limit + 1` revisions and keeps the last `limit`; with a fixed
    /// start that prefix never changes between pages. That makes paging quadratic in the number of
    /// pages, which is fine at the view's 300 revisions a page.
    func fileHistoryPage(path: String, from start: String, skip: Int = 0, limit: Int) throws -> GitFileHistoryPage {
        guard limit > 0 else { return GitFileHistoryPage(revisions: [], hasMore: false) }
        guard !CustomSide.isOptionLike(start) else { throw GitError.unknownRevision(start) }
        guard !path.isEmpty else { return GitFileHistoryPage(revisions: [], hasMore: false) }
        let skip = max(skip, 0)
        // A header record (RS, then fields separated by US) before each commit's raw diff entries.
        let format = "%x1e%H%x1f%h%x1f%an%x1f%aI%x1f%P%x1f%s"
        let out = try run(["--literal-pathspecs", "log", "--follow", "--no-show-signature", Self.logEncoding,
                           "--no-color", "--root", "--date-order", "--raw", "-z",
                           "--pretty=tformat:\(format)", "-n", "\(skip + limit + 1)",
                           "--end-of-options", start, "--", path])
        let read = parseFileHistory(out, path: path)
        let page = Array(read.dropFirst(skip))
        return GitFileHistoryPage(revisions: Array(page.prefix(limit)), hasMore: page.count > limit)
    }

    /// The name `path` (a name in the index) has at HEAD: itself when HEAD has it, else the name a
    /// staged rename moved it from, else nil (a new file, an unborn HEAD, or a name HEAD
    /// doesn't have for another reason, such as a file deleted there). Show File History from HEAD
    /// for a working row looks this up, since a staged rename's new name isn't at HEAD yet.
    func headPath(forIndexPath path: String) throws -> String? {
        guard !path.isEmpty, (try? run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])) != nil else {
            return nil
        }
        if try treeEntry(ref: "HEAD", path: path) != nil { return path }
        let staged = parseNameStatus(try run(["diff", "--raw", "--no-abbrev", "-M", "-z", "--cached", "HEAD", "--"]))
        return staged.first { $0.path == path && $0.status == .renamed }?.oldPath
    }

    /// Parses `fileHistoryPage`'s NUL-delimited log: a header token starting with RS, then the
    /// commit's `--raw` entry for the followed file (status token, then one path, or old and new
    /// for a rename). A commit listed without an entry keeps the name the file had in the newer
    /// revision before it (`path` for the first).
    func parseFileHistory(_ out: String, path: String) -> [GitFileRevision] {
        let iso = ISO8601DateFormatter()
        var revisions: [GitFileRevision] = []
        var expectedPath = path
        let tokens = out.split(separator: "\u{0}", omittingEmptySubsequences: false)
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            guard token.first == "\u{1e}" else { continue }
            let fields = token.dropFirst().split(separator: "\u{1f}", maxSplits: 5, omittingEmptySubsequences: false)
            guard fields.count == 6 else { continue }
            let commit = GitCommit(id: String(fields[0]), shortSHA: String(fields[1]), summary: String(fields[5]),
                                   author: String(fields[2]), date: iso.date(from: String(fields[3])) ?? .distantPast,
                                   parents: fields[4].split(separator: " ").map(String.init))
            var revision = GitFileRevision(commit: commit, status: .modified, path: expectedPath)
            // The raw entry, when there is one: its status token starts on a new line.
            if i < tokens.count {
                let code = tokens[i].drop(while: { $0 == "\n" })
                if code.first == ":" {
                    var entry = [String(code)]
                    i += 1
                    let fields = code.dropFirst().split(separator: " ")
                    let status = fields.last.flatMap(\.first).map(GitFileStatus.init(letter:)) ?? .modified
                    let pathCount = (status == .renamed || status == .copied) ? 2 : 1
                    while entry.count <= pathCount, i < tokens.count {
                        entry.append(String(tokens[i]))
                        i += 1
                    }
                    if let file = parseNameStatus(entry.joined(separator: "\u{0}")).first {
                        revision.status = file.status
                        revision.path = file.path
                        revision.oldPath = file.oldPath
                        revision.isLinkOrSubmodule = file.isLinkOrSubmodule
                    }
                }
            }
            expectedPath = revision.parentPath
            revisions.append(revision)
        }
        return revisions
    }

    /// A commit's message without its subject (`%b`), for History's header, which already shows
    /// the subject: the paragraphs after the first, with blank lines and trailing whitespace
    /// trimmed but the first line's indentation kept. Empty for a one-line message.
    func messageBody(of sha: String) throws -> String {
        let body = try run(["log", "-1", "--no-show-signature", Self.logEncoding, "--format=%b",
                            "--end-of-options", sha, "--"])
        var lines = body.components(separatedBy: "\n")
        while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        return lines.map { line in
            String(line.reversed().drop(while: \.isWhitespace).reversed())
        }.joined(separator: "\n")
    }

    /// A commit's whole message (subject and body), as written.
    func fullMessage(of sha: String) throws -> String {
        try run(["log", "-1", "--no-show-signature", Self.logEncoding, "--format=%B",
                 "--end-of-options", sha, "--"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parentSHA(of sha: String) -> String? {
        let out = try? run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(sha)^"])
        let trimmed = out?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }

    // MARK: - Changed files

    /// Rejects a user-entered revision (a pasted hash, a saved or restored comparison) before it
    /// reaches any other git command. A value beginning with `-` would otherwise be parsed as an
    /// option (`--output=<file>` makes `git diff` write a file), and an unknown one would surface as
    /// a raw git error. With `allowsUnbornHead`, `HEAD` skips the lookup because an unborn HEAD
    /// is still a valid base for a working-copy comparison (see `diffBase`).
    func validateRevision(_ ref: String, allowsUnbornHead: Bool = false) throws {
        guard !ref.isEmpty else { throw GitError.missingRevision }
        guard !CustomSide.isOptionLike(ref) else { throw GitError.unknownRevision(ref) }
        if allowsUnbornHead, ref == "HEAD" { return }
        guard (try? run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"])) != nil else {
            throw GitError.unknownRevision(ref)
        }
    }

    func changedFiles(inCommit sha: String) throws -> [GitChangedFile] {
        let out = try run([
            "diff-tree", "--no-commit-id", "--raw", "-r", "--root", "-M", "-z", "--end-of-options", sha,
        ])
        return parseNameStatus(out)
    }

    /// Line counts for `changedFiles(inCommit:)`.
    func lineStats(inCommit sha: String) throws -> [String: GitLineStat] {
        parseNumstat(try run([
            "diff-tree", "--no-commit-id", "--numstat", "-r", "--root", "-M", "-z", "--end-of-options", sha,
        ]))
    }

    /// Line counts for `changedFiles(from:to:)`.
    func lineStats(from: String, to: String) throws -> [String: GitLineStat] {
        parseNumstat(try run(["diff", "--numstat", "-M", "-z", "--end-of-options", from, to, "--"]))
    }

    /// Line counts for a changeset's rows between `a` and `b`, by path, each for the two sides its
    /// row compares (see `changedFilesAcrossWorkingLayers`). Conflicts have none. Untracked files,
    /// which git leaves out of its counts, are counted here.
    func lineStats(for files: [GitChangedFile], a: GitSide, b: GitSide) throws -> [String: GitLineStat] {
        if case .ref(let from) = a, case .ref(let to) = b { return try lineStats(from: from, to: to) }
        var staged: [String: GitLineStat] = [:]
        if case .ref(let ref) = a {
            staged = parseNumstat(try run(["diff", "--numstat", "-M", "-z", "--cached", "--end-of-options",
                                           try diffBase(for: ref), "--"]))
        }
        guard b == .workingCopy else { return staged }
        let unstaged = parseNumstat(try run(["diff", "--numstat", "-M", "-z", "--"]))
        var result: [String: GitLineStat] = [:]
        var budget = Self.untrackedCountBudget
        for file in files where file.status != .conflicted {
            if Task.isCancelled { break }
            if file.status == .untracked {
                result[file.path] = untrackedLineStat(path: file.path, budget: &budget)
            } else {
                result[file.path] = file.layer == .staged ? staged[file.path] : unstaged[file.path]
            }
        }
        return result
    }

    /// Every line of an untracked file is an addition. Nil for one too large to read just for a count,
    /// or once `budget` bytes were read: an unignored build folder holds thousands of files.
    private func untrackedLineStat(path: String, budget: inout Int) -> GitLineStat? {
        let fullPath = ComparisonSource.workingCopyPath(repo: url, path: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath) else { return nil }
        switch attributes[.type] as? FileAttributeType {
        case .typeSymbolicLink: return GitLineStat(added: 1, deleted: 0)
        case .typeRegular: break
        default: return nil
        }
        guard let size = (attributes[.size] as? NSNumber)?.intValue, size <= min(Self.untrackedCountLimit, budget),
              let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else { return nil }
        budget -= data.count
        // Git's own test for a binary file: a NUL in the first 8000 bytes.
        if data.prefix(8_000).contains(0) { return GitLineStat(added: nil, deleted: nil) }
        let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        let unterminated = data.last.map { $0 != 0x0A } ?? false
        return GitLineStat(added: newlines + (unterminated ? 1 : 0), deleted: 0)
    }

    private static let untrackedCountLimit = 8 * 1_024 * 1_024
    private static let untrackedCountBudget = 64 * 1_024 * 1_024

    /// The best common ancestor of two revisions, as `git diff A...B` uses it. With several
    /// candidates (criss-cross merges) git picks one, like the three-dot diff does. Histories that
    /// share no commit throw `noCommonAncestor` (named with `aLabel`/`bLabel` when given) instead
    /// of a raw git error.
    func mergeBase(_ a: String, _ b: String, aLabel: String? = nil, bLabel: String? = nil) throws -> String {
        try validateRevision(a)
        try validateRevision(b)
        let noCommonAncestor = GitError.noCommonAncestor(aLabel ?? CustomSide.displayName(forReference: a),
                                                         bLabel ?? CustomSide.displayName(forReference: b))
        let out: String
        do {
            out = try run(["merge-base", "--end-of-options", a, b])
        } catch GitError.commandFailed(let message) where message.isEmpty {
            // No common ancestor: git exits 1 and prints nothing. Real failures carry a message
            // and are rethrown as they are. In a shallow clone the ancestor may just be missing.
            let shallow = (try? run(["rev-parse", "--is-shallow-repository"]))?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "true"
            throw shallow ? GitError.shallowHistory : noCommonAncestor
        }
        let sha = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sha.isEmpty else { throw noCommonAncestor }
        return sha
    }

    func changedFiles(from: String, to: String) throws -> [GitChangedFile] {
        // `--` also keeps a ref that shares its name with a tracked file from being "ambiguous".
        let out = try run(["diff", "--raw", "--no-abbrev", "-M", "-z", "--end-of-options", from, to, "--"])
        return parseNameStatus(out)
    }

    /// Untracked files (used to complete "All Changes"), each surfaced as an added/untracked entry.
    func untrackedFiles() throws -> [GitChangedFile] {
        let out = try run(["ls-files", "--others", "--exclude-standard", "-z"])
        return out.split(separator: "\u{0}", omittingEmptySubsequences: true).map {
            // Its mode and object are read only when something needs them (`ReviewItem`).
            GitChangedFile(path: String($0), oldPath: nil, status: .untracked, layer: .unstaged,
                           entries: GitEntryPair(before: nil, after: GitEntry(mode: "", object: "")))
        }
    }

    /// Working-copy changes relative to HEAD/index.
    func workingChanges(scope: WorkingScope) throws -> [GitChangedFile] {
        switch scope {
        case .staged:
            return try changedFilesFromReferenceToIndex("HEAD")
        case .unstaged:
            return try unstagedChanges()
        case .all:
            return try changedFilesAcrossWorkingLayers("HEAD", refLabel: "HEAD")
        }
    }

    /// Files changed from a selected reference to the index snapshot.
    func changedFilesFromReferenceToIndex(_ ref: String) throws -> [GitChangedFile] {
        let files = try stagedDiff(from: ref)
        return Self.applying(conflicts: try currentConflicts(), to: files)
    }

    /// The reference → index diff as git lists it, before conflicted paths are normalized.
    private func stagedDiff(from ref: String) throws -> [GitChangedFile] {
        let base = try diffBase(for: ref)
        return parseNameStatus(try run([
            "diff", "--raw", "--no-abbrev", "-M", "-z", "--cached", "--end-of-options", base, "--",
        ])).map { file -> GitChangedFile in
            var file = file
            file.layer = .staged
            return file
        }
    }

    /// Files changed from the index snapshot to the working tree.
    func changedFilesFromIndexToWorkingTree() throws -> [GitChangedFile] {
        let files = try unstagedDiff()
        return Self.applying(conflicts: try currentConflicts(), to: files)
    }

    /// The index → working tree diff as git lists it, before conflicted paths are normalized.
    private func unstagedDiff() throws -> [GitChangedFile] {
        parseNameStatus(try run([
            "diff", "--raw", "--no-abbrev", "-M", "-z", "--",
        ])).map { file -> GitChangedFile in
            var file = file
            file.layer = .unstaged
            // Git hashes some working files on the way (one added with `-N`, when it looks for
            // renames), but the row still shows the file on disk.
            if let after = file.entries?.after { file.entries?.after = GitEntry(mode: after.mode, object: "") }
            return file
        }
    }

    /// The Unstaged layer: index → working tree, plus untracked files (All marks them Unstaged
    /// too), which are absent from the index and carry that as their own endpoints.
    func unstagedChanges() throws -> [GitChangedFile] {
        let tracked = try changedFilesFromIndexToWorkingTree()
        let listed = Set(tracked.map(\.path))
        let untracked = try untrackedFiles().filter { !listed.contains($0.path) }.map { file -> GitChangedFile in
            var file = file
            file.comparison = GitFileComparison(
                a: nil, aPath: file.path, aLabel: "Index",
                b: .workingCopy, bPath: file.path, bLabel: "Working Copy")
            return file
        }
        return tracked + untracked
    }

    /// One coherent row per path across the reference→index and index→working-copy layers.
    ///
    /// A path changed in only one layer compares that layer's exact endpoints. When both layers
    /// changed, the row compares Index→Working Copy: the staged bytes remain visible even when the
    /// worktree happens to match the reference, and a staged deletion followed by a restored file
    /// becomes one inspectable row instead of contradictory Deleted + Untracked rows.
    func changedFilesAcrossWorkingLayers(_ ref: String, refLabel: String) throws -> [GitChangedFile] {
        let stagedFiles = try stagedDiff(from: ref)
        let unstagedFiles = try unstagedDiff()
        // One `git status` for both layers: it scans the whole working tree.
        let conflicts = try currentConflicts()
        let staged = Self.applying(conflicts: conflicts, to: stagedFiles)
        let unstaged = Self.applying(conflicts: conflicts, to: unstagedFiles)
        let untracked = try untrackedFiles()

        var layersByPath: [String: WorkingLayers] = [:]
        for file in staged { layersByPath[file.path, default: WorkingLayers()].staged = file }
        for file in unstaged { layersByPath[file.path, default: WorkingLayers()].unstaged = file }
        for file in untracked { layersByPath[file.path, default: WorkingLayers()].untracked = file }

        return layersByPath.keys.sorted().compactMap { path in
            guard let layers = layersByPath[path] else { return nil }
            return combinedWorkingFile(path: path, layers: layers, ref: ref, refLabel: refLabel)
        }
    }

    private func combinedWorkingFile(
        path: String,
        layers: WorkingLayers,
        ref: String,
        refLabel: String
    ) -> GitChangedFile? {
        // Conflict normalization already attached loadable Ours/Theirs stage endpoints. Prefer it
        // over ordinary layer composition and emit it only once even though both diffs may list it.
        if let conflict = [layers.staged, layers.unstaged]
            .compactMap({ $0 })
            .first(where: { $0.status == .conflicted }) {
            return conflict
        }

        let workLayer = layers.unstaged ?? layers.untracked
        if let staged = layers.staged, let workLayer {
            let indexPath = workLayer.oldPath ?? staged.path
            let indexSide: GitSide? = staged.status == .deleted ? nil : .index
            let workingSide: GitSide? = workLayer.status == .deleted ? nil : .workingCopy
            return GitChangedFile(
                path: path,
                oldPath: workLayer.oldPath,
                status: workLayer.status,
                comparison: GitFileComparison(
                    a: indexSide, aPath: indexPath, aLabel: "Index",
                    b: workingSide, bPath: workLayer.path, bLabel: "Working Copy"),
                layer: .stagedAndUnstaged,
                isLinkOrSubmodule: staged.isLinkOrSubmodule || workLayer.isLinkOrSubmodule,
                entries: workLayer.entries)
        }

        if var staged = layers.staged {
            staged.comparison = GitFileComparison(
                a: staged.status == .added ? nil : .ref(ref),
                aPath: staged.oldPath ?? staged.path,
                aLabel: refLabel,
                b: staged.status == .deleted ? nil : .index,
                bPath: staged.path,
                bLabel: "Index")
            return staged
        }

        if var unstaged = layers.unstaged {
            unstaged.comparison = GitFileComparison(
                a: unstaged.status == .added ? nil : .index,
                aPath: unstaged.oldPath ?? unstaged.path,
                aLabel: "Index",
                b: unstaged.status == .deleted ? nil : .workingCopy,
                bPath: unstaged.path,
                bLabel: "Working Copy")
            return unstaged
        }

        if var untracked = layers.untracked {
            untracked.comparison = GitFileComparison(
                a: nil, aPath: untracked.path, aLabel: "Index",
                b: .workingCopy, bPath: untracked.path, bLabel: "Working Copy")
            return untracked
        }
        return nil
    }

    // MARK: - Refs

    func refs() throws -> [GitRef] {
        var result: [GitRef] = [GitRef(name: "HEAD", fullName: "HEAD", kind: .head)]
        let out = try run(["for-each-ref",
                           "--format=%(refname)\u{1f}%(refname:short)\u{1f}%(symref)",
                           "refs/heads", "refs/remotes", "refs/tags"])
        for line in out.split(separator: "\n") {
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count == 3 else { continue }
            let full = fields[0]
            let short = fields[1]
            let kind: GitRefKind
            if full.hasPrefix("refs/heads/") { kind = .branch }
            else if full.hasPrefix("refs/remotes/") { kind = .remoteBranch }
            else { kind = .tag }
            // Skip remote HEAD symrefs (`refs/remotes/<remote>/HEAD`). Test the symref
            // target, not a name: git shortens that ref to just `<remote>`, and a full-name
            // "/HEAD" suffix would also match real branches such as `origin/feature/HEAD`.
            if kind == .remoteBranch && !fields[2].isEmpty { continue }
            result.append(GitRef(name: short, fullName: full, kind: kind))
        }
        return result
    }

    /// The checked-out branch's full ref name (`refs/heads/x`), or nil for a detached or unborn
    /// HEAD. Unlike `currentBranch()`, this never comes back as a disambiguated `heads/x`.
    func currentBranchRef() -> String? {
        guard let out = try? run(["symbolic-ref", "--quiet", "HEAD"]) else { return nil }
        let ref = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ref.hasPrefix("refs/heads/"),
              (try? run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"])) != nil
        else { return nil }
        return ref
    }

    func currentBranch() -> String? {
        let out = try? run(["rev-parse", "--abbrev-ref", "HEAD"])
        return out?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Blobs

    /// Reads a committed (or index-stage, for `ref` like `:2`) blob as a checkout would write it.
    /// See `checkoutData(object:)`. A symbolic link reads as its stored destination, and a
    /// submodule as `Subproject commit <sha>`: its commit isn't in this repository's objects.
    func blobData(ref: String, path: String) throws -> Data {
        try data(for: entry(ref: ref, path: path), object: "\(ref):\(path)")
    }

    /// The entry a `ComparisonSource.gitBlob` with this ref reads: the index, a conflict stage
    /// (`:2`), or a revision's tree. Nil when there is none or it can't be looked up.
    func entry(ref: String, path: String) -> GitEntry? {
        if ComparisonSource.isIndexReference(ref) { return try? indexEntry(path: path) }
        if ref.hasPrefix(":"), let stage = Int(ref.dropFirst()) {
            return try? indexEntry(path: path, stage: stage)
        }
        return try? treeEntry(ref: ref, path: path)
    }

    /// The mode `git add` would record for the file at `path` in the working copy, or nil when
    /// nothing (or a plain folder) is there. Where git ignores the executable bit (`core.fileMode` off, as on a volume
    /// that doesn't keep it), a tracked file has the index's mode, as in `git diff`.
    func workingCopyMode(path: String) -> String? {
        let fullPath = ComparisonSource.workingCopyPath(repo: url, path: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath) else { return nil }
        switch attributes[.type] as? FileAttributeType {
        case .typeSymbolicLink: return GitEntry.symlinkMode
        case .typeDirectory:
            // Any other folder means the file is gone, as in `git diff`.
            let isRepository = FileManager.default.fileExists(atPath: (fullPath as NSString).appendingPathComponent(".git"))
            return isRepository ? GitEntry.submoduleMode : nil
        case .typeRegular: break
        default: return nil
        }
        func isOff(_ setting: String) -> Bool {
            let value = try? run(["config", "--type=bool", "--get", setting])
            return value?.trimmingCharacters(in: .whitespacesAndNewlines) == "false"
        }
        // An unmerged path has no stage 0; git goes by ours.
        func tracked() -> GitEntry? {
            (try? indexEntry(path: path)) ?? (try? indexEntry(path: path, stage: 2))
        }
        // Without links, a tracked one is checked out as a file holding its destination.
        if isOff("core.symlinks"), tracked()?.isSymlink == true { return GitEntry.symlinkMode }
        if isOff("core.fileMode") {
            return tracked().flatMap { $0.isSymlink || $0.isSubmodule ? nil : $0.mode } ?? GitEntry.fileMode
        }
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        return permissions & 0o100 != 0 ? GitEntry.executableMode : GitEntry.fileMode
    }

    /// Reads the stage-0 blob for a path directly from the index, independent of both HEAD and the
    /// working tree. Unmerged paths intentionally fail because they have multiple index stages and
    /// therefore no single index snapshot to display.
    func indexData(path: String) throws -> Data {
        try data(for: try? indexEntry(path: path, stage: 0), object: ":\(path)")
    }

    /// A link's destination is never passed through eol or smudge filters, as checkout doesn't.
    /// An entry that couldn't be looked up reads as an ordinary blob, so a missing path or unknown
    /// revision still fails with git's own error.
    private func data(for entry: GitEntry?, object: String) throws -> Data {
        if let entry, entry.isSubmodule { return Data(GitEntry.submoduleText(commit: entry.object).utf8) }
        if let entry, entry.isSymlink { return try rawBlobData(object: object) }
        return try checkoutData(object: object)
    }

    /// The tree entry for `path` (relative to the repository root) at `ref`, or nil if it has none.
    func treeEntry(ref: String, path: String) throws -> GitEntry? {
        // `ls-tree` matches paths as patterns, so only the record naming `path` exactly is used.
        let out = try run(["--literal-pathspecs", "ls-tree", "-z", "--full-tree", "--end-of-options", ref, "--", path])
        for record in out.split(separator: "\u{0}", omittingEmptySubsequences: true) {
            // `<mode> SP <type> SP <object> TAB <path>`
            guard let tab = record.firstIndex(of: "\t"), record[record.index(after: tab)...] == path else { continue }
            let fields = record[..<tab].split(separator: " ")
            guard fields.count == 3 else { continue }
            return GitEntry(mode: String(fields[0]), object: String(fields[2]))
        }
        return nil
    }

    /// The index entry for `path` at `stage` (0 for a merged path, 1–3 for a conflict's stages).
    func indexEntry(path: String, stage: Int = 0) throws -> GitEntry? {
        let out = try run(["--literal-pathspecs", "ls-files", "--stage", "-z", "--", path])
        for record in out.split(separator: "\u{0}", omittingEmptySubsequences: true) {
            // `<mode> SP <object> SP <stage> TAB <path>`
            guard let tab = record.firstIndex(of: "\t"), record[record.index(after: tab)...] == path else { continue }
            let fields = record[..<tab].split(separator: " ")
            guard fields.count == 3, Int(fields[2]) == stage else { continue }
            return GitEntry(mode: String(fields[0]), object: String(fields[1]))
        }
        return nil
    }

    /// Which of `paths` are there at `ref`, whether or not their contents are.
    private func listedPaths(at ref: String, among paths: [String]) throws -> Set<Data> {
        let isStage = ComparisonSource.isIndexReference(ref) || ref.hasPrefix(":")
        let out = try runData(["--literal-pathspecs"] + (isStage
            ? ["ls-files", "--stage", "-z", "--"] : ["ls-tree", "-z", "--full-tree", "--end-of-options", ref, "--"]) + paths)
        // `… TAB <path>`
        return Set(out.split(separator: 0).compactMap { record in
            record.firstIndex(of: 0x09).map { Data(record[($0 + 1)...]) }
        })
    }

    enum StoredBlob: Equatable { case read, missing, notRead }

    /// Gives `body` the bytes git stores for each of `paths` at `ref` (see `entry(ref:path:)`), with its index,
    /// in a few runs. Nothing is filtered or downloaded, and a link reads as its destination. What isn't on
    /// this Mac, is over `limit` bytes, or comes after `totalLimit` of them isn't read.
    func storedBlobs(at ref: String, paths: [String], limit: Int, totalLimit: Int,
                     _ body: (Int, Data) -> Void) throws -> [StoredBlob] {
        let start = ComparisonSource.isIndexReference(ref) ? ":0:" : ref + ":"
        let deadline = Date(timeIntervalSinceNow: Self.filteredReadTimeout)
        /// `cat-file` stops at an object it would have to download, so those runs are split to go around it.
        func run(_ option: String, _ names: ArraySlice<String>, _ use: (Int, Data) -> Void) {
            guard !names.isEmpty, !Task.isCancelled, Date() < deadline else { return }
            let input = Data(names.map { $0 + "\n" }.joined().utf8)
            // Written before git starts, so it has to fit in the smallest buffer a pipe has.
            func read() -> Bool {
                guard let out = try? runData(["cat-file", option], input: input, timeout: Self.filteredReadTimeout,
                                             environment: ["GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""]) else { return false }
                use(names.startIndex, out)
                return true
            }
            if input.count <= 16_000 || names.count == 1 {
                // Otherwise every answer stays in memory until the last one is read.
                #if canImport(ObjectiveC)
                if autoreleasepool(invoking: read) { return }
                #else
                if read() { return }
                #endif
            }
            guard names.count > 1 else { return }
            let middle = names.startIndex + names.count / 2
            run(option, names[..<middle], use)
            run(option, names[middle...], use)
        }
        /// `<object> SP <type> SP <size>`
        func header(_ line: Data, type: String = "blob") -> (object: String, size: Int)? {
            let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
            guard fields.count == 3, fields[1] == type, fields[0].allSatisfy(\.isHexDigit), let size = Int(fields[2]), size >= 0 else { return nil }
            return (String(fields[0]), size)
        }
        guard !start.utf8.contains(0x0A), !paths.contains(where: { $0.utf8.contains(0x0A) || $0.utf8.count > 8_000 }) else {
            throw GitError.commandFailed("A path has a line break or is too long.")
        }
        var result = Array(repeating: StoredBlob.notRead, count: paths.count)
        var found: [(index: Int, object: String, size: Int)] = []
        var unclear: [Int] = []
        run("--batch-check", paths.map { start + $0 }[...]) { first, out in
            for (offset, line) in out.split(separator: 0x0A).enumerated() where first + offset < paths.count {
                if let (object, size) = header(line) {
                    found.append((first + offset, object, size))
                } else if header(line, type: "tree") != nil {
                    // A folder.
                    result[first + offset] = .missing
                } else {
                    unclear.append(first + offset)
                }
            }
        }
        // "Missing" is also said of an object that wasn't downloaded, which mustn't pass for no file.
        let absent = unclear
        if !absent.isEmpty, let listed = try? listedPaths(at: ref, among: absent.map { paths[$0] }) {
            for index in absent where !listed.contains(Data(paths[index].utf8)) { result[index] = .missing }
        }
        var total = 0
        found = found.filter { blob in
            guard blob.size <= limit, total + blob.size <= totalLimit else { return false }
            total += blob.size
            return true
        }
        // Git's whole answer is in memory at once.
        let group = 64 << 20
        var rest = found[...]
        while !rest.isEmpty {
            var size = 0
            let next = rest.prefix { size += $0.size; return size <= group }
            let blobs = next.isEmpty ? rest.prefix(1) : next
            rest = rest.dropFirst(blobs.count)
            let base = blobs.startIndex
            run("--batch", blobs.map(\.object)[...]) { first, out in
                var position = base + first
                var index = out.startIndex
                while position < blobs.endIndex, let end = out[index...].firstIndex(of: 0x0A),
                      let (object, size) = header(out[index..<end]), object == blobs[position].object,
                      out.endIndex - end > size + 1 {
                    result[blobs[position].index] = .read
                    body(blobs[position].index, Data(out[(end + 1)..<(end + 1 + size)]))
                    index = end + size + 2
                    position += 1
                }
            }
        }
        return result
    }

    /// What a submodule checked out at `directory` holds, as `git diff` shows it: its HEAD commit,
    /// marked `-dirty` when it has uncommitted or untracked changes.
    static func submoduleWorkingData(at directory: URL) throws -> Data {
        // Without its own `.git`, git would run in the enclosing repository instead.
        guard FileManager.default.fileExists(atPath: (directory.path as NSString).appendingPathComponent(".git")) else {
            throw GitError.commandFailed("“\(directory.lastPathComponent)” is a folder, not a checked-out submodule.")
        }
        let submodule = GitRepository(url: directory)
        guard let head = try? submodule.run(["rev-parse", "--verify", "--quiet", "HEAD"]) else {
            throw GitError.commandFailed("“\(directory.lastPathComponent)” is a repository with no commits yet.")
        }
        let commit = head.trimmingCharacters(in: .whitespacesAndNewlines)
        // Untracked files don't make `git diff` print `-dirty`, so they don't count here either.
        let status = try submodule.run(["status", "--porcelain", "--untracked-files=no", "--ignore-submodules=none"])
        let dirty = !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Data(GitEntry.submoduleText(commit: commit, dirty: dirty).utf8)
    }

    /// The exact bytes git stores for `object` (`<rev>:<path>` or `:<stage>:<path>`), with no
    /// `.gitattributes` conversion. An LFS file reads as its pointer text here.
    func rawBlobData(object: String) throws -> Data {
        // Unlike `show`, this refuses an entry that names a commit, whose log could run a program.
        try runData(["cat-file", "blob", "--end-of-options", object])
    }

    /// What `git add` would record for working-copy files, by path; nothing is written. Clean filters
    /// (line endings, Git LFS) apply, so an unmodified file has the object the index already holds.
    /// A path that is gone or can't be read is left out.
    func workingEntries(paths: [String]) -> [String: GitEntry] {
        var result: [String: GitEntry] = [:]
        var files: [(path: String, mode: String)] = []
        // Git records no executable bit where the volume doesn't keep one.
        lazy var keepsModes = (try? run(["config", "--type=bool", "--get", "core.fileMode"]))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) != "false" } ?? true
        for path in paths {
            let fullPath = ComparisonSource.workingCopyPath(repo: url, path: path)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath) else { continue }
            switch attributes[.type] as? FileAttributeType {
            case .typeSymbolicLink:
                // `hash-object <path>` would follow the link.
                guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: fullPath),
                      let out = try? runData(["hash-object", "--stdin"], input: Data(destination.utf8)) else { continue }
                result[path] = GitEntry(mode: GitEntry.symlinkMode, object: Self.trimmed(out))
            case .typeDirectory:
                guard let text = try? Self.submoduleWorkingData(at: URL(fileURLWithPath: fullPath, isDirectory: true))
                else { continue }
                let commit = Self.trimmed(text).split(separator: " ").last.map(String.init) ?? ""
                result[path] = GitEntry(mode: GitEntry.submoduleMode, object: commit)
            case .typeRegular:
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                let mode = permissions & 0o100 != 0 ? GitEntry.executableMode : GitEntry.fileMode
                files.append((path, keepsModes ? mode : (try? indexEntry(path: path))?.mode ?? GitEntry.fileMode))
            default: continue
            }
        }
        var start = 0
        while start < files.count {
            let chunk = Array(files[start..<min(start + 100, files.count)])
            start += chunk.count
            let objects = hashObjects(chunk.map(\.path))
            if let objects, objects.count == chunk.count {
                for (file, object) in zip(chunk, objects) { result[file.path] = GitEntry(mode: file.mode, object: object) }
            } else {
                // One unreadable file fails the whole command.
                for file in chunk {
                    if let object = hashObjects([file.path])?.first {
                        result[file.path] = GitEntry(mode: file.mode, object: object)
                    }
                }
            }
        }
        return result
    }

    private func hashObjects(_ paths: [String]) -> [String]? {
        guard let out = try? runData(["hash-object", "--"] + paths, timeout: Self.filteredReadTimeout) else { return nil }
        return Self.trimmed(out).split(separator: "\n").map(String.init)
    }

    private static func trimmed(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads a blob the way `git checkout` would write it to the working tree, using the working
    /// tree's current `.gitattributes`: eol/`text`/`core.autocrlf`, `ident`, `working-tree-encoding`,
    /// and smudge filters such as Git LFS are applied. The working-copy side is read straight from
    /// disk, so without this a CRLF checkout shows every line as changed and an LFS file compares
    /// its pointer text against the real file.
    ///
    /// The stored blob is the result whenever filtering is skipped or fails:
    /// - an LFS pointer declaring more than `GitLFSPointer.smudgeLimit` stays a pointer, so a
    ///   multi-gigabyte object is never downloaded and held in memory for a comparison;
    /// - a filter that cannot run (`git-lfs` not installed, no network to fetch the object) makes
    ///   git fail for a `required` filter, and a filter still running after
    ///   `filteredReadTimeout` is stopped, so an offline LFS fetch can't stall the comparison.
    /// A timed-out filter is stopped along with git.
    func checkoutData(object: String, timeout: TimeInterval = Self.filteredReadTimeout) throws -> Data {
        // Only a blob small enough to be an LFS pointer is read up front; anything larger is read
        // raw only if filtering fails, so a large blob never has two copies in memory at once.
        // A missing object fails here, so its error is the one reported.
        let sizeText = try run(["cat-file", "-s", "--end-of-options", object])
        let storedSize = Int64(sizeText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .max
        if storedSize <= GitLFSPointer.maximumSize {
            let stored = try rawBlobData(object: object)
            if let pointer = GitLFSPointer(data: stored), pointer.size > GitLFSPointer.smudgeLimit {
                return stored
            }
            return (try? runData(["cat-file", "--filters", "--end-of-options", object],
                                 timeout: timeout)) ?? stored
        }
        if let filtered = try? runData(["cat-file", "--filters", "--end-of-options", object],
                                       timeout: timeout) {
            return filtered
        }
        return try rawBlobData(object: object)
    }

    /// How long a filtered read may run before falling back to the stored blob.
    static let filteredReadTimeout: TimeInterval = 30

    /// Where package managers put filter programs such as `git-lfs`. An app launched from Finder or
    /// the Dock inherits launchd's minimal PATH, which has none of these, so a repository whose
    /// clean or smudge filter is `git-lfs` would fail `git status`/`git diff` as well as reads.
    /// They are appended, so a PATH the user already set still wins.
    static let filterSearchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]

    // MARK: - Parsing

    /// Parses NUL-delimited `git diff --raw -z` (or `--name-status -z`) output. `-z` is essential:
    /// without it git C-quotes any non-ASCII or whitespace-containing filename, and tab-splitting
    /// breaks on those. For a rename/copy, `-z` emits `STATUS\0oldpath\0newpath\0` (old before new).
    /// A `--raw` status token is `:<old mode> <new mode> <old object> <new object> <STATUS>`; its
    /// modes mark rows whose either side is a symbolic link or a submodule, and modes and objects
    /// (in full, with `--no-abbrev`) are kept as the row's `entries`.
    func parseNameStatus(_ out: String) -> [GitChangedFile] {
        var files: [GitChangedFile] = []
        let tokens = out.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < tokens.count {
            var code = Substring(tokens[i])
            i += 1
            var isLinkOrSubmodule = false
            var entries: GitEntryPair?
            if code.hasPrefix(":") {
                let fields = code.dropFirst().split(separator: " ")
                guard fields.count >= 5 else { continue }
                isLinkOrSubmodule = GitEntry.isLinkOrSubmoduleMode(fields[0])
                    || GitEntry.isLinkOrSubmoduleMode(fields[1])
                entries = GitEntryPair(rawFields: fields)
                code = fields[fields.count - 1]
            }
            guard let letter = code.first else { continue }   // skips the trailing empty token
            let status = GitFileStatus(letter: letter)
            if status == .renamed || status == .copied {
                guard i + 1 < tokens.count else { break }
                files.append(GitChangedFile(path: tokens[i + 1], oldPath: tokens[i], status: status,
                                            isLinkOrSubmodule: isLinkOrSubmodule, entries: entries))
                i += 2
            } else {
                guard i < tokens.count else { break }
                let path = tokens[i]
                i += 1
                if !path.isEmpty {
                    files.append(GitChangedFile(path: path, oldPath: nil, status: status,
                                                isLinkOrSubmodule: isLinkOrSubmodule, entries: entries))
                }
            }
        }
        return files
    }

    /// Parses NUL-delimited `git diff --numstat -z` output into line counts keyed by the new path.
    /// A record is `added\tdeleted\tpath\0`; a rename or copy leaves the path empty and follows it
    /// with `old\0new\0`. Binary files report `-` for both counts.
    func parseNumstat(_ out: String) -> [String: GitLineStat] {
        var result: [String: GitLineStat] = [:]
        let tokens = out.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < tokens.count {
            let record = tokens[i]
            i += 1
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }   // skips the trailing empty token
            let stat = GitLineStat(added: Int(fields[0]), deleted: Int(fields[1]))
            var path = String(fields[2])
            if path.isEmpty {
                guard i + 1 < tokens.count else { break }
                path = tokens[i + 1]   // old path, then new path
                i += 2
            }
            if !path.isEmpty { result[path] = stat }
        }
        return result
    }

    /// Fills in each file's `lineStat` from a `--numstat` run of the same diff.
    func attachingLineStats(_ stats: [String: GitLineStat], to files: [GitChangedFile]) -> [GitChangedFile] {
        files.map { file in
            var file = file
            file.lineStat = stats[file.path]
            return file
        }
    }

    /// Parses NUL-delimited `git status --porcelain -z` output. Each record is `XY <path>`; for a
    /// rename/copy the ORIGINAL path follows as a separate NUL token AFTER the record (new-then-old,
    /// the reverse of `diff -z`). The previous tab/line parser produced phantom garbled entries from
    /// that trailing token and dropped rename origins.
    func parsePorcelain(_ out: String) -> [GitChangedFile] {
        let unmergedCodes: Set<String> = ["DD", "AU", "UD", "UA", "DU", "AA", "UU"]
        var files: [GitChangedFile] = []
        let tokens = out.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < tokens.count {
            let entry = tokens[i]
            i += 1
            // By scalar: a path starting with a combining mark forms one Character with the space.
            let scalars = entry.unicodeScalars
            guard scalars.count >= 4 else { continue }   // "XY " + at least one path char
            let x = Character(scalars[scalars.startIndex])
            let y = Character(scalars[scalars.index(after: scalars.startIndex)])
            let path = String(scalars.dropFirst(3))
            var oldPath: String? = nil
            if x == "R" || x == "C" || y == "R" || y == "C", i < tokens.count {
                oldPath = tokens[i]   // the rename/copy origin
                i += 1
            }
            let xy = String([x, y])
            let status: GitFileStatus
            if unmergedCodes.contains(xy) {
                status = .conflicted
            } else {
                let letter: Character = (x != " " && x != "?") ? x : (x == "?" ? "?" : y)
                status = GitFileStatus(letter: letter == " " ? "M" : letter)
            }
            files.append(GitChangedFile(path: path, oldPath: oldPath, status: status))
        }
        return files
    }

    /// Resolves HEAD to this repository's empty-tree object when it has no commits yet. Asking Git
    /// to hash empty tree input derives the correct object ID for both SHA-1 and SHA-256 repos.
    /// Other references retain normal Git error behavior rather than becoming an empty tree.
    func diffBase(for ref: String) throws -> String {
        guard ref == "HEAD" else { return ref }
        guard (try? run(["rev-parse", "--verify", "--quiet", "HEAD^{tree}"])) != nil else {
            let hash = try run(["hash-object", "-t", "tree", "--stdin"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hash.isEmpty else {
                throw GitError.commandFailed("Git did not return an empty-tree object ID.")
            }
            return hash
        }
        return ref
    }

    /// One entry per unmerged path, carrying its Ours/Theirs/Base stage endpoints. Porcelain is
    /// authoritative for unmerged state.
    private func currentConflicts() throws -> [GitChangedFile] {
        let status = try run(["status", "--porcelain", "-uall", "-z"])
        let parsedConflicts = parsePorcelain(status).filter { $0.status == .conflicted }
        guard !parsedConflicts.isEmpty else { return [] }
        let stagesByPath = try unmergedStages()
        return parsedConflicts.map { file -> GitChangedFile in
            var file = file
            let stages = stagesByPath[file.path, default: [:]]
            // Porcelain has no modes; a conflicted link or submodule still opens as text.
            file.isLinkOrSubmodule = stages.values.contains { $0.isSymlink || $0.isSubmodule }
            file.comparison = GitFileComparison(
                a: stages[2] != nil ? .indexStage(2) : nil,
                aPath: file.path,
                aLabel: "Ours",
                b: stages[3] != nil ? .indexStage(3) : nil,
                bPath: file.path,
                bLabel: "Theirs",
                base: stages[1] != nil ? .indexStage(1) : nil)
            file.layer = .conflict
            file.entries = GitEntryPair(before: stages[2], after: stages[3])
            return file
        }
    }

    /// `git diff <ref>` may report a conflicted path as merely modified and `git diff` can emit both
    /// U and M records. Replace all records for a conflicted path with exactly one conflicted entry,
    /// and include index-only conflicts that a net reference-to-worktree diff might otherwise omit.
    static func applying(conflicts: [GitChangedFile], to files: [GitChangedFile]) -> [GitChangedFile] {
        guard !conflicts.isEmpty else { return files }
        // Git can list two paths that are equal as Swift strings: names that differ only in Unicode
        // normalization, or in bytes that aren't UTF-8. One entry stands for both.
        let conflictsByPath = Dictionary(conflicts.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var emitted = Set<String>()
        var result: [GitChangedFile] = []
        result.reserveCapacity(files.count + conflicts.count)

        for file in files {
            guard let conflict = conflictsByPath[file.path] else {
                result.append(file)
                continue
            }
            if emitted.insert(file.path).inserted { result.append(conflict) }
        }
        for conflict in conflicts where emitted.insert(conflict.path).inserted {
            result.append(conflict)
        }
        return result
    }

    /// The index entry at each stage of every unresolved path. Stage 1 is the common ancestor (absent for
    /// add/add), stage 2 is ours and stage 3 is theirs; a missing stage represents a deletion and is intentionally modeled as an empty comparison
    /// source rather than making `git show :path` fail on the absent stage-0 entry.
    private func unmergedStages() throws -> [String: [Int: GitEntry]] {
        let out = try run(["ls-files", "--unmerged", "-z", "--"])
        var result: [String: [Int: GitEntry]] = [:]
        for record in out.split(separator: "\u{0}", omittingEmptySubsequences: true) {
            // `<mode> SP <object> SP <stage> TAB <path>`
            guard let tab = record.firstIndex(of: "\t") else { continue }
            let fields = record[..<tab].split(separator: " ")
            guard fields.count == 3, let stage = Int(fields[2]) else { continue }
            let path = String(record[record.index(after: tab)...])
            result[path, default: [:]][stage] = GitEntry(mode: String(fields[0]), object: String(fields[1]))
        }
        return result
    }

    // MARK: - Process

    @discardableResult
    func run(_ args: [String]) throws -> String {
        let data = try runData(args)
        // Lossy decode: a single invalid UTF-8 byte becomes U+FFFD rather than nil'ing the whole
        // string (which used to blank the entire commit history / diff). The ASCII record
        // separators we parse on (NUL, US, RS, tab) survive lossy decoding intact.
        return String(decoding: data, as: UTF8.self)
    }

    /// Settings every git run overrides, submodules it looks into included, so that a repository (from
    /// an archive, say) can't run its file system monitor or hooks just by being opened. Git starts the
    /// program `core.fsmonitor` names whenever it looks for changed files, and its answer can also hide
    /// changes; `git diff` runs the `post-index-change` hook when it refreshes the index. Newer versions
    /// also define hooks in configuration; `RepositoryTrust` turns off those of the repository by name,
    /// for git 2.54, which has no switch for an event. Autocorrection would let an alias with a similar
    /// name stand in for a missing command, and saving cookies during a download would write to any file
    /// the repository picks. After a download git also tidies up and writes a commit graph, and settings can
    /// have it fetch bundles or packs from other addresses, or reopen a file next to a new pack (`unpackLimit`), or change its permissions (`sharedRepository`, see `SharedIndex`): a viewer needs none of it, and each can write
    /// through a link planted in the git directory. Filters and programs that download missing objects, which
    /// some repositories need, are up to `RepositoryTrust`.
    private static let safeConfiguration = [
        "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "hook.post-index-change.enabled=false",
        "-c", "help.autocorrect=0", "-c", "log.showSignature=false",
        "-c", "http.saveCookies=false", "-c", "maintenance.auto=false", "-c", "gc.auto=0",
        "-c", "fetch.writeCommitGraph=false", "-c", "fetch.bundleURI=", "-c", "fetch.uriProtocols=",
        "-c", "fetch.unpackLimit=2147483647", "-c", "core.sharedRepository=umask",
    ]

    /// Variables that point git at one repository or change what it reads there, whatever `-C` says:
    /// `git rev-parse --local-env-vars`, plus the pathspec and external-diff ones.
    static let repositoryVariables = [
        "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_CONFIG", "GIT_CONFIG_COUNT",
        "GIT_CONFIG_PARAMETERS", "GIT_DIR", "GIT_GRAFT_FILE", "GIT_IMPLICIT_WORK_TREE",
        "GIT_INDEX_FILE", "GIT_NO_REPLACE_OBJECTS", "GIT_OBJECT_DIRECTORY", "GIT_PREFIX",
        "GIT_REPLACE_REF_BASE", "GIT_SHALLOW_FILE", "GIT_WORK_TREE",
        "GIT_NAMESPACE", "GIT_EXTERNAL_DIFF", "GIT_DIFF_OPTS", "GIT_LITERAL_PATHSPECS",
        "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",
    ]

    /// `environment` without `repositoryVariables`. Git sets some of them for the tools it runs, so
    /// an app started by `git difftool` (or a hook) can inherit them, and every repository opened
    /// afterwards would show that one's history and changes.
    static func withoutRepositoryVariables(_ environment: [String: String]) -> [String: String] {
        environment.filter { !repositoryVariables.contains($0.key) }
    }

    /// Runs git and returns its stdout. With a `timeout`, git is terminated if it is still running
    /// after that many seconds, which surfaces as a `commandFailed` error. `input` is git's stdin; it
    /// is written before git starts, so it has to fit in a pipe's buffer (a link's destination does).
    /// `environment` is added last, so it can set one of `repositoryVariables` for this run.
    /// Programs the repository's own configuration names stay off unless it is trusted (`RepositoryTrust`).
    /// If git keeps starting programs without end, all of them are stopped and it runs again with downloads
    /// and filters off.
    func runData(_ args: [String], input: Data? = nil, timeout: TimeInterval? = nil,
                 environment: [String: String] = [:]) throws -> Data {
        func run() throws -> Data {
            let trust = try RepositoryTrust.shared.prepare(self, running: args)
            let index = trust.sharedDirectory.flatMap(SharedIndex.init(gitDirectory:))
            defer {
                index?.keepPermissions()
                withExtendedLifetime(trust.storageSettings) {}
            }
            do {
                return try launch(args, input: input, timeout: timeout, environment: trust.environment.merging(environment) { $1 })
            } catch GitError.commandFailed(let message)
                where Self.missingObjectMessages.contains(where: message.contains) && RepositoryTrust.shared.hasStoppedPrograms(in: self) {
                throw GitError.commandFailed("This needs a file the repository doesn’t have. Downloading it made git start itself again and again, so downloads are off until you reopen Differentialis.")
            }
        }
        do {
            return try run()
        } catch is RunawayPrograms {
            try RepositoryTrust.shared.stopPrograms(in: self)
            do { return try run() } catch is RunawayPrograms { throw GitError.commandFailed("git kept starting more programs") }
        }
    }

    /// What git says, depending on its version and the command, when it lacks an object and can't download it.
    private static let missingObjectMessages = ["lazy fetching disabled", "not allowed", "could not get object info", "could not fetch", "unable to read"]

    /// `runData` without asking `RepositoryTrust`, for its own look at the configuration. Anything else
    /// goes through `runData`.
    func launch(_ args: [String], input: Data? = nil, timeout: TimeInterval? = nil,
                environment: [String: String] = [:]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.gitPath)
        process.arguments = ["-C", url.path] + Self.safeConfiguration + args

        var env = Self.withoutRepositoryVariables(ProcessInfo.processInfo.environment)
        env["PATH"] = Self.appendingSearchPaths(Self.filterSearchPaths, to: env["PATH"])
        env["GIT_TERMINAL_PROMPT"] = "0"   // never block waiting for credentials on stdin
        env["GIT_OPTIONAL_LOCKS"] = "0"    // read-only ops shouldn't contend for the index lock
        env["LC_ALL"] = "C"                // stable, non-localized output for parsing
        process.environment = env.merging(environment) { $1 }
        if let input {
            let stdin = Pipe()
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            process.standardInput = stdin
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let runs = GitRuns.shared
        let running: ProcessBox
        do {
            running = try runs.start(process)
        } catch {
            throw GitError.commandFailed("Failed to launch git: \(error.localizedDescription)")
        }
        running.watch()
        defer {
            running.stopWatching()
            runs.remove(running)
        }
        var watchdog: DispatchWorkItem?
        if let timeout {
            let item = DispatchWorkItem { running.terminateIfRunning() }
            running.queue.asyncAfter(deadline: .now() + timeout, execute: item)
            watchdog = item
        }
        defer { watchdog?.cancel() }

        // Drain both pipes without deadlocking: a large diff can fill the stdout pipe buffer and
        // block git before it ever writes stderr, while the old code sat reading stderr first.
        // Read stderr concurrently and stdout on this thread, then join. Each is closed once read: the
        // watchdog (until its deadline) and the autorelease pool of a caller's loop both keep the
        // process, and with it two open files per call.
        let errSink = ByteSink()
        let stderrHandle = stderr.fileHandleForReading
        let queue = DispatchQueue(label: "app.differentialis.git.stderr")
        queue.async {
            errSink.data = stderrHandle.readDataToEndOfFile()
            try? stderrHandle.close()
        }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        try? stdout.fileHandleForReading.close()
        process.waitUntilExit()
        if running.ranAway { throw RunawayPrograms() }
        if running.timedOut, process.terminationReason == .uncaughtSignal {
            // A program that left git's process group isn't stopped and can hold stderr open, so don't
            // wait on that pipe; its background read ends with that program.
            throw GitError.commandFailed("git timed out after \(Int(timeout ?? 0)) seconds")
        }
        queue.sync {}   // ensure the stderr read has finished before we touch errSink
        if process.terminationStatus != 0 {
            let message = String(data: errSink.data, encoding: .utf8) ?? "git exited with \(process.terminationStatus)"
            throw GitError.commandFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return outData
    }
}

extension GitRepository {
    /// Appends each directory not already on `path` (a colon-separated PATH value).
    static func appendingSearchPaths(_ directories: [String], to path: String?) -> String {
        var entries = (path ?? "").split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        if entries.isEmpty { entries = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] }
        for directory in directories where !entries.contains(directory) {
            entries.append(directory)
        }
        return entries.joined(separator: ":")
    }
}

/// Git, or something it ran, kept starting more programs.
private struct RunawayPrograms: Error {}

/// Stops a git process, with everything it started, from another queue: after a timeout, or when it starts
/// programs without end. A partial clone's server can have git download an object with a git that needs
/// another download for it, and so on, and each goes on when the one before it is stopped. `Process` is thread-safe for `isRunning` and `terminate()`, but is not marked `Sendable`.
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    let identifier: pid_t
    /// Whether git leads a group of its own, which everything it starts joins.
    let leadsGroup: Bool
    /// Its own, since the shared ones wait while every thread they may use is busy.
    let queue = DispatchQueue(label: "app.differentialis.git.watch", qos: .userInitiated)
    private let lock = NSLock()
    private var didTimeOut = false
    private var didRunAway = false
    private var isOver = false
    private var nesting: Set<pid_t> = []
    private var timer: DispatchSourceTimer?

    init(_ process: Process) {
        self.process = process
        identifier = process.processIdentifier
        leadsGroup = identifier > 1 && getpgid(identifier) == identifier
    }

    var timedOut: Bool { lock.withLock { didTimeOut } }
    var ranAway: Bool { lock.withLock { didRunAway } }

    func terminateIfRunning() {
        lock.withLock {
            guard isRunning() else { return }
            didTimeOut = true
            if leadsGroup { ProcessGroup.stop([identifier]) } else { process.terminate() }
        }
    }

    /// Looks at git's programs ten times a second.
    func watch() {
        guard leadsGroup else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.stopIfRunningAway() }
        self.timer = timer
        timer.resume()
    }

    func stopWatching() {
        timer?.cancel()
        lock.withLock { isOver = true }
    }

    private func stopIfRunningAway() {
        lock.withLock {
            guard isRunning(), !didRunAway, ProcessGroup.isRunningAway(ProcessGroup.members(of: identifier), nesting: &nesting) else { return }
            didRunAway = true
            ProcessGroup.stop([identifier])
        }
    }

    /// Whether git, or something it started, still runs. Once nothing does, its number can go to another
    /// program, so the answer stays no.
    private func isRunning() -> Bool {
        if !isOver, !process.isRunning { isOver = !leadsGroup || kill(-identifier, 0) != 0 }
        return !isOver
    }
}

/// Every git process the app is waiting for. The app only reads with git, so quitting can stop them all;
/// one that keeps starting others would go on without the app.
final class GitRuns: @unchecked Sendable {
    @TaskLocal static var shared = GitRuns()

    private let lock = NSLock()
    private var running: [ObjectIdentifier: ProcessBox] = [:]
    private var hasEnded = false

    /// Starts and records it in one step, so none can start unseen while the app quits.
    fileprivate func start(_ process: Process) throws -> ProcessBox {
        try lock.withLock {
            guard !hasEnded else { throw CancellationError() }
            try process.run()
            let box = ProcessBox(process)
            running[ObjectIdentifier(box)] = box
            return box
        }
    }

    fileprivate func remove(_ box: ProcessBox) {
        _ = lock.withLock { running.removeValue(forKey: ObjectIdentifier(box)) }
    }

    /// Stops them, and lets no other start.
    func end() {
        lock.withLock {
            hasEnded = true
            ProcessGroup.stop(running.values.filter(\.leadsGroup).map(\.identifier))
        }
    }
}

/// The programs of one process group.
enum ProcessGroup {
    struct Member {
        var identifier: pid_t
        var parent: pid_t
        /// Whether it is git downloading an object that a partial clone lacks.
        var isDownload = false
    }

    /// Far more than git, Git LFS, and a filter that works on many files at once ever run.
    private static let countLimit = 400
    /// A download is about six deep, and each level of submodules adds one.
    private static let depthLimit = 20

    /// Asks them to stop, which lets git remove its temporary files, then stops what is left. It repeats
    /// because one that is just being started can miss a signal.
    static func stop(_ groups: [pid_t]) {
        var groups = groups
        for pass in 0..<50 {
            groups.removeAll { kill(-$0, pass < 15 ? SIGTERM : SIGKILL) != 0 }
            if groups.isEmpty { return }
            usleep(2_000)
        }
    }

    /// Whether the programs don't come to an end: a download has had another inside it on two looks in a row,
    /// or there are too many, or they are nested too deep. A download asks for everything it needs, so an
    /// honest server never causes the first. The second look is a safety margin, since the programs aren't all
    /// looked at in the same instant. The number alone tells little: a server can have each download start
    /// several that end quickly, and never have many at once.
    /// `nesting` holds the downloads that had another inside them on the look before.
    static func isRunningAway(_ members: [Member], nesting: inout Set<pid_t>) -> Bool {
        if members.count > countLimit { return true }
        let byIdentifier = Dictionary(members.map { ($0.identifier, $0) }) { first, _ in first }
        var nestingNow: Set<pid_t> = []
        for member in members {
            var depth = 1
            var ancestor = byIdentifier[member.parent]
            while let current = ancestor {
                depth += 1
                if depth > depthLimit { return true }
                if member.isDownload, current.isDownload { nestingNow.insert(current.identifier) }
                ancestor = byIdentifier[current.parent]
            }
        }
        defer { nesting = nestingNow }
        return !nesting.isDisjoint(with: nestingNow)
    }

    /// Those still running; ones that ended and wait for their parent to notice are left out. A program starts
    /// as a copy of its parent, with the parent's arguments, for as long as the start takes. Such a copy isn't
    /// a download yet. Whether it has started its own program is read before its arguments, so that the
    /// parent's arguments never count as its own.
    static func members(of group: pid_t) -> [Member] {
        #if canImport(Darwin)
        var identifiers = [pid_t](repeating: 0, count: 1_024)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), &identifiers, Int32(identifiers.count * MemoryLayout<pid_t>.size))
        return identifiers.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).compactMap { identifier in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(identifier, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
            let hasStarted = info.pbi_flags & UInt32(PROC_FLAG_EXEC) != 0
            return Member(identifier: identifier, parent: pid_t(info.pbi_ppid), isDownload: hasStarted && isDownload(arguments(of: identifier)))
        }
        #else
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap { entry in
            guard let identifier = pid_t(entry), getpgid(identifier) == group,
                  let file = FileManager.default.contents(atPath: "/proc/\(entry)/stat") else { return nil }
            // `number (name) state parent group session terminal terminal-group flags …`
            let text = String(decoding: file, as: UTF8.self)
            guard let close = text.lastIndex(of: ")") else { return nil }
            let rest = text[text.index(after: close)...].split(separator: " ")
            guard rest.count > 6, rest[0] != "Z", let parent = pid_t(rest[1]), let flags = UInt32(rest[6]) else { return nil }
            let hasStarted = flags & 0x40 == 0 // PF_FORKNOEXEC
            return Member(identifier: identifier, parent: parent, isDownload: hasStarted && isDownload(arguments(of: identifier)))
        }
        #endif
    }

    /// Git runs `git -c fetch.negotiationAlgorithm=noop fetch …` for each such download.
    private static func isDownload(_ arguments: Data) -> Bool {
        let words = arguments.split(separator: 0)
        return words.contains(Data("fetch".utf8)) && words.contains(Data("fetch.negotiationAlgorithm=noop".utf8))
    }

    /// A program's arguments, each ended by a zero byte.
    private static func arguments(of identifier: pid_t) -> Data {
        #if canImport(Darwin)
        // The number of arguments and the program's path come first, and its environment can follow.
        var name = [CTL_KERN, KERN_PROCARGS2, identifier]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0 else { return Data() }
        return Data(bytes.prefix(size).dropFirst(MemoryLayout<Int32>.size))
        #else
        return FileManager.default.contents(atPath: "/proc/\(identifier)/cmdline") ?? Data()
        #endif
    }
}

/// Reference box so a background pipe read can hand its bytes back without a data race on a `var`.
private final class ByteSink: @unchecked Sendable {
    var data = Data()
}

private extension String {
    /// The rest of the string after `prefix`, or nil when it doesn't start with it (or is only it).
    func removing(prefix: String) -> String? {
        guard hasPrefix(prefix), count > prefix.count else { return nil }
        return String(dropFirst(prefix.count))
    }
}
