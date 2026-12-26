import Foundation
import CoreServices

/// Settings ▸ General ▸ "Refresh automatically when files change": open comparisons, folder
/// comparisons, and repositories reload when what they show changes on disk.
enum AutoRefresh {
    static let key = "autoRefreshOnFileChange"
    static let defaultEnabled = true
}

// MARK: - Events

/// File-system events gathered over one burst.
struct FileEventBatch: Sendable, Equatable {
    /// Paths as FSEvents reports them: real paths, with symbolic links resolved (`/private/var`).
    var paths: Set<String> = []
    /// FSEvents dropped or merged events, or a watched folder itself moved: anything under it may
    /// have changed, so a listener should reload as if every path were in `paths`.
    var mustRescan = false

    var isEmpty: Bool { paths.isEmpty && !mustRescan }

    /// Whether everything `other` reports is already in this batch.
    func contains(_ other: FileEventBatch) -> Bool {
        (mustRescan || !other.mustRescan) && other.paths.isSubset(of: paths)
    }

    mutating func merge(_ other: FileEventBatch) {
        paths.formUnion(other.paths)
        mustRescan = mustRescan || other.mustRescan
    }

    /// Hands `batch` to a stream that buffers only its newest element. A batch the listener hasn't
    /// taken yet is merged into the new one rather than lost, so a listener busy reloading gets
    /// everything that happened meanwhile as one batch, and one more pass.
    static func deliver(_ batch: FileEventBatch, to continuation: AsyncStream<FileEventBatch>.Continuation) {
        var pending = batch
        while case .dropped(let unread) = continuation.yield(pending), !pending.contains(unread) {
            pending.merge(unread)
        }
    }
}

/// Decides when a burst of file-system events is over: `quiet` after the latest event, and never
/// later than `maxDelay` after the first, so a long run of writes (a checkout, a build) still
/// refreshes now and then instead of waiting for it to stop.
struct EventCoalescer: Sendable {
    let quiet: Duration
    let maxDelay: Duration
    private(set) var firstEvent: ContinuousClock.Instant?
    private(set) var lastEvent: ContinuousClock.Instant?

    init(quiet: Duration, maxDelay: Duration) {
        self.quiet = quiet
        self.maxDelay = max(quiet, maxDelay)
    }

    var isPending: Bool { firstEvent != nil }

    mutating func record(at now: ContinuousClock.Instant) {
        if firstEvent == nil { firstEvent = now }
        lastEvent = now
    }

    /// When the pending events are due; nil with none pending.
    var deadline: ContinuousClock.Instant? {
        guard let firstEvent, let lastEvent else { return nil }
        return min(lastEvent.advanced(by: quiet), firstEvent.advanced(by: maxDelay))
    }

    func isDue(at now: ContinuousClock.Instant) -> Bool {
        deadline.map { now >= $0 } ?? false
    }

    mutating func reset() {
        firstEvent = nil
        lastEvent = nil
    }
}

/// Collects events from the FSEvents queue until the consumer takes them as one batch, once the
/// burst they belong to is over (`EventCoalescer`). Thread-safe: FSEvents adds on its own queue.
final class FileEventBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var batch = FileEventBatch()
    private var coalescer: EventCoalescer

    init(quiet: Duration, maxDelay: Duration) {
        coalescer = EventCoalescer(quiet: quiet, maxDelay: maxDelay)
    }

    func add(_ paths: [String], mustRescan: Bool, at now: ContinuousClock.Instant = .now) {
        guard !paths.isEmpty || mustRescan else { return }
        lock.withLock {
            batch.paths.formUnion(paths)
            batch.mustRescan = batch.mustRescan || mustRescan
            coalescer.record(at: now)
        }
    }

    /// When the gathered events are due; nil with none gathered.
    var deadline: ContinuousClock.Instant? {
        lock.withLock { coalescer.deadline }
    }

    /// The gathered events, once due, emptying the buffer. Nil when nothing is due yet.
    func takeIfDue(at now: ContinuousClock.Instant = .now) -> FileEventBatch? {
        lock.withLock {
            guard coalescer.isDue(at: now) else { return nil }
            let taken = batch
            batch = FileEventBatch()
            coalescer.reset()
            return taken
        }
    }
}

// MARK: - FSEvents

