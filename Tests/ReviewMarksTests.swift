import Foundation
import Testing
@testable import Differentialis

@Suite("Reviewed marks and file order")
@MainActor
struct ReviewMarksTests {
    /// Stands in for the Repository view: loads a scope's rows with their snapshot.
    @MainActor
    private final class Rows {
        let repo: GitRepository
        let marks: ReviewMarks
        let list = ReviewList()
        var scope = WorkingScope.all
        var files: [GitChangedFile] = []

        init(_ repo: GitRepository, marks: ReviewMarks) {
            self.repo = repo
            self.marks = marks
        }

        func load() throws {
            files = try repo.workingChanges(scope: scope)
            list.adopt(ReviewSnapshot.take(files.compactMap(repo.reviewItem), reader: repo,
                                           marked: marks.markedPaths(in: repo.reviewScope), reusing: list.snapshot))
        }

        func item(_ path: String) throws -> ReviewItem {
            let file = try #require(files.first { $0.path == path })
            return try #require(repo.reviewItem(for: file))
        }

        func isReviewed(_ path: String) throws -> Bool {
            list.isReviewed(try item(path), scope: repo.reviewScope, marks: marks)
        }

        func mark(_ path: String, _ reviewed: Bool = true) async throws -> Bool {
            await list.setReviewed(reviewed, try item(path), reader: repo, marks: marks) == .done
        }
    }

    @Test("a mark clears when the file changes again and returns with the same content")
    func contentKeyed() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.write("one\n", to: "b.txt")
        try fixture.commitAll("base")
        try fixture.write("two\n", to: "a.txt")
        try fixture.write("two\n", to: "b.txt")
        try fixture.write("new\n", to: "untracked.txt")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        #expect(try !rows.isReviewed("a.txt"))
        #expect(try await rows.mark("a.txt"))
        #expect(try await rows.mark("untracked.txt"))
        #expect(try rows.isReviewed("a.txt"))
        #expect(try rows.isReviewed("untracked.txt"))
        #expect(try !rows.isReviewed("b.txt"))

        try fixture.write("three\n", to: "a.txt")
        try rows.load()
        #expect(try !rows.isReviewed("a.txt"))
        #expect(try rows.isReviewed("untracked.txt"))

        // Rewritten with the reviewed bytes: a new file on disk, the same content.
        try fixture.write("two\n", to: "a.txt")
        try rows.load()
        #expect(try rows.isReviewed("a.txt"))

