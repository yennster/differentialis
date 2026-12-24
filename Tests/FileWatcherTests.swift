import Testing
import Foundation
@testable import Differentialis

@Suite("File watching")
struct FileWatcherTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisWatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Coalescing

    @Test("a burst is due once it has been quiet, or after the longest delay")
    func coalescerDeadlines() {
        let start = ContinuousClock.now
        var coalescer = EventCoalescer(quiet: .milliseconds(300), maxDelay: .seconds(2))
        #expect(coalescer.deadline == nil)
        #expect(!coalescer.isDue(at: start.advanced(by: .seconds(10))))

        coalescer.record(at: start)
        #expect(coalescer.deadline == start.advanced(by: .milliseconds(300)))
        #expect(!coalescer.isDue(at: start.advanced(by: .milliseconds(299))))
        #expect(coalescer.isDue(at: start.advanced(by: .milliseconds(300))))

        // Each new event pushes the quiet period out...
        coalescer.record(at: start.advanced(by: .milliseconds(200)))
        #expect(coalescer.deadline == start.advanced(by: .milliseconds(500)))
        // ...but never past the longest delay after the first.
        for step in 1...20 {
            coalescer.record(at: start.advanced(by: .milliseconds(100 * step)))
        }
        #expect(coalescer.deadline == start.advanced(by: .seconds(2)))

        coalescer.reset()
        #expect(coalescer.deadline == nil)
        #expect(!coalescer.isPending)
    }

    @Test("a longest delay shorter than the quiet period acts as the quiet period")
    func coalescerClampsMaxDelay() {
        let start = ContinuousClock.now
        var coalescer = EventCoalescer(quiet: .milliseconds(500), maxDelay: .milliseconds(100))
        coalescer.record(at: start)
        #expect(coalescer.deadline == start.advanced(by: .milliseconds(500)))
    }

    @Test("the buffer gathers paths into one batch and hands it over only when due")
    func bufferGathersOneBatch() {
        let start = ContinuousClock.now
        let buffer = FileEventBuffer(quiet: .milliseconds(300), maxDelay: .seconds(2))
        #expect(buffer.takeIfDue(at: start) == nil)

        buffer.add(["/r/a.txt"], mustRescan: false, at: start)
        buffer.add(["/r/b.txt", "/r/a.txt"], mustRescan: false, at: start.advanced(by: .milliseconds(100)))
        buffer.add([], mustRescan: false, at: start.advanced(by: .milliseconds(250)))   // ignored
        #expect(buffer.deadline == start.advanced(by: .milliseconds(400)))
        #expect(buffer.takeIfDue(at: start.advanced(by: .milliseconds(399))) == nil)

        let batch = buffer.takeIfDue(at: start.advanced(by: .milliseconds(400)))
        #expect(batch == FileEventBatch(paths: ["/r/a.txt", "/r/b.txt"], mustRescan: false))
        #expect(buffer.deadline == nil)
        #expect(buffer.takeIfDue(at: start.advanced(by: .seconds(5))) == nil)

        buffer.add([], mustRescan: true, at: start.advanced(by: .seconds(6)))
        #expect(buffer.takeIfDue(at: start.advanced(by: .seconds(7))) == FileEventBatch(mustRescan: true))
    }

    @Test("a batch the listener hasn't taken merges into the next instead of being dropped")
    func deliveryMergesUnreadBatches() async {
        let (stream, continuation) = AsyncStream<FileEventBatch>.makeStream(bufferingPolicy: .bufferingNewest(1))
        FileEventBatch.deliver(FileEventBatch(paths: ["/r/a"]), to: continuation)
        FileEventBatch.deliver(FileEventBatch(paths: ["/r/b"]), to: continuation)
        FileEventBatch.deliver(FileEventBatch(paths: ["/r/c"], mustRescan: true), to: continuation)
        var iterator = stream.makeAsyncIterator()
        let merged = await iterator.next()
        #expect(merged == FileEventBatch(paths: ["/r/a", "/r/b", "/r/c"], mustRescan: true))

        FileEventBatch.deliver(FileEventBatch(paths: ["/r/d"]), to: continuation)
        continuation.finish()
        let next = await iterator.next()
        #expect(next == FileEventBatch(paths: ["/r/d"]))
        let end = await iterator.next()
        #expect(end == nil)
    }

    // MARK: - Paths

    @Test("relative paths match component by component, ignoring case and normalization")
    func relativePaths() {
        #expect(FilePaths.relative("/Users/me/Repo/src/a.swift", to: "/Users/me/Repo") == "src/a.swift")
        #expect(FilePaths.relative("/users/ME/repo/src/a.swift", to: "/Users/me/Repo") == "src/a.swift")
        #expect(FilePaths.relative("/Users/me/Repo", to: "/Users/me/Repo/") == "")
        #expect(FilePaths.relative("/Users/me/Repository/a", to: "/Users/me/Repo") == nil)
        #expect(FilePaths.relative("/Users/me", to: "/Users/me/Repo") == nil)
        #expect(FilePaths.relative("/Users/me/Caf\u{65}\u{301}/x", to: "/Users/me/Caf\u{e9}") == "x")
        #expect(FilePaths.relative("/a/b", to: "/") == "a/b")
    }

    @Test("canonical paths resolve folders like FSEvents, and the file itself only when asked")
    func canonicalPaths() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = try #require(FilePaths.realPath(directory.path))
        let target = directory.appendingPathComponent("target.txt")
        try Data("x".utf8).write(to: target)
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        // The temporary folder is under /var, a link to /private/var: FSEvents reports the latter.
        #expect(FilePaths.canonical(target.path, followingFinalLink: true) == real + "/target.txt")
        #expect(FilePaths.canonical(link.path, followingFinalLink: true) == real + "/target.txt")
        #expect(FilePaths.canonical(link.path, followingFinalLink: false) == real + "/link.txt")
        // Not created yet: kept by name under its resolved folder.
        #expect(FilePaths.canonical(directory.appendingPathComponent("new.txt").path, followingFinalLink: true)
                == real + "/new.txt")

        #expect(ComparisonSource.file(link).watchedPath == real + "/target.txt")
        #expect(ComparisonSource.symlink(link).watchedPath == real + "/link.txt")
        #expect(ComparisonSource.workingCopy(repo: directory, path: "link.txt").watchedPath == real + "/link.txt")
        #expect(ComparisonSource.text(content: "x", name: "x").watchedPath == nil)
        #expect(ComparisonSource.empty(name: "x").watchedPath == nil)
        #expect(ComparisonSource.gitIndex(repo: directory, path: "x").watchedPath == nil)
    }

    // MARK: - Watched files

    @Test("only a real change to a watched file counts, once")
    func watchedFilesNoticeChanges() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = try #require(FilePaths.realPath(directory.path))
        let a = real + "/a.txt", b = real + "/b.txt", other = real + "/other.txt"
        try Data("a".utf8).write(to: URL(fileURLWithPath: a))
        try Data("b".utf8).write(to: URL(fileURLWithPath: b))

        var files = WatchedFiles(paths: [a, b, a])
        var changed: Bool
        #expect(files.paths == [a, b])
        #expect(files.directories == [real])
        #expect(files.pathKeys == [FilePaths.key(a), FilePaths.key(b)])

        // An event without a change (a touch of the folder, a repeat) isn't one.
        changed = files.update(with: FileEventBatch(paths: [a]))
        #expect(!changed)
        // A neighbor's change isn't one either.
        try Data("other".utf8).write(to: URL(fileURLWithPath: other))
        changed = files.update(with: FileEventBatch(paths: [other]))
        #expect(!changed)

        try Data("a, longer".utf8).write(to: URL(fileURLWithPath: a))
        changed = files.update(with: FileEventBatch(paths: [other]))
        #expect(!changed)
        changed = files.update(with: FileEventBatch(paths: [a.uppercased()]))
        #expect(changed)
        changed = files.update(with: FileEventBatch(paths: [a]))
        #expect(!changed)

        // A chmod leaves the contents alone, but the file mode banner shows it.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a)
        changed = files.update(with: FileEventBatch(paths: [a]))
        #expect(changed)
        changed = files.update(with: FileEventBatch(paths: [a]))
        #expect(!changed)

        // An atomic save replaces the file: a new file number, even at the same size.
        try Data("b".utf8).write(to: URL(fileURLWithPath: b), options: .atomic)
        changed = files.update(with: FileEventBatch(mustRescan: true))
        #expect(changed)

        try FileManager.default.removeItem(atPath: b)
        changed = files.update(with: FileEventBatch(paths: [b]))
        #expect(changed)
    }

    // MARK: - Folder comparisons

    @Test("folder events skip .git and ignored paths")
    func folderEventRelevance() {
        let rules = FolderIgnoreRules(patterns: ["node_modules", "build/", "*.log", "docs/tmp"])
        let roots = [FolderWatch.Root(path: "/w/left"), FolderWatch.Root(path: "/w/right")]
        func relevant(_ paths: Set<String>) -> Bool {
            FolderWatch.isRelevant(FileEventBatch(paths: paths), roots: roots, ignoring: rules)
        }
        #expect(relevant(["/w/left/src/a.swift"]))
        #expect(relevant(["/w/right/README.md"]))
        #expect(!relevant(["/w/elsewhere/a.swift"]))
        #expect(!relevant(["/w/left"]))
        #expect(!relevant(["/w/left/.git/index"]))
        #expect(!relevant(["/w/left/web/node_modules/x/index.js"]))
        #expect(!relevant(["/w/left/build/out.o"]))
        #expect(!relevant(["/w/left/build"]))
        #expect(!relevant(["/w/right/server.log"]))
        #expect(!relevant(["/w/right/docs/tmp/x"]))
        #expect(relevant(["/w/right/docs/guide.md", "/w/right/server.log"]))
        #expect(FolderWatch.isRelevant(FileEventBatch(mustRescan: true), roots: roots, ignoring: rules))

        // What the last scan left out because git ignores it on that side doesn't rescan either;
        // the same path on the side that doesn't ignore it does.
        let ignored: Set<String> = [FilePaths.key("dist"), FilePaths.key("src/Generated.swift")]
        let gitRoots = [
            FolderWatch.Root(path: "/w/left",
                             gitIgnored: GitIgnoredPaths.parse(lsFilesOutput: "dist/\0src/Generated.swift\0")),
            FolderWatch.Root(path: "/w/right", gitIgnored: GitIgnoredPaths()),
        ]
        func relevantAfterScan(_ path: String) -> Bool {
            FolderWatch.isRelevant(FileEventBatch(paths: [path]), roots: gitRoots, ignoring: rules,
                                   ignoredPaths: ignored)
        }
        #expect(!relevantAfterScan("/w/left/dist/app.js"))
        #expect(!relevantAfterScan("/w/left/dist"))
        #expect(!relevantAfterScan("/w/left/src/Generated.swift"))
        #expect(relevantAfterScan("/w/left/src/main.swift"))
        #expect(relevantAfterScan("/w/right/dist/app.js"))
        #expect(relevantAfterScan("/w/right/src/Generated.swift"))
        #expect(relevantAfterScan("/w/left/distribution.txt"))
    }

    // MARK: - Repositories

    private let watch = RepositoryWatch(root: "/r", gitDirectory: "/r/.git", commonDirectory: "/r/.git")

    private func change(_ paths: Set<String>, in watch: RepositoryWatch? = nil) -> RepositoryDiskChange {
        (watch ?? self.watch).changes(in: FileEventBatch(paths: paths))
    }

    @Test("repository events split into refs, the index, and working files")
    func repositoryClassification() {
        #expect(change(["/r/.git/HEAD"]).refs)
        #expect(change(["/r/.git/refs/heads/main"]).refs)
        #expect(change(["/r/.git/packed-refs"]).refs)
        #expect(change(["/r/.git/MERGE_HEAD"]).refs)
        #expect(change(["/r/.git/index"]) == RepositoryDiskChange(index: true))
        #expect(change(["/r/src/a.swift"]) == RepositoryDiskChange(workingPaths: ["src/a.swift"]))
        #expect(change(["/r/Src/A.swift"]).touches("src/a.swift"))
        #expect(RepositoryWatch(root: "/r", gitDirectory: nil, commonDirectory: nil).directories == ["/r"])
        #expect(watch.directories == ["/r"])
        #expect(watch.changes(in: FileEventBatch(mustRescan: true)).refs)
    }

    @Test("git's own bookkeeping doesn't count as a change")
    func repositoryNoise() {
        for path in ["/r/.git/objects/ab/cdef", "/r/.git/logs/HEAD", "/r/.git/index.lock",
                     "/r/.git/refs/heads/main.lock", "/r/.git/FETCH_HEAD", "/r/.git/COMMIT_EDITMSG",
                     "/r/.git/modules/sub/index", "/r/.git/worktrees/other/HEAD", "/r/.git",
                     "/r/vendor/lib/.git/index", "/r", "/elsewhere/a.txt"] {
            #expect(change([path]).isEmpty, "\(path)")
        }
    }

    @Test("a change touches its own path or what's inside it")
    func repositoryTouches() {
        let result = change(["/r/sub/inner/file.c", "/r/a.txt"])
        #expect(result.touches("sub"))
        #expect(result.touches("sub/inner/file.c"))
        #expect(result.touches("A.TXT"))
        #expect(!result.touches("su"))
        #expect(!result.touches("b.txt"))
    }

    @Test("a linked worktree watches its own git directory and the shared refs")
    func linkedWorktree() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = try #require(FilePaths.realPath(directory.path))
        let main = real + "/main", worktree = real + "/wt"
        let gitDirectory = main + "/.git/worktrees/wt"
        try FileManager.default.createDirectory(atPath: gitDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        try "gitdir: \(gitDirectory)\n".write(toFile: worktree + "/.git", atomically: true, encoding: .utf8)
        try "../..\n".write(toFile: gitDirectory + "/commondir", atomically: true, encoding: .utf8)

        let watch = RepositoryWatch(root: URL(fileURLWithPath: worktree))
        #expect(watch.root == worktree)
        #expect(watch.gitDirectory == gitDirectory)
        #expect(watch.commonDirectory == main + "/.git")
        // The worktree's git directory is inside the common one, which FSEvents watches whole.
        #expect(watch.directories == [worktree, main + "/.git"])

        #expect(change([gitDirectory + "/HEAD"], in: watch).refs)
        #expect(change([gitDirectory + "/index"], in: watch) == RepositoryDiskChange(index: true))
        #expect(change([main + "/.git/refs/heads/feature"], in: watch).refs)
        #expect(change([main + "/.git/reftable/tables.list"], in: watch).refs)
        #expect(change([main + "/.git/reftable/tables.list.lock"], in: watch).isEmpty)
        // The main working tree's own HEAD, index, and files aren't this worktree's.
        #expect(change([main + "/.git/HEAD", main + "/.git/index", main + "/src/a.c"], in: watch).isEmpty)
        #expect(change([worktree + "/.git"], in: watch).isEmpty)
        #expect(change([worktree + "/src/a.c"], in: watch) == RepositoryDiskChange(workingPaths: ["src/a.c"]))
    }

    @Test("an ordinary repository's git directory is its .git folder")
    func ordinaryRepository() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = try #require(FilePaths.realPath(directory.path))
        try FileManager.default.createDirectory(atPath: real + "/.git", withIntermediateDirectories: true)
        let watch = RepositoryWatch(root: directory)
        #expect(watch.root == real)
        #expect(watch.gitDirectory == real + "/.git")
        #expect(watch.commonDirectory == real + "/.git")
        #expect(watch.directories == [real])
    }

    // MARK: - FSEvents

    @Test("FSEvents reports a write in a watched folder", .timeLimit(.minutes(1)))
    func liveEvents() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = try #require(FilePaths.realPath(directory.path))
        let file = real + "/watched.txt"
        let batches = DirectoryWatcher.batches(watching: [real], latency: 0.05,
                                               quiet: .milliseconds(50), maxDelay: .seconds(1))
        // The stream may take a moment to start: keep writing until an event arrives.
        let writer = Task.detached {
            for round in 0..<200 {
                if Task.isCancelled { return }
                try? Data("round \(round)\n".utf8).write(to: URL(fileURLWithPath: file))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { writer.cancel() }
        var sawFile = false
        for await batch in batches {
            if batch.mustRescan || batch.paths.contains(where: { FilePaths.key($0) == FilePaths.key(file) }) {
                sawFile = true
                break
            }
        }
        #expect(sawFile)
    }
}
