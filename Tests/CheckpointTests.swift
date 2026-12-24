import Foundation
import Testing
@testable import Differentialis

@Suite("Checkpoints")
struct CheckpointTests {
    private final class Fixture {
        let git: TemporaryGitRepository
        let store: CheckpointStore
        var repo: GitRepository { git.repository }

        init(limits: ((inout CheckpointStore) -> Void)? = nil) throws {
            git = try TemporaryGitRepository()
            var store = CheckpointStore(root: FileManager.default.temporaryDirectory
                .appendingPathComponent("DifferentialisCheckpoints-\(UUID().uuidString)", isDirectory: true))
            limits?(&store)
            self.store = store
        }

        deinit { try? FileManager.default.removeItem(at: store.root) }

        func path(_ name: String) -> String { git.directory.appendingPathComponent(name).path }
        func delete(_ name: String) throws { try FileManager.default.removeItem(atPath: path(name)) }

        /// What changed since the stored checkpoint, as "status path" (or "status old > new").
        func changes() throws -> [String] {
            try files().map { file in
                "\(file.status.letter) \(file.oldPath.map { "\($0) > " } ?? "")\(file.path)"
            }
        }

        func files() throws -> [GitChangedFile] {
            try store.changes(since: #require(store.checkpoint(for: repo)), in: repo)
        }

        func texts(_ path: String) throws -> [String] {
            let file = try #require(try files().first { $0.path == path })
            let comparison = repo.makeComparison(file: file, a: .ref("HEAD"), aLabel: "", b: .workingCopy, bLabel: "")
            return [try comparison.a.loadText(), try comparison.b.loadText()]
        }
    }

    @Test("only what changed after the checkpoint is listed, against what was there then")
    func sinceCheckpoint() throws {
        let f = try Fixture()
        for name in ["clean.txt", "later.txt", "edited.txt", "deleted.txt", "staged.txt"] {
            try f.git.write("base\n", to: name)
        }
        try f.git.commitAll("base")
        try f.git.write("before\n", to: "edited.txt")
        try f.git.write("before\n", to: "staged.txt")
        try f.git.git(["add", "staged.txt"])
        try f.git.write("before\n", to: "untracked.txt")
        try f.git.write("kept\n", to: "untouched untracked.txt")
        try f.delete("deleted.txt")
        _ = try f.store.set(for: f.repo)
        #expect(try f.changes().isEmpty)

        try f.git.write("after\n", to: "edited.txt")
        try f.git.write("after\n", to: "later.txt")
        try f.git.write("after\n", to: "untracked.txt")
        try f.git.write("new\n", to: "né w.txt")
        try f.git.write("back\n", to: "deleted.txt")
        #expect(Set(try f.changes()) == ["M edited.txt", "M later.txt", "M untracked.txt", "A né w.txt", "A deleted.txt"])
        #expect(try f.texts("edited.txt") == ["before\n", "after\n"])
        #expect(try f.texts("later.txt") == ["base\n", "after\n"])
        #expect(try f.texts("untracked.txt") == ["before\n", "after\n"])
        #expect(try f.texts("né w.txt") == ["", "new\n"])

        try f.delete("untracked.txt")
        try f.delete("clean.txt")
        #expect(try f.changes().contains("D untracked.txt"))
        #expect(try f.changes().contains("D clean.txt"))
        #expect(try f.texts("untracked.txt") == ["before\n", ""])

        // Put back as it was, whatever its dates.
        try f.git.write("before\n", to: "edited.txt")
        #expect(try !f.changes().contains("M edited.txt"))
    }