        #expect(try await rows.mark("a.txt", false))
        #expect(try !rows.isReviewed("a.txt"))
        #expect(try rows.isReviewed("untracked.txt"))
    }

    @Test("a mark holds across staging and committing, in every list that shows the change")
    func survivesStaging() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.commitAll("base")
        try fixture.write("two\n", to: "a.txt")
        try fixture.write("new\n", to: "new.txt")
        let marks = ReviewMarks()
        let rows = Rows(fixture.repository, marks: marks)
        try rows.load()
        #expect(try await rows.mark("a.txt"))
        #expect(try await rows.mark("new.txt"))

        try fixture.git(["add", "-A"])
        for scope in [WorkingScope.all, .staged] {
            rows.scope = scope
            try rows.load()
            #expect(try rows.isReviewed("a.txt"))
            #expect(try rows.isReviewed("new.txt"))
        }
        try fixture.commitAll("change")
        let commit = try #require(try fixture.repository.commits(limit: 1).first)
        let files = try fixture.repository.changeset(forCommit: commit).files
        #expect(files.count == 2)
        for file in files {
            let item = try #require(fixture.repository.reviewItem(for: file))
            #expect(item.diskPaths.isEmpty)
            #expect(ReviewList().isReviewed(item, scope: fixture.repository.reviewScope, marks: marks))
            #expect(!ReviewList().isReviewed(item, scope: "/elsewhere", marks: marks))
        }
    }

    @Test("a file that changed since the list loaded isn't marked")
    func unseenContent() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.commitAll("base")
        try fixture.write("two\n", to: "a.txt")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        try fixture.write("not seen yet\n", to: "a.txt")
        #expect(try await !rows.mark("a.txt"))
        #expect(rows.marks.changes.isEmpty)
        try rows.load()
        #expect(try await rows.mark("a.txt"))
        #expect(try rows.isReviewed("a.txt"))
    }

    @Test("a file that can't be read says so rather than asking for a refresh")
    func unreadable() async throws {
        struct FailingReader: ReviewContentReader {
            var reviewScope = "scope"
            func reviewEntries(atPaths paths: [String]) -> [String: GitEntry] { [:] }
        }
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        let item = ReviewItem(path: "a.txt", before: .absent,
                              after: .disk(path: fixture.directory.appendingPathComponent("a.txt").path))
        let list = ReviewList(), marks = ReviewMarks()
        list.adopt(ReviewSnapshot.take([item], reader: FailingReader(), marked: []))
        #expect(await list.setReviewed(true, item, reader: FailingReader(), marks: marks) == .unreadable)
        #expect(marks.changes.isEmpty)
    }

    @Test("rechecking one row clears its mark without reloading the list")
    func recheck() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.write("one\n", to: "run.sh")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        #expect(try await rows.mark("a.txt"))
        #expect(try await rows.mark("run.sh"))
        try fixture.write("changed\n", to: "a.txt")
        // The mode is part of the change, and doesn't touch the modification date.
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: fixture.directory.appendingPathComponent("run.sh").path)
        await rows.list.recheck([try rows.item("a.txt")], reader: rows.repo, marks: rows.marks)
        #expect(try !rows.isReviewed("a.txt"))
        #expect(try rows.isReviewed("run.sh"))
        // What was just opened can be marked at once.
        #expect(try await rows.mark("a.txt"))
        await rows.list.recheck([try rows.item("run.sh")], reader: rows.repo, marks: rows.marks)
        #expect(try !rows.isReviewed("run.sh"))
    }

    @Test("a mark is for one comparison: staging more than was compared clears it")
    func partlyStaged() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.commitAll("base")
        try fixture.write("two\n", to: "a.txt")
        try fixture.git(["add", "a.txt"])
        try fixture.write("three\n", to: "a.txt")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        // Reviewed Index → Working Copy; staged, the row shows HEAD → Index, which nobody has read.
        #expect(try await rows.mark("a.txt"))
        try fixture.git(["add", "a.txt"])
        try rows.load()
        #expect(try !rows.isReviewed("a.txt"))
    }

    @Test("a list is computed again only when its input changes")
    func lastResult() {
        let last = LastResult<[Int], Int>()
        var runs = 0
        func sum(_ input: [Int]) -> Int { last(input) { runs += 1; return $0.reduce(0, +) } }
        #expect(sum([1, 2]) == 3)
        #expect(sum([1, 2]) == 3)
        #expect(runs == 1)
        #expect(sum([4]) == 4)
        #expect(runs == 2)
    }

    @Test("marks cover deletions, renames, links, and staged files edited again")
    func otherChanges() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("gone\n", to: "gone.txt")
        try fixture.write("a file long enough to be found as a rename\n", to: "old name.txt")
        try fixture.write("one\n", to: "both.txt")
        try fixture.commitAll("base")
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("gone.txt"))
        try fixture.git(["mv", "old name.txt", "né w.txt"])
        try fixture.write("two\n", to: "both.txt")
        try fixture.git(["add", "both.txt"])
        try fixture.write("three\n", to: "both.txt")
        let link = fixture.directory.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "nowhere")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        #expect(rows.files.count == 4)
        for file in rows.files { #expect(try await rows.mark(file.path)) }
        try rows.load()
        for file in rows.files { #expect(try rows.isReviewed(file.path)) }

        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "elsewhere")
        // The index side changes too: what the row is compared with isn't what was reviewed.
        try fixture.write("other\n", to: "both.txt")
        try fixture.git(["add", "both.txt"])
        try fixture.write("three\n", to: "both.txt")
        try rows.load()
        #expect(try !rows.isReviewed("link"))
        #expect(try !rows.isReviewed("both.txt"))
        #expect(try rows.isReviewed("gone.txt"))
    }

    @Test("reading a marked file writes nothing to the repository and skips unmarked ones")
    func readsOnlyMarked() async throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "a.txt")
        try fixture.commitAll("base")
        try fixture.write("a new version\n", to: "a.txt")
        try fixture.write("untracked\n", to: "b.txt")
        let rows = Rows(fixture.repository, marks: ReviewMarks())
        try rows.load()
        #expect(rows.list.snapshot.files.values.allSatisfy { $0.entry == nil })
        #expect(try await rows.mark("a.txt"))
        try rows.load()
        #expect(rows.list.snapshot.files.values.filter { $0.entry != nil }.count == 1)
        let object = try #require(rows.list.snapshot.files.values.compactMap(\.entry).first?.object)
        #expect(throws: (any Error).self) { try fixture.repository.run(["cat-file", "-e", object]) }
    }

    @Test("a submodule that moved to another commit since the list loaded isn't marked")
    @MainActor func submoduleMovedOn() async throws {
        let library = try TemporaryGitRepository(), fixture = try TemporaryGitRepository()
        try library.write("1", to: "file.txt")
        try library.commitAll("one")
        try fixture.git(["-c", "protocol.file.allow=always", "submodule", "add", library.repository.url.path, "lib"])
        try fixture.commitAll("base")
        let repo = fixture.repository, marks = ReviewMarks(), list = ReviewList()
        let submodule = repo.url.appendingPathComponent("lib").path
        func commit() throws {
            try fixture.git(["-C", submodule, "-c", "user.name=T", "-c", "user.email=t@example.com",
                             "commit", "--allow-empty", "-m", "next"])
        }
        func load() throws -> ReviewItem {
            let files = try repo.workingChanges(scope: .all)
            let item = try #require(files.first { $0.path == "lib" }.flatMap(repo.reviewItem))
            list.adopt(ReviewSnapshot.take([item], reader: repo, marked: [], reusing: list.snapshot))
            return item
        }
        try commit()
        let item = try load()
        try commit()
        #expect(await list.setReviewed(true, item, reader: repo, marks: marks) == .changedOnDisk)
        let reloaded = try load()
        #expect(await list.setReviewed(true, reloaded, reader: repo, marks: marks) == .done)
        #expect(list.isReviewed(reloaded, scope: repo.reviewScope, marks: marks))
    }

    @Test("a file added without its content is read from disk even when git hashed it")
    func intentToAdd() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("old\n", to: "old.txt")
        try fixture.commitAll("base")
        try fixture.write("new\n", to: "new.txt")
        try fixture.git(["add", "-N", "new.txt"])
        try FileManager.default.removeItem(at: fixture.repository.url.appendingPathComponent("old.txt"))
        let repo = fixture.repository
        let file = try #require(try repo.workingChanges(scope: .unstaged).first { $0.path == "new.txt" })
        #expect(repo.reviewItem(for: file)?.diskPaths.count == 1)
    }

    @Test("Next Unreviewed File goes down the list, wraps, and skips the current file")
    func nextUnreviewed() {
        let rows = ["a", "b", "c", "d"]
        func next(_ current: String?, _ reviewed: Set<String>) -> String? {
            ReviewOrder.nextUnreviewed(after: current, in: rows, isReviewed: reviewed.contains)
        }
        #expect(next("a", []) == "b")
        #expect(next("a", ["b", "c"]) == "d")
        #expect(next("d", ["a"]) == "b")
        #expect(next("c", ["a", "b", "d"]) == nil)
        #expect(next(nil, ["a"]) == "b")
        #expect(next("filtered out", []) == "a")
        #expect(ReviewOrder.nextUnreviewed(after: "a", in: [], isReviewed: { _ in false }) == nil)
    }

    @Test("Largest Change and Tests First keep git's order for ties")
    func sorting() {
        func file(_ path: String, _ added: Int?, _ deleted: Int?) -> GitChangedFile {
            GitChangedFile(path: path, status: .modified, lineStat: GitLineStat(added: added, deleted: deleted))
        }
        let files = [file("a.swift", 1, 1), file("b.png", nil, nil), file("c.swift", 0, 9),
                     file("d.swift", 2, 0), GitChangedFile(path: "e.swift", status: .conflicted),
                     file("Tests/FTests.swift", 0, 0)]
        #expect(GitFileSort.name.apply(to: files) == files)
        #expect(GitFileSort.largest.apply(to: files).map(\.path)
                == ["c.swift", "a.swift", "d.swift", "Tests/FTests.swift", "b.png", "e.swift"])
        #expect(GitFileSort.testsFirst.apply(to: files).map(\.path)
                == ["Tests/FTests.swift", "a.swift", "b.png", "c.swift", "d.swift", "e.swift"])
    }

    @Test("test files are recognized by name or folder", arguments: [
        "Tests/DiffTests.swift", "AppUITests/Launch.swift", "src/__tests__/a.js", "src/a.test.tsx",
        "src/a.spec.ts", "pkg/parse_test.go", "test_parse.py", "conftest.py", "spec/user_spec.rb",
        "src/UserServiceTest.java", "src/test.js", "test/fixtures/data.json",
    ])
    func testFiles(path: String) {
        #expect(TestFile.isTest(path))
    }

    @Test("production files with similar names aren't tests", arguments: [
        "src/latest.swift", "src/Contest.swift", "src/attestation.go", "testing.md", "Sources/App.swift",
        "src/spectrum.ts", "latest_news.py", "Makefile", ".testrc",
    ])
    func notTestFiles(path: String) {
        #expect(!TestFile.isTest(path))
    }

    @Test("working rows get the line counts of the layer they show")
    func workingLineStats() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("1\n2\n3\n", to: "staged.txt")
        try fixture.write("1\n2\n3\n", to: "both.txt")
        try fixture.commitAll("base")
        try fixture.write("1\n", to: "staged.txt")
        try fixture.write("1\n2\n3\n4\n", to: "both.txt")
        try fixture.git(["add", "-A"])
        try fixture.write("1\n2\n3\n4\n5\n6\n", to: "both.txt")
        try fixture.write("x\ny", to: "new.txt")
        try fixture.write("x\u{0}y", to: "new.bin")
        let repo = fixture.repository
        let all = try repo.workingChanges(scope: .all)
        let stats = try repo.lineStats(for: all, a: .ref("HEAD"), b: .workingCopy)
        #expect(stats["staged.txt"] == GitLineStat(added: 0, deleted: 2))
        #expect(stats["both.txt"] == GitLineStat(added: 2, deleted: 0))
        #expect(stats["new.txt"] == GitLineStat(added: 2, deleted: 0))
        #expect(stats["new.bin"]?.isBinary == true)
        let staged = try repo.lineStats(for: repo.workingChanges(scope: .staged), a: .ref("HEAD"), b: .index)
        #expect(staged["both.txt"] == GitLineStat(added: 1, deleted: 0))
        let unstaged = try repo.lineStats(for: repo.workingChanges(scope: .unstaged), a: .index, b: .workingCopy)
        #expect(unstaged["both.txt"] == GitLineStat(added: 2, deleted: 0))
        #expect(unstaged["staged.txt"] == nil)
    }
}