enum DirectoryWatcher {
    /// Batches of changes under `directories` (and everything inside them), each delivered once a
    /// burst of events is over. Batches the listener hasn't taken yet merge into one
    /// (`FileEventBatch.deliver`), so a slow reload is followed by one more, not a queue of them.
    /// With `onlyPaths` (`FilePaths.key`s), events for other paths are dropped on the FSEvents
    /// queue: a file's folder may be large and busy. Watching stops when the consuming task is
    /// cancelled or stops iterating. Paths must be real paths (`FilePaths.canonical`), which is how
    /// FSEvents reports them. Ends at once when FSEvents can't watch them.
    static func batches(watching directories: [String],
                        onlyPaths: Set<String>? = nil,
                        latency: TimeInterval = 0.15,
                        quiet: Duration = .milliseconds(300),
                        maxDelay: Duration = .seconds(2)) -> AsyncStream<FileEventBatch> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let buffer = FileEventBuffer(quiet: quiet, maxDelay: maxDelay)
            // One pending wake-up at most: the buffer holds the events themselves.
            let (wakeUps, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            guard let stream = FSEventStreamHandle(paths: directories, latency: latency, handler: { paths, rescan in
                let kept = onlyPaths.map { only in paths.filter { only.contains(FilePaths.key($0)) } } ?? paths
                guard !kept.isEmpty || rescan else { return }
                buffer.add(kept, mustRescan: rescan)
                wake.yield()
            }) else {
                continuation.finish()
                return
            }
            let pump = Task {
                for await _ in wakeUps {
                    while let deadline = buffer.deadline {
                        if deadline > .now {
                            try? await Task.sleep(until: deadline, clock: .continuous)
                        }
                        if Task.isCancelled { return }
                        if let batch = buffer.takeIfDue() {
                            FileEventBatch.deliver(batch, to: continuation)
                            break
                        }
                    }
                }
            }
            continuation.onTermination = { _ in
                pump.cancel()
                wake.finish()
                stream.stop()
            }
        }
    }
}

/// One FSEvents stream with file-level events, delivered on a private serial queue.
final class FSEventStreamHandle: @unchecked Sendable {
    typealias Handler = @Sendable (_ paths: [String], _ mustRescan: Bool) -> Void

    /// What the C callback reaches through the stream's context pointer. Retained for the stream
    /// and released on its queue after the stream is gone, so a callback already queued can't
    /// outlive it.
    private final class Callback: Sendable {
        let handler: Handler
        init(_ handler: @escaping Handler) { self.handler = handler }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.differentialis.file-watcher")
    private var stream: FSEventStreamRef?
    private var info: UnsafeMutableRawPointer?

    init?(paths: [String], latency: TimeInterval, handler: @escaping Handler) {
        guard !paths.isEmpty else { return nil }
        let info = Unmanaged.passRetained(Callback(handler)).toOpaque()
        var context = FSEventStreamContext(version: 0, info: info, retain: nil, release: nil,
                                           copyDescription: nil)
        // WatchRoot: a watched folder that is moved or deleted reports RootChanged.
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagFileEvents
                                             | kFSEventStreamCreateFlagNoDefer
                                             | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, count, eventPaths, eventFlags, _ in
                FSEventStreamHandle.deliver(info: info, count: count, paths: eventPaths, flags: eventFlags)
            },
            &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        else {
            Unmanaged<Callback>.fromOpaque(info).release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            Unmanaged<Callback>.fromOpaque(info).release()
            return nil
        }
        self.stream = stream
        self.info = info
    }

    deinit { stop() }

    /// Stops the stream. Safe to call more than once.
    func stop() {
        let (stream, info) = lock.withLock { () -> (FSEventStreamRef?, UnsafeMutableRawPointer?) in
            defer { self.stream = nil; self.info = nil }
            return (self.stream, self.info)
        }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        if let info {
            let pointer = UInt(bitPattern: info)
            queue.async {
                guard let info = UnsafeMutableRawPointer(bitPattern: pointer) else { return }
                Unmanaged<Callback>.fromOpaque(info).release()
            }
        }
    }

    private static func deliver(info: UnsafeMutableRawPointer?, count: Int,
                                paths eventPaths: UnsafeMutableRawPointer,
                                flags eventFlags: UnsafePointer<FSEventStreamEventFlags>) {
        guard let info, count > 0 else { return }
        let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
        // kFSEventStreamCreateFlagUseCFTypes: the paths arrive as a CFArray of CFStrings.
        let array = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
        let rescanFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                                                  | kFSEventStreamEventFlagUserDropped
                                                  | kFSEventStreamEventFlagKernelDropped
                                                  | kFSEventStreamEventFlagRootChanged)
        var paths: [String] = []
        var rescan = false
        for index in 0..<min(count, array.count) {
            if eventFlags[index] & rescanFlags != 0 { rescan = true }
            if let path = array[index] as? String { paths.append(path) }
        }
        callback.handler(paths, rescan)
    }
}