    @Test("staging, committing, and unstaging change nothing by themselves")
    func gitStateIsIrrelevant() throws {
        let f = try Fixture()
        try f.git.write("base\n", to: "a.txt")
        try f.git.write("base\n", to: "b.txt")
        try f.git.commitAll("base")
        try f.git.write("before\n", to: "a.txt")
        try f.git.write("new\n", to: "new.txt")
        _ = try f.store.set(for: f.repo)
        try f.git.git(["add", "-A"])
        #expect(try f.changes().isEmpty)
        try f.git.commitAll("commit it all")
        #expect(try f.changes().isEmpty)
        try f.git.git(["rm", "--quiet", "--cached", "b.txt"])
        #expect(try f.changes().isEmpty)
        // A checkout that changes files does count.
        try f.git.git(["reset", "--quiet", "--hard", "HEAD~1"])
        #expect(try f.changes() == ["M a.txt", "D new.txt"])
    }

    @Test("a file created since the checkpoint has a history to show once it's committed")
    func historyOfNewFile() throws {
        let f = try Fixture()
        try f.git.write("base\n", to: "old.txt")
        try f.git.commitAll("base")
        try f.git.write("draft\n", to: "saved.txt")
        _ = try f.store.set(for: f.repo)
        func historyTargets() throws -> [String: FileHistoryTarget] {
            try f.files().reduce(into: [:]) { targets, file in
                targets[file.path] = f.repo.fileHistoryTarget(for: file, a: .ref("HEAD"), aLabel: "HEAD",
                                                              b: .workingCopy, bLabel: "Working Copy")
            }
        }

        try f.git.write("new\n", to: "new.txt")
        #expect(try f.files().map(\.path) == ["new.txt"])
        #expect(try historyTargets().isEmpty)
        _ = try f.repo.run(["add", "new.txt"])
        #expect(try historyTargets().isEmpty)

        _ = try f.repo.run(["commit", "-m", "add new"])
        try f.git.write("newer\n", to: "newer.txt")
        #expect(try f.files().map(\.path) == ["new.txt", "newer.txt"])
        let targets = try historyTargets()
        #expect(targets == ["new.txt": FileHistoryTarget(path: "new.txt", start: "HEAD", startLabel: "HEAD",
                                                         workingPath: "new.txt")])
        let start = try #require(try f.repo.historyStart("HEAD"))
        #expect(try f.repo.fileHistoryPage(path: "new.txt", from: start, limit: 10).revisions.count == 1)
    }

    @Test("a file moved unedited is one renamed row; moved and edited, two")
    func renames() throws {
        let f = try Fixture()
        try f.git.write("committed\n", to: "a.txt")
        try f.git.write("another\n", to: "c.txt")
        try f.git.commitAll("base")
        try f.git.write("untracked\n", to: "u.txt")
        _ = try f.store.set(for: f.repo)
        try f.git.git(["mv", "a.txt", "b.txt"])
        try FileManager.default.moveItem(atPath: f.path("u.txt"), toPath: f.path("v.txt"))
        try f.delete("c.txt")
        try f.git.write("another, edited\n", to: "d.txt")
        #expect(try f.changes() == ["R a.txt > b.txt", "D c.txt", "A d.txt", "R u.txt > v.txt"])
        #expect(try f.texts("v.txt") == ["untracked\n", "untracked\n"])
    }

    @Test("links are kept as links, and ignored files left out")
    func linksAndIgnored() throws {
        let f = try Fixture()
        let fm = FileManager.default
        try f.git.write("*.log\n", to: ".gitignore")
        try f.git.write("file\n", to: "tofile.txt")
        try f.git.commitAll("base")
        try fm.createSymbolicLink(atPath: f.path("link"), withDestinationPath: "nowhere")
        try f.git.write("ignored\n", to: "x.log")
        let checkpoint = try f.store.set(for: f.repo)
        #expect(Set(checkpoint.files.keys) == ["link"])
        try f.git.write("ignored again\n", to: "x.log")
        #expect(try f.changes().isEmpty)
        try f.delete("link")
        try fm.createSymbolicLink(atPath: f.path("link"), withDestinationPath: "elsewhere")
        try f.delete("tofile.txt")
        try fm.createSymbolicLink(atPath: f.path("tofile.txt"), withDestinationPath: "link")
        #expect(try f.changes() == ["M link", "T tofile.txt"])
        #expect(try f.texts("link") == ["nowhere", "elsewhere"])
        #expect(try f.files().allSatisfy(\.isLinkOrSubmodule))
    }

    @Test("the repository isn't written to")
    func repositoryUntouched() throws {
        let f = try Fixture()
        try f.git.write("base\n", to: "a.txt")
        try f.git.commitAll("base")
        try f.git.write("before\n", to: "a.txt")
        try f.git.write("untracked\n", to: "b.txt")
        func state() throws -> [String] {
            let gitFolder = f.git.directory.appendingPathComponent(".git")
            return try FileManager.default.subpathsOfDirectory(atPath: gitFolder.path).sorted().map { path in
                "\(path) \(FileFingerprint(of: gitFolder.appendingPathComponent(path)))"
            }
        }
        let before = try state()
        _ = try f.store.set(for: f.repo)
        try f.git.write("after\n", to: "a.txt")
        #expect(try f.changes() == ["M a.txt"])
        #expect(try state() == before)
    }

    @Test("a new checkpoint replaces the last one, and Remove leaves nothing")
    func replaceAndRemove() throws {
        let f = try Fixture()
        try f.git.write("one\n", to: "a.txt")
        // Before the first commit.
        _ = try f.store.set(for: f.repo)
        try f.git.write("two\n", to: "a.txt")
        #expect(try f.changes() == ["M a.txt"])
        let second = try f.store.set(for: f.repo)
        #expect(try f.changes().isEmpty)
        #expect(f.store.checkpoint(for: f.repo) == second)
        let folder = try #require(try FileManager.default.contentsOfDirectory(atPath: f.store.root.path).first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.store.root.appendingPathComponent(folder).path).count == 2)
        try f.store.remove(for: f.repo)
        #expect(f.store.checkpoint(for: f.repo) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.store.root.path).isEmpty)
    }

    @Test("files past the size limits are skipped, named, and never listed")
    func sizeLimits() throws {
        let f = try Fixture { $0.fileLimit = 10; $0.checkpointLimit = 12 }
        try f.git.write("12345678901", to: "big.txt")
        try f.git.write("12345678", to: "medium.txt")
        try f.git.write("123456", to: "small.txt")
        let checkpoint = try f.store.set(for: f.repo)
        #expect(checkpoint.skipped == ["big.txt", "medium.txt"])
        #expect(checkpoint.bytes == 6)
        for name in ["big.txt", "medium.txt", "small.txt"] { try f.git.write("x", to: name) }
        #expect(try f.changes() == ["M small.txt"])
    }

    @Test("the oldest repositories' checkpoints go when the cache is full")
    func pruning() throws {
        let first = try Fixture(), second = try Fixture(), third = try Fixture()
        var store = first.store
        store.totalLimit = 8
        for (index, f) in [first, second, third].enumerated() {
            try f.git.write("1234", to: "a.txt")
            _ = try store.set(for: f.repo, date: Date(timeIntervalSince1970: Double(index)))
        }
        #expect(store.checkpoint(for: first.repo) == nil)
        #expect(store.checkpoint(for: second.repo) != nil)
        #expect(store.checkpoint(for: third.repo) != nil)
    }

    @Test("a checkpoint whose commit is gone says so")
    func missingBase() throws {
        let f = try Fixture()
        try f.git.write("a\n", to: "a.txt")
        try f.git.commitAll("base")
        var checkpoint = try f.store.set(for: f.repo)
        checkpoint.base = String(repeating: "1", count: 40)
        #expect(throws: GitError.self) { try f.store.changes(since: checkpoint, in: f.repo) }
    }

    @Test("rows count lines against the checkpoint")
    func lineStats() throws {
        let f = try Fixture()
        try f.git.write("1\n2\n3\n", to: "a.txt")
        try f.git.write("a\n", to: "clean.txt")
        try f.git.commitAll("base")
        try f.git.write("1\n2\n3\n4\n", to: "a.txt")
        _ = try f.store.set(for: f.repo)
        try f.git.write("1\n3\n4\n5\n6", to: "a.txt")
        try f.git.write("x\n", to: "new.txt")
        try f.git.write("b\n", to: "clean.txt")
        let checkpoint = try #require(f.store.checkpoint(for: f.repo))
        let stats = f.store.lineStats(for: try f.files(), since: checkpoint, in: f.repo)
        #expect(stats["a.txt"] == GitLineStat(added: 2, deleted: 1))
        #expect(stats["new.txt"] == GitLineStat(added: 1, deleted: 0))
        #expect(stats["clean.txt"] == GitLineStat(added: 1, deleted: 1))
    }

    @Test("files outside a sparse checkout aren't deleted")
    func sparseCheckout() throws {
        let f = try Fixture()
        try f.git.write("1\n", to: "in/a.txt")
        try f.git.write("1\n", to: "out/b.txt")
        try f.git.commitAll("one")
        try f.git.write("2\n", to: "out/b.txt")
        try f.git.commitAll("two")
        try f.git.git(["branch", "next"])
        try f.git.git(["reset", "-q", "--hard", "HEAD~1"])
        try f.git.git(["sparse-checkout", "set", "in"])
        _ = try f.store.set(for: f.repo)
        try f.git.git(["merge", "-q", "--ff-only", "next"])
        #expect(try f.changes().isEmpty)
        try f.delete("in/a.txt")
        #expect(try f.changes() == ["D in/a.txt"])
    }

    @Test("a submodule is listed for a new commit or its removal, not for being uninitialized")
    func submodules() throws {
        let library = try TemporaryGitRepository(), f = try Fixture()
        try library.write("1", to: "file.txt")
        try library.commitAll("one")
        try f.git.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library.directory.path, "lib"])
        try f.git.commitAll("base")
        _ = try f.store.set(for: f.repo)
        let identity = ["-c", "user.name=T", "-c", "user.email=t@example.com"]
        try f.git.git(["-C", f.path("lib")] + identity + ["commit", "-q", "--allow-empty", "-m", "next"])
        #expect(try f.changes() == ["M lib"])
        let next = try f.git.git(["-C", f.path("lib"), "rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)

        try f.git.git(["submodule", "--quiet", "deinit", "-f", "lib"])
        _ = try f.store.set(for: f.repo)
        try f.git.git(["update-index", "--cacheinfo", "160000,\(next),lib"])
        #expect(try f.changes().isEmpty)
        try f.delete("lib")
        #expect(try f.changes() == ["D lib"])
    }

    @Test("a file that is no longer ignored is new only if it was written since")
    func unignored() throws {
        let f = try Fixture()
        try f.git.write("*.log\nbuild/\n", to: ".gitignore")
        try f.git.commitAll("base")
        try f.git.write("x", to: "old.log")
        try f.git.write("x", to: "rewritten.log")
        try f.git.write("x", to: "build/out.o")
        for name in ["old.log", "build/out.o"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                                  ofItemAtPath: f.path(name))
        }
        _ = try f.store.set(for: f.repo)
        try f.git.write("", to: ".gitignore")
        try f.git.write("y", to: "rewritten.log")
        #expect(try f.changes() == ["M .gitignore", "A rewritten.log"])
    }

    @Test("files moved into a folder that held only ignored ones are listed")
    func folderOfIgnoredFiles() throws {
        let f = try Fixture()
        try f.git.write(".DS_Store\n", to: ".gitignore")
        try f.git.write("a\n", to: "src/a.txt")
        try f.git.commitAll("base")
        try f.git.write("x", to: "assets/.DS_Store")
        for name in ["src/a.txt", "assets/.DS_Store"] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                                  ofItemAtPath: f.path(name))
        }
        _ = try f.store.set(for: f.repo)
        try FileManager.default.moveItem(atPath: f.path("src/a.txt"), toPath: f.path("assets/a.txt"))
        #expect(try f.changes() == ["R src/a.txt > assets/a.txt"])
    }

    @Test("a folder replaced by a link to where it moved")
    func folderBecomesLink() throws {
        let f = try Fixture()
        try f.git.write("x\n", to: "d/f.txt")
        try f.git.commitAll("base")
        _ = try f.store.set(for: f.repo)
        try FileManager.default.moveItem(atPath: f.path("d"), toPath: f.path("d2"))
        try FileManager.default.createSymbolicLink(atPath: f.path("d"), withDestinationPath: "d2")
        #expect(try f.changes() == ["A d", "R d/f.txt > d2/f.txt"])
    }

    @Test("checkpoints set at once leave a complete one")
    func overlapping() async throws {
        let f = try Fixture()
        for index in 0..<40 { try f.git.write("before", to: "\(index).txt") }
        let repo = f.repo, store = f.store
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { #expect((try? store.set(for: repo)) != nil) } }
        }
        try f.git.write("after", to: "7.txt")
        #expect(try f.texts("7.txt") == ["before", "after"])
    }

    @Test("copies are private, and a quit halfway leaves nothing for good")
    func cacheFolder() throws {
        let f = try Fixture()
        try f.git.write("secret", to: ".env")
        let orphan = f.store.root.appendingPathComponent("orphan/copies", isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        _ = try f.store.set(for: f.repo)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        for path in try FileManager.default.subpathsOfDirectory(atPath: f.store.root.path) where !path.hasSuffix(".json") {
            let attributes = try FileManager.default.attributesOfItem(atPath: f.store.root.path + "/" + path)
            let mode = try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
            #expect(mode & 0o077 == 0, "\(path)")
        }
    }

    @Test("reading many snapshots keeps no pipes open")
    func openFiles() throws {
        let f = try Fixture()
        try f.git.write("a", to: "a.txt")
        try f.git.commitAll("base")
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        let before = open()
        for _ in 0..<100 { _ = try f.repo.blobData(ref: "HEAD", path: "a.txt") }
        // Other tests run git meanwhile; a leak here would be two for every read.
        #expect(open() < before + 100)
    }

    @Test("a patch from a checkpoint applies, keeping the file executable")
    func patch() throws {
        let f = try Fixture()
        try f.git.write("base\n", to: "run.sh")
        try f.git.commitAll("base")
        try f.git.write("before\n", to: "run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path("run.sh"))
        _ = try f.store.set(for: f.repo)
        try f.git.write("after\n", to: "run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.path("run.sh"))
        let file = try #require(try f.files().first)
        let sides = f.repo.makeComparison(file: file, a: .ref("HEAD"), aLabel: "", b: .workingCopy, bLabel: "")
        let patch = try ComparisonPatch.make(a: sides.a, b: sides.b)
        #expect(patch.hasPrefix("diff --git a/run.sh b/run.sh\nold mode 100755\nnew mode 100644\n"))
        #expect(patch.contains("-before\n+after\n"))
    }

    @Test("a checkpoint side is read-only bytes under the file's own name")
    func source() throws {
        let f = try Fixture()
        try f.git.write("before\n", to: "a.swift")
        _ = try f.store.set(for: f.repo)
        try f.git.write("after\n", to: "a.swift")
        let file = try #require(try f.files().first)
        let comparison = f.repo.makeComparison(file: file, a: .ref("HEAD"), aLabel: "", b: .workingCopy, bLabel: "")
        #expect(comparison.a.displayName == "a.swift — Checkpoint")
        #expect(comparison.a.subtitle == "Checkpoint · a.swift")
        #expect(comparison.a.diskPath == nil)
        #expect(comparison.a.syntaxLanguage != nil)
        #expect(try ComparisonPatch.make(a: comparison.a, b: comparison.b).contains("--- a/a.swift"))
        try f.store.remove(for: f.repo)
        #expect(throws: GitError.self) { try comparison.a.loadData() }
    }
}
