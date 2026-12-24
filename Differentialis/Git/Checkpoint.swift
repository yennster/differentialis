import Foundation

/// The state of a repository's working copy at one moment, so later changes can be shown apart from
/// those already reviewed. Files that matched the commit checked out then are read from that commit;
/// every other one (changed, untracked, deleted) is recorded here, with a copy of its bytes.
struct Checkpoint: Codable, Sendable, Equatable {
    struct SavedFile: Codable, Sendable, Equatable {
        /// Nil when the file was missing from the working copy.
        var entry: GitEntry?
        /// The copy's name in the checkpoint's folder. Its extension is the file's git mode, which a
        /// patch from the checkpoint needs (`ComparisonSource.checkpointMode`).
        var copy: String?
        var fingerprint: FileFingerprint
    }

    var id = UUID()
    var repoPath: String
    var date: Date
    /// The commit HEAD was on, or the empty tree before the first commit.
    var base: String
    var files: [String: SavedFile]
    /// Changed files too large to keep, unreadable, or being written to all along. They're left out
    /// of what changed since.
    var skipped: [String]
    /// What git ignored then, a folder ending in `/`: such a file isn't new for no longer being ignored.
    var ignored: [String] = []
    /// How much the copies take up.
    var bytes: Int
}

/// Keeps one checkpoint per repository in the app's cache. Nothing is written to a repository: not
/// its index, refs, or objects. Runs git and reads files, so call it off the main actor.
struct CheckpointStore: Sendable {
    let root: URL
    /// A larger file is skipped, as is what doesn't fit in `checkpointLimit`, smallest files first.
    var fileLimit = 50 * 1_024 * 1_024
    var checkpointLimit = 250 * 1_024 * 1_024
    /// Waits before trying again to copy files that changed meanwhile.
    var retryDelays: [TimeInterval] = [0.1, 0.4]
    /// For all repositories together. Past it, the oldest other checkpoints go.
    var totalLimit = 1_024 * 1_024 * 1_024

    static let standard = CheckpointStore(
        root: (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
               ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Differentialis/Checkpoints", isDirectory: true))

    /// Setting deletes other copies, so two at once could leave a checkpoint without its own.
    private static let writing = NSLock()

    private func folder(for repo: GitRepository) -> URL {
        // FNV-1a: a stable name for the path. The manifest has the path itself.
        let path = Self.path(of: repo)
        let hash = path.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return root.appendingPathComponent(String(hash, radix: 16), isDirectory: true)
    }

    private static func path(of repo: GitRepository) -> String { repo.url.standardizedFileURL.path }

    private static func manifest(in folder: URL) -> Checkpoint? {
        (try? Data(contentsOf: folder.appendingPathComponent("checkpoint.json")))
            .flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) }
    }

    func checkpoint(for repo: GitRepository) -> Checkpoint? {
        Self.manifest(in: folder(for: repo)).flatMap { $0.repoPath == Self.path(of: repo) ? $0 : nil }
    }