// MARK: - Paths

enum FilePaths {
    /// `realpath(3)`: symbolic links resolved, `.`/`..` removed. Nil when the path doesn't exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The path FSEvents would report for `path`. With `followingFinalLink`, a symbolic link at
    /// `path` itself is followed too (a picked file compares its target); without, only its folder
    /// is resolved (a link inside a folder or working tree is compared as the link). A path that
    /// doesn't exist yet keeps its name under its resolved folder.
    static func canonical(_ path: String, followingFinalLink: Bool) -> String {
        let standardized = (path as NSString).standardizingPath
        if followingFinalLink, let real = realPath(standardized) { return real }
        let parent = (standardized as NSString).deletingLastPathComponent
        let name = (standardized as NSString).lastPathComponent
        guard !parent.isEmpty, parent != standardized else { return realPath(standardized) ?? standardized }
        return ((realPath(parent) ?? parent) as NSString).appendingPathComponent(name)
    }

    /// What two spellings of one path have in common on the default (case-insensitive,
    /// normalization-insensitive) macOS volume. Used only to match event paths, never to open files.
    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// `path` relative to `directory` (no leading `/`), compared component by component with
    /// `key`, keeping `path`'s own spelling. "" for the directory itself; nil outside it.
    static func relative(_ path: String, to directory: String) -> String? {
        let pathParts = path.split(separator: "/")
        let directoryParts = directory.split(separator: "/")
        guard pathParts.count >= directoryParts.count else { return nil }
        for (part, directoryPart) in zip(pathParts, directoryParts)
        where key(String(part)) != key(String(directoryPart)) {
            return nil
        }
        return pathParts.dropFirst(directoryParts.count).joined(separator: "/")
    }
}

extension ComparisonSource {
    /// The file on disk this side reads, spelled as FSEvents reports it, or nil when it has none
    /// (git blobs, pasted text, an absent side). Resolves paths, so call it off the main actor.
    var watchedPath: String? {
        switch self {
        case .file(let url): return FilePaths.canonical(url.path, followingFinalLink: true)
        case .symlink(let url): return FilePaths.canonical(url.path, followingFinalLink: false)
        case .workingCopy(let repo, let path):
            return FilePaths.canonical(Self.workingCopyPath(repo: repo, path: path), followingFinalLink: false)
        case .text, .gitBlob, .empty: return nil
        }
    }
}

// MARK: - Watched files

/// The files one comparison shows, and what they looked like last time: tells a batch that really
/// changed one of them from events about their neighbors (FSEvents watches folders) or repeats.
struct WatchedFiles: Sendable {
    /// Real paths, in order, without duplicates. Two names differing only in case are both kept
    /// (a case-sensitive volume can hold both).
    let paths: [String]
    /// Each file's folder, which is what FSEvents watches: an atomic save replaces the file itself.
    let directories: [String]
    /// `FilePaths.key` of every path, to drop other events early (`DirectoryWatcher.batches`).
    let pathKeys: Set<String>
    private let keys: [String: [String]]
    private var states: [String: State]

    /// A file's fingerprint plus its permissions: a chmod changes no other part of it, but the file
    /// mode banner shows it. Not in `FileFingerprint`, where a save would take it for new content.
    private struct State: Equatable {
        var fingerprint: FileFingerprint
        var permissions: Int?