@Suite("Changed files by folder")
struct ChangedFolderTests {
    private func file(_ path: String) -> GitChangedFile { GitChangedFile(path: path, oldPath: nil, status: .modified) }

    @Test("Folders and their files are in path order, the top level first")
    func order() {
        let folders = ChangedFolder.grouping(["b/z.txt", "b.txt", "a/b/c.txt", "b/a.txt", "a/é.txt", "a.txt", "a-b/x.txt"].map(file))
        #expect(folders.map(\.path) == ["", "a", "a-b", "a/b", "b"])
        #expect(folders.map(\.title) == ["/", "a", "a-b", "a/b", "b"])
        #expect(folders.map { $0.files.map(\.path) } == [["a.txt", "b.txt"], ["a/é.txt"], ["a-b/x.txt"], ["a/b/c.txt"], ["b/a.txt", "b/z.txt"]])
        #expect(ChangedFolder.grouping([]).isEmpty)
        #expect(ChangedFolder.grouping(["nested/", "a/nested/"].map(file)).map(\.path) == ["", "a"])
    }

    @Test("Few folders are sections; a refresh keeps the style on screen")
    func sections() {
        func files(folders: Int) -> [GitChangedFile] { (0..<folders).flatMap { [file("\($0)/a"), file("\($0)/b")] } }
        let limit = ChangedFolder.sectionLimit
        #expect(ChangedFolder.usesSections(for: files(folders: limit)))
        #expect(!ChangedFolder.usesSections(for: files(folders: limit + 1)))
        #expect(ChangedFolder.usesSections(for: files(folders: limit + 1), keeping: true))
        #expect(!ChangedFolder.usesSections(for: files(folders: 2 * limit + 1), keeping: true))
        #expect(!ChangedFolder.usesSections(for: files(folders: 1), keeping: false))
        #expect(ChangedFolder.usesSections(for: []))
    }

    @Test("Rows hold each folder above its files, with IDs of their own")
    func rows() {
        let folders = ChangedFolder.grouping(["a/one.txt", "a/two.txt", "M", "M/x"].map(file))
        let rows = ChangedFileRow.rows(folders)
        #expect(rows.map(\.isFolder) == [true, false, true, false, true, false, false])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows.filter { !$0.isFolder }.map(\.id) == folders.flatMap(\.files).map(\.id))
    }
}