    func remove(for repo: GitRepository) throws {
        try Self.writing.withLock {
            let folder = folder(for: repo)
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func copyURL(_ name: String, of checkpoint: Checkpoint, in repo: GitRepository) -> URL {
        folder(for: repo).appendingPathComponent(checkpoint.id.uuidString, isDirectory: true)
            .appendingPathComponent(name)
    }

    // MARK: - Setting

    /// Records the working copy as it is now, replacing the repository's earlier checkpoint once
    /// the new one is complete.
    func set(for repo: GitRepository, date: Date = Date()) throws -> Checkpoint {
        try Self.writing.withLock { try setLocked(for: repo, date: date) }
    }

    private func setLocked(for repo: GitRepository, date: Date) throws -> Checkpoint {
        let base = try repo.historyStart() ?? repo.diffBase(for: "HEAD")
        var checkpoint = Checkpoint(repoPath: Self.path(of: repo), date: date, base: base,
                                    files: [:], skipped: [], bytes: 0)
        let folder = folder(for: repo)
        let copies = folder.appendingPathComponent(checkpoint.id.uuidString, isDirectory: true)
        let fm = FileManager.default
        // Only for this user: a copied file may have been private.
        for url in [folder, copies] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        do {
            var pending = Array(try repo.changedPaths(since: base).keys)
            pending = try save(pending, of: repo, to: copies, in: &checkpoint)
            // A file written while it was being copied is taken again.
            for delay in retryDelays where !pending.isEmpty {
                Thread.sleep(forTimeInterval: delay)
                pending = try save(pending, of: repo, to: copies, in: &checkpoint)
            }
            checkpoint.skipped = (checkpoint.skipped + pending).sorted()
            // Only folders that are ignored themselves, unlike `ls-files --directory`, which also names
            // one that merely has nothing but ignored files in it so far.
            checkpoint.ignored = try repo.run(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all",
                                               "--ignored=matching"])
                .split(separator: "\0").filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.sorted()
            try JSONEncoder().encode(checkpoint)
                .write(to: folder.appendingPathComponent("checkpoint.json"), options: .atomic)
        } catch {
            try? fm.removeItem(at: copies)
            throw error
        }
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name != "checkpoint.json" && name != checkpoint.id.uuidString {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        prune(keeping: folder, bytes: checkpoint.bytes)
        return checkpoint
    }

    /// Returns the paths that changed meanwhile, which weren't saved.
    private func save(_ paths: [String], of repo: GitRepository, to copies: URL,
                      in checkpoint: inout Checkpoint) throws -> [String] {
        func fingerprint(_ path: String) -> FileFingerprint {
            FileFingerprint(of: URL(fileURLWithPath: ComparisonSource.workingCopyPath(repo: repo.url, path: path)))
        }
        let sized = paths.map { (path: $0, fingerprint: fingerprint($0)) }
            .sorted { ($0.fingerprint.size ?? 0, $0.path) < ($1.fingerprint.size ?? 0, $1.path) }
        var kept: [(path: String, fingerprint: FileFingerprint)] = []
        var planned = checkpoint.bytes
        for file in sized {
            guard repo.hasWorkingFile(file.path) else {
                checkpoint.files[file.path] = .init(entry: nil, copy: nil, fingerprint: file.fingerprint)
                continue
            }
            let size = Int(file.fingerprint.size ?? 0)
            guard size <= fileLimit, planned + size <= checkpointLimit else {
                checkpoint.skipped.append(file.path)
                continue
            }
            planned += size
            kept.append(file)
        }
        let entries = repo.workingEntries(paths: kept.map(\.path))
        var changed: [String] = []
        for file in kept {
            let source = ComparisonSource.workingCopy(repo: repo.url, path: file.path)
            let data = entries[file.path] == nil ? nil : try? source.loadData()
            guard fingerprint(file.path) == file.fingerprint else {
                changed.append(file.path)
                continue
            }
            guard let entry = entries[file.path], let data else {
                checkpoint.skipped.append(file.path)
                continue
            }
            let name = "\(checkpoint.files.count).\(entry.mode)"
            guard FileManager.default.createFile(atPath: copies.appendingPathComponent(name).path, contents: data,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            checkpoint.files[file.path] = .init(entry: entry, copy: name, fingerprint: file.fingerprint)
            checkpoint.bytes += data.count
        }
        return changed
    }

    private func prune(keeping folder: URL, bytes: Int) {
        let fm = FileManager.default
        var others: [(url: URL, checkpoint: Checkpoint)] = []
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name != folder.lastPathComponent {
            let url = root.appendingPathComponent(name, isDirectory: true)
            if let checkpoint = Self.manifest(in: url) {
                others.append((url, checkpoint))
            } else {
                try? fm.removeItem(at: url)   // Left by a quit halfway.
            }
        }
        others.sort { $0.checkpoint.date > $1.checkpoint.date }
        var total = others.reduce(bytes) { $0 + $1.checkpoint.bytes }
        while total > totalLimit, let oldest = others.popLast() {
            try? fm.removeItem(at: oldest.url)
            total -= oldest.checkpoint.bytes
        }
    }

    // MARK: - Comparing

    /// The files whose working copy differs from the checkpoint, by path, each carrying the two sides
    /// it compares. Commits, staging, and checkouts since then don't matter in themselves: only what
    /// the working copy holds. A file moved without edits is one renamed row.
    func changes(since checkpoint: Checkpoint, in repo: GitRepository) throws -> [GitChangedFile] {
        guard (try? repo.run(["cat-file", "-e", checkpoint.base])) != nil else {
            throw GitError.commandFailed("The commit this checkpoint was set on is no longer in the repository. Set a new checkpoint.")
        }
        let sinceBase = try repo.changedPaths(since: checkpoint.base)
        let skipped = Set(checkpoint.skipped)
        let paths = Set(sinceBase.keys).union(checkpoint.files.keys).subtracting(skipped).sorted()

        struct Candidate {
            var path: String
            var before: GitEntry?
            var side: GitSide?
            var exists: Bool
            /// Whether git already said the file differs from `before`.
            var isKnownChange: Bool
        }
        let ignored = Set(checkpoint.ignored)
        func wasIgnored(_ path: String) -> Bool {
            if ignored.contains(path) { return true }
            return !ignored.isEmpty && path.indices.contains { path[$0] == "/" && ignored.contains(String(path[...$0])) }
        }
        var candidates: [Candidate] = []
        for path in paths {
            let exists = repo.hasWorkingFile(path)
            if let saved = checkpoint.files[path] {
                guard saved.entry != nil || exists else { continue }
                if exists, let entry = saved.entry, repo.isUntouched(path, entry: entry, since: saved.fingerprint) { continue }
                let side = saved.copy.map { GitSide.checkpoint(copyURL($0, of: checkpoint, in: repo)) }
                candidates.append(Candidate(path: path, before: saved.entry, side: side, exists: exists,
                                            isKnownChange: saved.entry == nil || !exists))
            } else if let change = sinceBase[path] {
                guard change.before != nil || exists else { continue }
                if change.before == nil, wasIgnored(path), !repo.wasWritten(path, after: checkpoint.date) { continue }
                candidates.append(Candidate(path: path, before: change.before,
                                            side: change.before == nil ? nil : .ref(checkpoint.base), exists: exists,
                                            isKnownChange: change.before == nil || !exists || !change.isUntracked))
            }
        }

        if candidates.contains(where: { !$0.exists }) {
            let unchecked = try repo.pathsNotCheckedOut()
            candidates.removeAll { !$0.exists && unchecked.contains($0.path) }
        }

        // Hashed where only the content can tell, and to pair a deleted file with where it went.
        let someDeleted = candidates.contains { $0.before != nil && !$0.exists }
        let unread = candidates.filter { $0.exists && (!$0.isKnownChange || (someDeleted && $0.before == nil)) }
        let now = repo.workingEntries(paths: unread.map(\.path))
        candidates.removeAll { !$0.isKnownChange && now[$0.path] == $0.before }

        var movedFrom: [GitEntry: [Candidate]] = [:]
        for file in candidates where !file.exists {
            if let before = file.before { movedFrom[before, default: []].append(file) }
        }
        var origins: [String: Candidate] = [:]
        for file in candidates where file.exists && file.before == nil {
            guard let entry = now[file.path], movedFrom[entry]?.isEmpty == false else { continue }
            origins[file.path] = movedFrom[entry]?.removeFirst()
        }
        let moved = Set(origins.values.map(\.path))

        // A file the checkpoint didn't have may have been committed since.
        var sinceHead: [String: GitRepository.PathChange]? = [:]
        if candidates.contains(where: { $0.before == nil && origins[$0.path] == nil }) {
            let head = try? repo.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            sinceHead = head == checkpoint.base ? sinceBase : head.flatMap { try? repo.changedPaths(since: $0) }
        }

        return candidates.filter { !moved.contains($0.path) }.map { file in
            let origin = origins[file.path]
            let before = origin?.before ?? file.before
            let isLink = file.exists && repo.isLinkOrFolder(file.path)
            let status: GitFileStatus
            if origin != nil { status = .renamed }
            else if before == nil { status = .added }
            else if !file.exists { status = .deleted }
            else { status = isLink != (before.map { $0.isSymlink || $0.isSubmodule } ?? false) ? .typeChanged : .modified }
            return GitChangedFile(
                path: file.path, oldPath: origin?.path, status: status,
                comparison: GitFileComparison(
                    a: origin?.side ?? file.side, aPath: origin?.path ?? file.path, aLabel: "Checkpoint",
                    b: file.exists ? .workingCopy : nil, bPath: file.path, bLabel: "Working Copy"),
                isLinkOrSubmodule: isLink || before.map { $0.isSymlink || $0.isSubmodule } ?? false,
                entries: GitEntryPair(before: before, after: file.exists ? GitEntry(mode: "", object: "") : nil),
                isNewSinceHead: before == nil && (sinceHead.map { $0[file.path].map { $0.before == nil } ?? false } ?? true))
        }
    }

    /// Added and deleted lines per row of `changes(since:in:)`. Best effort: a large or unreadable
    /// file has no count.
    func lineStats(for files: [GitChangedFile], since checkpoint: Checkpoint, in repo: GitRepository) -> [String: GitLineStat] {
        var result: [String: GitLineStat] = [:]
        // Files that matched the commit are counted by git, all at once.
        var fromBase: [String: GitLineStat]?
        func baseStat(_ path: String) -> GitLineStat? {
            if fromBase == nil {
                let out = try? repo.run(["diff", "--numstat", "--no-renames", "-z", "--end-of-options", checkpoint.base, "--"])
                fromBase = out.map(repo.parseNumstat) ?? [:]
                // Git takes a file that left the index for deleted, even when it's still there.
                for (path, change) in (try? repo.changedPaths(since: checkpoint.base)) ?? [:]
                where change.isUntracked && repo.hasWorkingFile(path) { fromBase?[path] = nil }
            }
            return fromBase?[path]
        }

        let sizeLimit = 4 * 1_024 * 1_024
        var budget = 64 * 1_024 * 1_024
        func read(_ url: URL) -> Data? {
            guard let size = FileFingerprint(of: url).size, size <= sizeLimit, size <= budget,
                  let data = try? Data(contentsOf: url) else { return nil }
            budget -= data.count
            return data
        }
        for file in files where !file.isLinkOrSubmodule {
            if Task.isCancelled { break }
            let old: Data
            switch file.comparison?.a {
            case .ref?:
                result[file.path] = file.status == .renamed ? GitLineStat(added: 0, deleted: 0) : baseStat(file.path)
                continue
            case .checkpoint(let copy)?:
                guard let data = read(copy) else { continue }
                old = data
            default: old = Data()
            }
            var new = Data()
            if file.comparison?.b != nil {
                let path = ComparisonSource.workingCopyPath(repo: repo.url, path: file.path)
                guard let data = read(URL(fileURLWithPath: path)) else { continue }
                new = data
            }
            if old.prefix(8_000).contains(0) || new.prefix(8_000).contains(0) {
                result[file.path] = GitLineStat(added: nil, deleted: nil)
                continue
            }
            func lines(_ data: Data) -> [Data] {
                data.isEmpty ? [] : data.split(separator: 0x0A, omittingEmptySubsequences: false)
                    .dropLast(data.last == 0x0A ? 1 : 0).map { Data($0) }
            }
            var stat = (added: 0, deleted: 0)
            for edit in myersDiff(lines(old), lines(new)) {
                switch edit {
                case .insert: stat.added += 1
                case .delete: stat.deleted += 1
                case .equal: break
                }
            }
            result[file.path] = GitLineStat(added: stat.added, deleted: stat.deleted)
        }
        return result
    }
}

private extension GitRepository {
    struct PathChange {
        /// The file's entry in the commit; nil when it has none.
        var before: GitEntry?
        /// Not in the index, so git compared nothing.
        var isUntracked = false
    }

    /// Every path whose working copy may differ from `base`, renames as two paths. Not the paths of
    /// untracked repositories inside this one, which git lists as folders.
    func changedPaths(since base: String) throws -> [String: PathChange] {
        var result: [String: PathChange] = [:]
        let out = try run(["diff", "--raw", "--no-abbrev", "--no-renames", "-z", "--end-of-options", base, "--"])
        for file in parseNameStatus(out) {
            if file.status == .conflicted {
                // An unmerged path's record names neither side; a second one follows if it differs.
                if result[file.path] == nil {
                    result[file.path] = PathChange(before: try treeEntry(ref: base, path: file.path), isUntracked: true)
                }
            } else {
                result[file.path] = PathChange(before: file.entries?.before, isUntracked: file.status == .deleted)
            }
        }
        for file in try untrackedFiles() where !file.path.hasSuffix("/") {
            result[file.path, default: PathChange(before: nil)].isUntracked = true
        }
        return result
    }

    /// Tracked paths that are missing from the working copy without being deleted: those outside a
    /// sparse checkout, and submodules that aren't initialized (an empty folder).
    func pathsNotCheckedOut() throws -> Set<String> {
        var result: Set<String> = []
        // "<tag> <mode> <object> <stage>\t<path>"; the tag S is skip-worktree.
        for record in try run(["ls-files", "--stage", "-t", "-z"]).split(separator: "\0") {
            let isSubmodule = record.dropFirst(2).hasPrefix(GitEntry.submoduleMode)
            guard record.hasPrefix("S ") || isSubmodule, let tab = record.firstIndex(of: "\t") else { continue }
            let path = String(record[record.index(after: tab)...])
            if isSubmodule, !record.hasPrefix("S "), ComparisonSource.itemType(
                atPath: ComparisonSource.workingCopyPath(repo: url, path: path)) != .typeDirectory { continue }
            result.insert(path)
        }
        return result
    }

    func wasWritten(_ path: String, after date: Date) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: ComparisonSource.workingCopyPath(repo: url, path: path))
        return (attributes?[.modificationDate] as? Date).map { $0 >= date } ?? true
    }

    /// Whether the working copy has a file, link, or checked-out submodule at `path`; an ordinary
    /// folder that took a file's place isn't one, nor is what a link in place of its folder leads to.
    func hasWorkingFile(_ path: String) -> Bool {
        for slash in path.indices where path[slash] == "/" {
            let parent = ComparisonSource.workingCopyPath(repo: url, path: String(path[..<slash]))
            if ComparisonSource.itemType(atPath: parent) == .typeSymbolicLink { return false }
        }
        let fullPath = ComparisonSource.workingCopyPath(repo: url, path: path)
        switch ComparisonSource.itemType(atPath: fullPath) {
        case nil: return false
        case .typeDirectory?:
            return FileManager.default.fileExists(atPath: (fullPath as NSString).appendingPathComponent(".git"))
        default: return true
        }
    }

    func isLinkOrFolder(_ path: String) -> Bool {
        let type = ComparisonSource.itemType(atPath: ComparisonSource.workingCopyPath(repo: url, path: path))
        return type == .typeSymbolicLink || type == .typeDirectory
    }

    /// A cheap yes for a file nobody touched. A folder's own dates say nothing about a submodule.
    func isUntouched(_ path: String, entry: GitEntry, since fingerprint: FileFingerprint) -> Bool {
        guard !entry.isSubmodule else { return false }
        let fullPath = ComparisonSource.workingCopyPath(repo: url, path: path)
        guard FileFingerprint(of: URL(fileURLWithPath: fullPath)) == fingerprint else { return false }
        if entry.isSymlink { return true }
        let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath)
        let isExecutable = ((attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o100 != 0
        return isExecutable == (entry.mode == GitEntry.executableMode)
    }
}