        init(path: String) {
            fingerprint = FileFingerprint(of: URL(fileURLWithPath: path))
            permissions = ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions]
                as? NSNumber)?.intValue
        }
    }

    /// Takes each file's fingerprint (a stat), so call it off the main actor.
    init(paths candidates: [String]) {
        var seen = Set<String>()
        paths = candidates.filter { seen.insert($0).inserted }
        var directorySeen = Set<String>()
        directories = paths
            .map { ($0 as NSString).deletingLastPathComponent }
            .filter { !$0.isEmpty && directorySeen.insert($0).inserted }
        pathKeys = Set(paths.map(FilePaths.key))
        keys = Dictionary(grouping: paths, by: FilePaths.key)
        states = Dictionary(paths.map { ($0, State(path: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Whether `batch` changed a watched file since the last update (or since these were taken),
    /// remembering what they look like now. Stats files, so call it off the main actor.
    mutating func update(with batch: FileEventBatch) -> Bool {
        let touched: [String]
        if batch.mustRescan {
            touched = paths
        } else {
            touched = Set(batch.paths.flatMap { keys[FilePaths.key($0)] ?? [] }).sorted()
        }
        var changed = false
        for path in touched {
            let now = State(path: path)
            if states[path] != now {
                states[path] = now
                changed = true
            }
        }
        return changed
    }
}

// MARK: - Folder comparisons

enum FolderWatch {
    /// One compared folder: its real path, and what git ignores in it (nil outside a work tree or
    /// without Honor .gitignore).
    struct Root: Sendable {
        var path: String
        var gitIgnored: GitIgnoredPaths? = nil
    }

    /// Whether `batch` touched something a folder comparison of `roots` would list: not a `.git`
    /// folder's contents (always skipped), a path the ignore patterns leave out, or a path the last
    /// scan left out because git ignores it on this side (`ignoredPaths`: `FolderScanResult.ignored`
    /// as `FilePaths.key`s, which covers both sides; a path only the other side ignores still counts).
    static func isRelevant(_ batch: FileEventBatch, roots: [Root], ignoring rules: FolderIgnoreRules,
                           ignoredPaths: Set<String> = []) -> Bool {
        if batch.mustRescan { return true }
        return batch.paths.contains { path in
            roots.contains { root in
                guard let relative = FilePaths.relative(path, to: root.path), !relative.isEmpty else { return false }
                if isSkipped(relative, rules: rules) { return false }
                if let gitIgnored = root.gitIgnored, isHiddenByScan(relative, ignoredPaths: ignoredPaths),
                   gitIgnored.ignores(relativePath: relative, isDirectory: false)
                    || gitIgnored.ignores(relativePath: relative, isDirectory: true) {
                    return false
                }
                return true
            }
        }
    }

    /// The last scan left `relative`, or a folder above it, out.
    private static func isHiddenByScan(_ relative: String, ignoredPaths: Set<String>) -> Bool {
        guard !ignoredPaths.isEmpty else { return false }
        let parts = relative.split(separator: "/").map(String.init)
        return (1...max(parts.count, 1)).contains { depth in
            ignoredPaths.contains(FilePaths.key(parts.prefix(depth).joined(separator: "/")))
        }
    }

    /// A relative path a scan skips: inside `.git`, or ignored by a pattern, itself or by a folder
    /// above it.
    static func isSkipped(_ relative: String, rules: FolderIgnoreRules) -> Bool {
        let parts = relative.split(separator: "/").map(String.init)
        if parts.contains(".git") { return true }
        guard !rules.isEmpty else { return false }
        for depth in 1..<max(parts.count, 1) {
            if rules.matches(relativePath: parts.prefix(depth).joined(separator: "/"), isDirectory: true) {
                return true
            }
        }
        // The event doesn't say whether the path itself is a folder; a deleted one can't be asked.
        return rules.matches(relativePath: relative, isDirectory: false)
            || rules.matches(relativePath: relative, isDirectory: true)
    }
}

// MARK: - Repositories

/// What changed in a repository, sorted by what it means for the Repository view.
struct RepositoryDiskChange: Sendable, Equatable {
    /// `HEAD`, a branch or tag, merge or rebase state, the config, or events were lost: history,
    /// refs, and working changes all reload.
    var refs = false
    /// The index (staging): working changes reload.
    var index = false
    /// Working-tree paths that changed, relative to the root, as `FilePaths.key`s.
    var workingPaths: Set<String> = []

    var isEmpty: Bool { !refs && !index && workingPaths.isEmpty }

    /// Whether a working-tree change touched `relativePath`, or something inside it (a submodule).
    func touches(_ relativePath: String) -> Bool {
        let key = FilePaths.key(relativePath)
        return workingPaths.contains { $0 == key || $0.hasPrefix(key + "/") }
    }
}

/// The folders to watch for one repository and how to read their events: the working tree, plus
/// the git directory when it lives elsewhere (a linked worktree's, or a submodule's under the
/// superproject's `.git/modules`).
struct RepositoryWatch: Sendable {
    let root: String
    /// This working tree's git directory: `HEAD` and `index`.
    let gitDirectory: String?
    /// Where branches and tags live: the same as `gitDirectory`, except in a linked worktree.
    let commonDirectory: String?

    /// Reads `.git` (a folder, or a `gitdir:` file) and `commondir` directly, without running git.
    /// Resolves paths, so call it off the main actor.
    init(root url: URL) {
        let root = FilePaths.canonical(url.path, followingFinalLink: true)
        let directories = Self.gitDirectories(root: root)
        self.init(root: root, gitDirectory: directories.git, commonDirectory: directories.common)
    }

    init(root: String, gitDirectory: String?, commonDirectory: String?) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory ?? gitDirectory
    }

    /// The working tree, and each git directory outside it, without one inside another (FSEvents
    /// watches folders recursively).
    var directories: [String] {
        var result = [root]
        for directory in [gitDirectory, commonDirectory].compactMap({ $0 })
        where !result.contains(where: { FilePaths.relative(directory, to: $0) != nil }) {
            result.removeAll { FilePaths.relative($0, to: directory) != nil }
            result.append(directory)
        }
        return result
    }

    func changes(in batch: FileEventBatch) -> RepositoryDiskChange {
        var change = RepositoryDiskChange()
        if batch.mustRescan { change.refs = true }
        for path in batch.paths { classify(path, into: &change) }
        return change
    }

    /// Top-level git-directory entries that never change what the Repository view shows: object
    /// storage (a commit also moves a ref), reflogs, hooks, other worktrees, and submodules' own
    /// git directories.
    private static let ignoredGitFolders: Set<String> = [
        "objects", "logs", "hooks", "lfs", "modules", "worktrees", "rr-cache", "fsmonitor--daemon",
    ]
    /// Files git rewrites without changing anything shown: every fetch writes `FETCH_HEAD`, even
    /// one that brings nothing.
    private static let ignoredGitFiles: Set<String> = [
        "fetch_head", "commit_editmsg", "gc.pid", "gc.log", "description", "fsmonitor--daemon.ipc",
    ]

    private func classify(_ path: String, into change: inout RepositoryDiskChange) {
        if let gitDirectory, let relative = FilePaths.relative(path, to: gitDirectory) {
            // A linked worktree's git directory sits inside the common one, so check it first.
            classifyGit(relative, inWorktreeDirectory: true, into: &change)
            return
        }
        if let commonDirectory, commonDirectory != gitDirectory,
           let relative = FilePaths.relative(path, to: commonDirectory) {
            classifyGit(relative, inWorktreeDirectory: false, into: &change)
            return
        }
        guard let relative = FilePaths.relative(path, to: root), !relative.isEmpty else { return }
        // A nested repository's or submodule's `.git`, or a worktree's `.git` file.
        if relative.split(separator: "/").contains(where: { FilePaths.key(String($0)) == ".git" }) { return }
        change.workingPaths.insert(FilePaths.key(relative))
    }

    /// `relative` is inside this working tree's own git directory, or (when not
    /// `inWorktreeDirectory`) inside the common directory of a linked worktree, where only shared
    /// refs matter: its `HEAD` and `index` belong to the main working tree.
    private func classifyGit(_ relative: String, inWorktreeDirectory: Bool,
                             into change: inout RepositoryDiskChange) {
        let parts = relative.split(separator: "/").map { FilePaths.key(String($0)) }
        guard let first = parts.first, let last = parts.last else { return }
        if Self.ignoredGitFolders.contains(first) || last.hasSuffix(".lock") { return }
        if parts.count == 1 && Self.ignoredGitFiles.contains(first) { return }
        if !inWorktreeDirectory {
            // `reftable` holds the refs in a repository made with `--ref-format=reftable`.
            if ["refs", "packed-refs", "reftable", "config"].contains(first) { change.refs = true }
            return
        }
        if parts == ["index"] {
            change.index = true
        } else {
            change.refs = true
        }
    }

    /// This working tree's git directory and the common directory, both resolved.
    static func gitDirectories(root: String) -> (git: String?, common: String?) {
        let dotGit = (root as NSString).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDirectory) else { return (nil, nil) }
        var git = dotGit
        if !isDirectory.boolValue {
            guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = text.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("gitdir:") })
            else { return (nil, nil) }
            let value = String(line.dropFirst("gitdir:".count).drop(while: \.isWhitespace))
            guard !value.isEmpty else { return (nil, nil) }
            git = value.hasPrefix("/") ? value : (root as NSString).appendingPathComponent(value)
        }
        git = FilePaths.canonical(git, followingFinalLink: true)
        var common = git
        let commonFile = (git as NSString).appendingPathComponent("commondir")
        if let text = try? String(contentsOfFile: commonFile, encoding: .utf8) {
            let value = text.trimmingCharacters(in: .newlines)
            if !value.isEmpty {
                let path = value.hasPrefix("/") ? value : (git as NSString).appendingPathComponent(value)
                common = FilePaths.canonical(path, followingFinalLink: true)
            }
        }
        return (git, common)
    }
}
