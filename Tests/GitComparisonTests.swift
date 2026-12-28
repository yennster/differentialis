import Foundation
import Testing
@testable import Differentialis

@Suite("Git comparison layers")
struct GitComparisonTests {
    @Test("all seven porcelain unmerged codes are conflicts")
    func allUnmergedCodes() throws {
        let fixture = try TemporaryGitRepository()
        let codes = ["DD", "AU", "UD", "UA", "DU", "AA", "UU"]
        let output = codes.enumerated().map { pair in
            "\(pair.element) conflict-\(pair.offset).txt\u{0}"
        }.joined()

        let files = fixture.repository.parsePorcelain(output)

        #expect(files.count == codes.count)
        #expect(files.allSatisfy { $0.status == .conflicted })
        #expect(Set(files.map(\.path)).count == codes.count)
    }

    #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
    @Test("telling that a git snapshot is already loaded doesn't run git")
    func loadedSnapshotIsCurrent() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("committed\n", to: "file.txt")
        try fixture.commitAll("base")
        let sources: [ComparisonSource] = [
            .gitBlob(repo: fixture.directory, ref: "HEAD", path: "file.txt", label: "HEAD"),
            .gitIndex(repo: fixture.directory, path: "file.txt"),
        ]
        let earlier = try sources.map { try FileEditStore.load($0) }
        // Without its repository, any git run fails.
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent(".git"))
        for (source, side) in zip(sources, earlier) {
            #expect(side.text == "committed\n")
            #expect(FileEditStore.isCurrent(side, for: source))
            #expect(throws: (any Error).self) { try FileEditStore.load(source) }
        }
    }
    #endif

    @Test("a file system monitor the repository or its submodule names never runs, and can't hide a change")
    func fileSystemMonitor() throws {
        let library = try TemporaryGitRepository()
        try library.write("one\n", to: "lib.txt")
        try library.commitAll("library")
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "file.txt")
        try fixture.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library.directory.path, "lib"])
        try fixture.commitAll("base")

        let ran = fixture.directory.appendingPathComponent(".git/monitor-ran")
        let monitor = fixture.directory.appendingPathComponent(".git/monitor.sh")
        try Data("#!/bin/sh\ntouch '\(ran.path)'\nprintf 'token\\0'\n".utf8).write(to: monitor)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: monitor.path)
        let monitored = ["-c", "core.fsmonitor=\(monitor.path)"]
        for (folder, file) in [(fixture.directory, "file.txt"), (fixture.directory.appendingPathComponent("lib"), "lib.txt")] {
            let repository = GitRepository(url: folder)
            try repository.run(["config", "core.fsmonitor", monitor.path])
            try repository.run(monitored + ["update-index", "--fsmonitor"])
            try repository.run(monitored + ["update-index", "--fsmonitor-valid", file])
        }
        try fixture.write("two\n", to: "file.txt")
        try fixture.write("two\n", to: "lib/lib.txt")
        // It does run, and hides both edits, once the monitor is turned back on.
        #expect(try fixture.git(monitored + ["status", "--porcelain"]).isEmpty)
        #expect(FileManager.default.fileExists(atPath: ran.path))
        try FileManager.default.removeItem(at: ran)

        let repository = fixture.repository
        #expect(GitRepository.repositoryStatus(fixture.directory) == .repository)
        #expect(Set(try repository.workingChanges(scope: .all).map(\.path)) == ["file.txt", "lib"])
        #expect(try repository.workingChanges(scope: .staged).isEmpty)
        _ = repository.workingEntries(paths: ["file.txt", "lib"])
        #expect(try GitRepository.submoduleWorkingData(at: fixture.directory.appendingPathComponent("lib"))
            .range(of: Data("-dirty".utf8)) != nil)
        let commit = try #require(try repository.commits(limit: 1).first)
        _ = try repository.changeset(forCommit: commit)
        #expect(!FileManager.default.fileExists(atPath: ran.path))
    }

    enum HookPlace: CaseIterable { case standardFolder, configuredFolder, configuration }

    @Test("a repository's hooks never run", arguments: HookPlace.allCases)
    func hooks(place: HookPlace) throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "file.txt")
        try fixture.commitAll("base")
        let folder = fixture.directory.appendingPathComponent(place == .standardFolder ? ".git/hooks" : ".git/own-hooks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ran = fixture.directory.appendingPathComponent(".git/hook-ran")
        let hook = folder.appendingPathComponent("post-index-change")
        try Data("#!/bin/sh\ntouch '\(ran.path)'\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        switch place {
        case .standardFolder: break
        case .configuredFolder: try fixture.git(["config", "core.hooksPath", folder.path])
        case .configuration:
            try fixture.git(["config", "hook.own.command", hook.path])
            try fixture.git(["config", "hook.own.event", "post-index-change"])
        }
        // A new date on an unchanged file makes git refresh the index, which runs the hook.
        func touchFile(year: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: year * 31_557_600)],
                                                  ofItemAtPath: fixture.directory.appendingPathComponent("file.txt").path)
        }
        try touchFile(year: 40)
        if place != .configuration {  // Only git 2.54 and later run these at all.
            try fixture.git(["-c", "core.hooksPath=\(folder.path)", "update-index", "--refresh"])
            #expect(FileManager.default.fileExists(atPath: ran.path))
            try FileManager.default.removeItem(at: ran)
        }

        try touchFile(year: 41)
        #expect(try fixture.repository.workingChanges(scope: .all).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ran.path))
    }

    @Test("staged and unstaged comparisons load their actual snapshots")
    func indexAndWorkingTreeSnapshots() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.git(["tag", "--no-sign", "baseline"])
        try fixture.write("head\n", to: "file.txt")
        try fixture.commitAll("head")
        try fixture.write("staged\n", to: "file.txt")
        try fixture.git(["add", "--", "file.txt"])
        try fixture.write("working\n", to: "file.txt")

        let staged = try fixture.repository.customChangeset(
            a: .reference("baseline"), b: .workingCopy(.staged))
        #expect(staged.a == .ref("baseline"))
        #expect(staged.b == .index)
        #expect(staged.bLabel == "Index")
        let stagedFile = try #require(staged.files.first)
        let stagedComparison = fixture.repository.makeComparison(
            file: stagedFile,
            a: staged.a, aLabel: staged.aLabel,
            b: staged.b, bLabel: staged.bLabel)
        #expect(try stagedComparison.a.loadText() == "base\n")
        #expect(try stagedComparison.b.loadText() == "staged\n")
        #expect(stagedComparison.b.displayName == "file.txt — Index")
        #expect(stagedComparison.b.subtitle == "Index · file.txt")
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        #expect(FilePropertiesBuilder.properties(for: stagedComparison.b)["Size"]?.contains("7 bytes") == true)
        #endif

        let unstaged = try fixture.repository.customChangeset(
            a: .reference("baseline"), b: .workingCopy(.unstaged))
        #expect(unstaged.a == .index)
        #expect(unstaged.b == .workingCopy)
        #expect(unstaged.aLabel == "Index")
        let unstagedFile = try #require(unstaged.files.first)
        let unstagedComparison = fixture.repository.makeComparison(
            file: unstagedFile,
            a: unstaged.a, aLabel: unstaged.aLabel,
            b: unstaged.b, bLabel: unstaged.bLabel)
        #expect(try unstagedComparison.a.loadText() == "staged\n")
        #expect(try unstagedComparison.b.loadText() == "working\n")

        let all = try fixture.repository.customChangeset(
            a: .reference("baseline"), b: .workingCopy(.all))
        let allFile = try #require(all.files.first { $0.path == "file.txt" })
        let allComparison = fixture.repository.makeComparison(
            file: allFile,
            a: all.a, aLabel: all.aLabel,
            b: all.b, bLabel: all.bLabel)
        // This path changed in both layers, so All Changes exposes the exact layer boundary.
        #expect(try allComparison.a.loadText() == "staged\n")
        #expect(try allComparison.b.loadText() == "working\n")
        #expect(allComparison.a.displayName == "file.txt — Index")
    }

    @Test("all changes preserve staged bytes when the worktree reverts to HEAD")
    func stagedThenReverted() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "tracked.txt")
        try fixture.commitAll("base")
        try fixture.write("staged\n", to: "tracked.txt")
        try fixture.git(["add", "--", "tracked.txt"])
        try fixture.write("base\n", to: "tracked.txt")
        try fixture.write("new\n", to: "untracked.txt")

        #expect(try fixture.repository.workingChanges(scope: .staged).contains {
            $0.path == "tracked.txt"
        })
        #expect(try fixture.repository.workingChanges(scope: .unstaged).contains {
            $0.path == "tracked.txt"
        })

        let all = try fixture.repository.workingChanges(scope: .all)
        let tracked = try #require(all.first { $0.path == "tracked.txt" })
        #expect(all.contains { $0.path == "untracked.txt" && $0.status == .untracked })
        #expect(all.filter { $0.path == "tracked.txt" }.count == 1)
        let comparison = fixture.repository.makeComparison(
            file: tracked, a: .ref("HEAD"), aLabel: "HEAD",
            b: .workingCopy, bLabel: "Working Copy")
        #expect(try comparison.a.loadText() == "staged\n")
        #expect(try comparison.b.loadText() == "base\n")
        #expect(comparison.a.displayName == "tracked.txt — Index")

        let customAll = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all))
        #expect(customAll.files.contains { $0.path == "tracked.txt" })
        #expect(customAll.files.contains {
            $0.path == "untracked.txt" && $0.status == .untracked
        })
    }

    @Test("all changes coalesce a staged deletion and restored worktree file")
    func stagedDeletionRestored() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "tracked.txt")
        try fixture.commitAll("base")
        try fixture.git(["rm", "--cached", "--quiet", "--", "tracked.txt"])

        let all = try fixture.repository.workingChanges(scope: .all)
        let rows = all.filter { $0.path == "tracked.txt" }
        let file = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(file.status == .untracked)

        let comparison = fixture.repository.makeComparison(
            file: file, a: .ref("HEAD"), aLabel: "HEAD",
            b: .workingCopy, bLabel: "Working Copy")
        #expect(try comparison.a.loadData().isEmpty)
        #expect(try comparison.b.loadText() == "base\n")
        #expect(comparison.a.displayName == "tracked.txt — Index (absent)")
    }

    @Test("unborn HEAD compares the empty tree to index and working tree")
    func unbornHead() throws {
        let fixture = try TemporaryGitRepository()
        #expect(try fixture.repository.commits().isEmpty)
        try fixture.write("index bytes\n", to: "tracked.txt")
        try fixture.git(["add", "--", "tracked.txt"])
        try fixture.write("working bytes\n", to: "tracked.txt")
        try fixture.write("untracked bytes\n", to: "untracked.txt")

        let staged = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.staged))
        let stagedFile = try #require(staged.files.first { $0.path == "tracked.txt" })
        #expect(stagedFile.status == .added)
        let stagedComparison = fixture.repository.makeComparison(
            file: stagedFile,
            a: staged.a, aLabel: staged.aLabel,
            b: staged.b, bLabel: staged.bLabel)
        #expect(try stagedComparison.a.loadData().isEmpty)
        #expect(try stagedComparison.b.loadText() == "index bytes\n")

        let unstaged = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.unstaged))
        let unstagedFile = try #require(unstaged.files.first { $0.path == "tracked.txt" })
        let unstagedComparison = fixture.repository.makeComparison(
            file: unstagedFile,
            a: unstaged.a, aLabel: unstaged.aLabel,
            b: unstaged.b, bLabel: unstaged.bLabel)
        #expect(try unstagedComparison.a.loadText() == "index bytes\n")
        #expect(try unstagedComparison.b.loadText() == "working bytes\n")
        // Custom Comparison's Unstaged lists untracked files too, like the Repository view's.
        let untrackedFile = try #require(unstaged.files.first { $0.path == "untracked.txt" })
        let untrackedComparison = fixture.repository.makeComparison(
            file: untrackedFile,
            a: unstaged.a, aLabel: unstaged.aLabel,
            b: unstaged.b, bLabel: unstaged.bLabel)
        #expect(untrackedComparison.a.isAbsent)
        #expect(try untrackedComparison.b.loadText() == "untracked bytes\n")

        let all = try fixture.repository.workingChanges(scope: .all)
        #expect(all.contains { $0.path == "tracked.txt" && $0.status == .modified })
        #expect(all.contains { $0.path == "untracked.txt" && $0.status == .untracked })

        let customAll = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all))
        let allFile = try #require(customAll.files.first { $0.path == "tracked.txt" })
        let allComparison = fixture.repository.makeComparison(
            file: allFile,
            a: customAll.a, aLabel: customAll.aLabel,
            b: customAll.b, bLabel: customAll.bLabel)
        #expect(try allComparison.a.loadText() == "index bytes\n")
        #expect(try allComparison.b.loadText() == "working bytes\n")
    }

    @Test("conflicts are one conflicted row in every working scope")
    func conflictNormalization() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "conflict.txt")
        try fixture.commitAll("base")
        let primaryBranch = try fixture.git(["branch", "--show-current"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["branch", "other"])

        try fixture.write("primary\n", to: "conflict.txt")
        try fixture.commitAll("primary edit")
        try fixture.git(["checkout", "--quiet", "other"])
        try fixture.write("other\n", to: "conflict.txt")
        try fixture.commitAll("other edit")

        do {
            try fixture.git(["merge", "--no-edit", primaryBranch])
            Issue.record("Expected the merge to produce a conflict")
        } catch {
            // A non-zero merge exit is the expected way Git reports an unresolved conflict.
        }

        for scope in WorkingScope.allCases {
            let files = try fixture.repository.workingChanges(scope: scope)
            let conflicts = files.filter { $0.path == "conflict.txt" }
            #expect(conflicts.count == 1, "scope: \(scope)")
            #expect(conflicts.first?.status == .conflicted, "scope: \(scope)")
            let file = try #require(conflicts.first)
            let comparison = fixture.repository.makeComparison(
                file: file, a: .ref("HEAD"), aLabel: "HEAD",
                b: .workingCopy, bLabel: "Working Copy")
            #expect(try comparison.a.loadText() == "other\n", "scope: \(scope)")
            #expect(try comparison.b.loadText() == "primary\n", "scope: \(scope)")
            #expect(comparison.a.displayName == "conflict.txt — Ours")
            #expect(comparison.b.displayName == "conflict.txt — Theirs")
            #expect(file.layer == .conflict, "scope: \(scope)")

            // Open in 3-Way Merge: stage 1 is Base, 2 Ours (left), 3 Theirs (right), saving to the file.
            let merge = try #require(fixture.repository.conflictMerge(for: file), "scope: \(scope)")
            #expect(merge.mode == .merge)
            let base = try #require(merge.base)
            #expect(base == .gitBlob(repo: fixture.directory, ref: ":1", path: "conflict.txt", label: "Base"))
            #expect(merge.a == .gitBlob(repo: fixture.directory, ref: ":2", path: "conflict.txt", label: "Ours"))
            #expect(merge.b == .gitBlob(repo: fixture.directory, ref: ":3", path: "conflict.txt", label: "Theirs"))
            #expect(try base.loadText() == "base\n", "scope: \(scope)")
            #expect(try merge.a.loadText() == "other\n", "scope: \(scope)")
            #expect(try merge.b.loadText() == "primary\n", "scope: \(scope)")
            #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
            let session = try #require(merge.mergeSession)
            #expect(session.output?.path == fixture.directory.appendingPathComponent("conflict.txt").path)
            #expect(session.savesToOutput)
            #endif
        }
    }

    @Test("All lists conflicts beside staged, unstaged, and untracked rows, once each")
    func conflictsAmongOtherChanges() throws {
        let fixture = try TemporaryGitRepository()
        for path in ["both.txt", "conflict.txt", "deleted-by-us.txt", "staged.txt", "unstaged.txt"] {
            try fixture.write("base \(path)\n", to: path)
        }
        try fixture.commitAll("base")
        let primaryBranch = try fixture.git(["branch", "--show-current"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["branch", "other"])
        try fixture.write("primary\n", to: "conflict.txt")
        try fixture.write("primary\n", to: "deleted-by-us.txt")
        try fixture.commitAll("primary edit")
        try fixture.git(["checkout", "--quiet", "other"])
        try fixture.write("other\n", to: "conflict.txt")
        try fixture.git(["rm", "--quiet", "--", "deleted-by-us.txt"])
        try fixture.commitAll("other edit")
        #expect(throws: (any Error).self) { try fixture.git(["merge", "--no-edit", primaryBranch]) }

        try fixture.write("staged\n", to: "staged.txt")
        try fixture.write("staged\n", to: "both.txt")
        try fixture.git(["add", "--", "staged.txt", "both.txt"])
        try fixture.write("working\n", to: "both.txt")
        try fixture.write("working\n", to: "unstaged.txt")
        try fixture.write("new\n", to: "untracked.txt")

        func rows(_ files: [GitChangedFile]) -> [String] {
            files.map { "\($0.path) \($0.status) \($0.layer.map { "\($0)" } ?? "none")" }.sorted()
        }
        let conflicts = ["conflict.txt conflicted conflict", "deleted-by-us.txt conflicted conflict"]
        let all = try fixture.repository.workingChanges(scope: .all)
        var expected: [String] = conflicts
        expected.append("both.txt modified stagedAndUnstaged")
        expected.append("staged.txt modified staged")
        expected.append("unstaged.txt modified unstaged")
        expected.append("untracked.txt untracked unstaged")
        #expect(rows(all) == expected.sorted())
        let deleted = try #require(all.first { $0.path == "deleted-by-us.txt" }?.comparison)
        #expect(deleted.a == nil)
        #expect(deleted.b == .indexStage(3))
        #expect(deleted.base == .indexStage(1))

        let staged = try fixture.repository.workingChanges(scope: .staged)
        expected = conflicts
        expected.append("both.txt modified staged")
        expected.append("staged.txt modified staged")
        #expect(rows(staged) == expected.sorted())
        let unstaged = try fixture.repository.workingChanges(scope: .unstaged)
        expected = conflicts
        expected.append("both.txt modified unstaged")
        expected.append("unstaged.txt modified unstaged")
        expected.append("untracked.txt untracked unstaged")
        #expect(rows(unstaged) == expected.sorted())
    }

    @Test("only text conflicts open in 3-way merge")
    func conflictMergeAvailability() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "plain.txt")
        try fixture.commitAll("base")
        try fixture.write("changed\n", to: "plain.txt")

        let modified = try #require(try fixture.repository.workingChanges(scope: .all).first)
        #expect(modified.status == .modified)
        #expect(fixture.repository.conflictMerge(for: modified) == nil)

        let image = GitChangedFile(
            path: "icon.png", oldPath: nil, status: .conflicted,
            comparison: GitFileComparison(a: .indexStage(2), aPath: "icon.png", aLabel: "Ours",
                                          b: .indexStage(3), bPath: "icon.png", bLabel: "Theirs",
                                          base: .indexStage(1)),
            layer: .conflict)
        #if canImport(AppKit)  // Image types come from UTType, which Linux lacks.
        #expect(fixture.repository.conflictMerge(for: image) == nil)
        #endif

        // A binary file with an unrecognised name: the working file's bytes give it away.
        try Data([0, 159, 146, 150, 0, 1]).write(to: fixture.directory.appendingPathComponent("data.custom"))
        let binary = GitChangedFile(
            path: "data.custom", oldPath: nil, status: .conflicted,
            comparison: GitFileComparison(a: .indexStage(2), aPath: "data.custom", aLabel: "Ours",
                                          b: .indexStage(3), bPath: "data.custom", bLabel: "Theirs",
                                          base: .indexStage(1)),
            layer: .conflict)
        #expect(fixture.repository.conflictMerge(for: binary) == nil)
        try fixture.write("text after all\n", to: "data.custom")
        #expect(fixture.repository.conflictMerge(for: binary) != nil)

        // Delete/delete leaves only stage 1: nothing to merge.
        let bothDeleted = GitChangedFile(
            path: "gone.txt", oldPath: nil, status: .conflicted,
            comparison: GitFileComparison(a: nil, aPath: "gone.txt", aLabel: "Ours",
                                          b: nil, bPath: "gone.txt", bLabel: "Theirs",
                                          base: .indexStage(1)),
            layer: .conflict)
        #expect(fixture.repository.conflictMerge(for: bothDeleted) == nil)
    }

    @Test("working rows record which layer they come from")
    func workingLayers() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "staged.txt")
        try fixture.write("base\n", to: "unstaged.txt")
        try fixture.write("base\n", to: "both.txt")
        try fixture.commitAll("base")
        try fixture.write("staged\n", to: "staged.txt")
        try fixture.write("staged\n", to: "both.txt")
        try fixture.git(["add", "--", "staged.txt", "both.txt"])
        try fixture.write("working\n", to: "both.txt")
        try fixture.write("working\n", to: "unstaged.txt")
        try fixture.write("new\n", to: "untracked.txt")

        let all = try fixture.repository.workingChanges(scope: .all)
        func layer(_ path: String) -> GitWorkingLayer? { all.first { $0.path == path }?.layer }
        #expect(layer("staged.txt") == .staged)
        #expect(layer("unstaged.txt") == .unstaged)
        #expect(layer("both.txt") == .stagedAndUnstaged)
        #expect(layer("untracked.txt") == .unstaged)
        #expect(all.first { $0.path == "staged.txt" }?.comparison?.endpointsLabel == "HEAD → Index")
        #expect(all.first { $0.path == "both.txt" }?.comparison?.endpointsLabel == "Index → Working Copy")

        let staged = try fixture.repository.workingChanges(scope: .staged)
        #expect(Set(staged.map(\.path)) == ["staged.txt", "both.txt"])
        #expect(staged.allSatisfy { $0.layer == .staged })
        // Unstaged lists untracked files too, as All's "Unstaged" pill promises.
        let unstaged = try fixture.repository.workingChanges(scope: .unstaged)
        #expect(Set(unstaged.map(\.path)) == ["unstaged.txt", "both.txt", "untracked.txt"])
        #expect(unstaged.allSatisfy { $0.layer == .unstaged })
        let untracked = try #require(unstaged.first { $0.path == "untracked.txt" })
        let untrackedComparison = fixture.repository.makeComparison(
            file: untracked, a: .index, aLabel: "Index", b: .workingCopy, bLabel: "Working Copy")
        #expect(untrackedComparison.a.isAbsent)
        #expect(try untrackedComparison.b.loadText() == "new\n")
    }

    @Test("commit changesets carry line counts, including renames, binaries and the root commit")
    func commitLineStats() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\ntwo\nthree\nfour\nfive\nsix\n", to: "old/name.txt")
        try fixture.write("a\nb\n", to: "edited.txt")
        try Data([0, 1, 2, 3]).write(to: fixture.directory.appendingPathComponent("blob.bin"))
        try fixture.commitAll("root")
        try fixture.git(["mv", "old/name.txt", "new name.txt"])
        try fixture.write("one\ntwo\nthree\nfour\nfive\nsix\nseven\n", to: "new name.txt")
        try fixture.write("a\nB\nc\n", to: "edited.txt")
        try Data([4, 0, 5]).write(to: fixture.directory.appendingPathComponent("blob.bin"))
        try fixture.commitAll("second")

        let commits = try fixture.repository.commits(limit: 10)
        let second = try fixture.repository.changeset(forCommit: commits[0])
        let secondFiles = fixture.repository.attachingLineStats(
            try fixture.repository.lineStats(forCommit: commits[0]), to: second.files)
        let byPath = Dictionary(uniqueKeysWithValues: secondFiles.map { ($0.path, $0) })
        let renamed = try #require(byPath["new name.txt"])
        #expect(renamed.status == .renamed)
        #expect(renamed.oldPath == "old/name.txt")
        #expect(renamed.lineStat == GitLineStat(added: 1, deleted: 0))
        #expect(byPath["edited.txt"]?.lineStat == GitLineStat(added: 2, deleted: 1))
        #expect(byPath["blob.bin"]?.lineStat?.isBinary == true)

        let rootStats = try fixture.repository.lineStats(forCommit: commits[1])
        #expect(rootStats["edited.txt"] == GitLineStat(added: 2, deleted: 0))
        #expect(rootStats["old/name.txt"] == GitLineStat(added: 6, deleted: 0))
    }

    @Test("numstat parsing handles renames and binary files")
    func numstatParsing() throws {
        let fixture = try TemporaryGitRepository()
        let output = "3\t1\tsrc/a.swift\u{0}-\t-\timage.png\u{0}0\t2\t\u{0}old\tname.txt\u{0}new name.txt\u{0}"
        let stats = fixture.repository.parseNumstat(output)
        #expect(stats["src/a.swift"] == GitLineStat(added: 3, deleted: 1))
        #expect(stats["image.png"]?.isBinary == true)
        #expect(stats["new name.txt"] == GitLineStat(added: 0, deleted: 2))
        #expect(stats["old\tname.txt"] == nil)
        #expect(stats.count == 3)
    }

    @Test("Copy Message reads the whole commit message")
    func fullCommitMessage() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("x\n", to: "file.txt")
        try fixture.git(["add", "--all"])
        try fixture.git(["commit", "--quiet", "--message", "Subject line", "--message", "Body paragraph."])
        let commit = try #require(try fixture.repository.commits(limit: 1).first)
        #expect(commit.summary == "Subject line")
        #expect(try fixture.repository.fullMessage(of: commit.id) == "Subject line\n\nBody paragraph.")
    }

    @Test("%D decorations parse into branch, remote, tag, and HEAD labels")
    func decorationParsing() {
        let checkedOut = GitRepository.parseDecorations(
            "HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD, tag: refs/tags/v1.0")
        #expect(checkedOut == [
            GitCommitLabel(name: "main", fullName: "refs/heads/main", kind: .branch, isHead: true),
            GitCommitLabel(name: "origin/main", fullName: "refs/remotes/origin/main", kind: .remoteBranch),
            GitCommitLabel(name: "v1.0", fullName: "refs/tags/v1.0", kind: .tag),
        ])

        // A detached HEAD is its own label; slashes stay in names; a remote branch merely named
        // HEAD deeper in a path is kept; the stash and other refs are left out.
        let detached = GitRepository.parseDecorations(
            "HEAD, refs/heads/feature/x, refs/remotes/origin/feature/HEAD, refs/stash, tag: refs/tags/release/2.0")
        #expect(detached == [
            GitCommitLabel(name: "HEAD", fullName: "HEAD", kind: .head),
            GitCommitLabel(name: "feature/x", fullName: "refs/heads/feature/x", kind: .branch),
            GitCommitLabel(name: "origin/feature/HEAD", fullName: "refs/remotes/origin/feature/HEAD", kind: .remoteBranch),
            GitCommitLabel(name: "release/2.0", fullName: "refs/tags/release/2.0", kind: .tag),
        ])

        #expect(GitRepository.parseDecorations("").isEmpty)
        #expect(detached.sortedForDisplay.map(\.name) == ["HEAD", "feature/x", "release/2.0", "origin/feature/HEAD"])
        let remoteFirst = GitRepository.parseDecorations("tag: refs/tags/v2, refs/remotes/origin/main, HEAD -> refs/heads/main")
        #expect(remoteFirst.sortedForDisplay.map(\.name) == ["main", "v2", "origin/main"])
    }

    @Test("log records parse labels, both dates, and a subject holding separators")
    func logParsing() throws {
        let records = [
            "aaaa\u{1f}aa\u{1f}Ann\u{1f}2024-01-02T03:04:05Z\u{1f}2024-02-02T03:04:05Z\u{1f}pppp qqqq\u{1f}"
                + "HEAD -> refs/heads/main, tag: refs/tags/v1\u{1f}Merge: a, b \u{1f} c\u{1e}",
            "\nbbbb\u{1f}bb\u{1f}Bo\u{1f}2024-01-01T00:00:00Z\u{1f}2024-01-01T00:00:00Z\u{1f}\u{1f}\u{1f}Root\u{1e}\n",
        ]
        let commits = GitRepository.parseLog(records.joined())
        #expect(commits.count == 2)
        let merge = try #require(commits.first)
        #expect(merge.id == "aaaa")
        #expect(merge.parents == ["pppp", "qqqq"])
        #expect(merge.summary == "Merge: a, b \u{1f} c")
        #expect(merge.labels.map(\.name) == ["main", "v1"])
        #expect(merge.labels.first?.isHead == true)
        #expect(merge.committerDate == ISO8601DateFormatter().date(from: "2024-02-02T03:04:05Z"))
        let root = try #require(commits.last)
        #expect(root.parents.isEmpty)
        #expect(root.labels.isEmpty)
        #expect(root.summary == "Root")
    }

    @Test("history lists branch and tag labels and reads the selected commit's body")
    func historyLabelsAndBody() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "file.txt")
        try fixture.git(["add", "--all"])
        try fixture.git(["commit", "--quiet", "--date", "2020-01-02T03:04:05Z",
                         "--message", "First", "--message", "Why it changed.\n\n    indented code  \nMore detail."])
        try fixture.git(["tag", "--no-sign", "v1.0"])
        try fixture.git(["branch", "side"])
        try fixture.write("two\n", to: "file.txt")
        try fixture.commitAll("Second")
        let branch = try fixture.git(["branch", "--show-current"]).trimmingCharacters(in: .whitespacesAndNewlines)

        let commits = try fixture.repository.commits(limit: 10)
        #expect(commits.count == 2)
        #expect(commits[0].labels == [GitCommitLabel(name: branch, fullName: "refs/heads/\(branch)", kind: .branch, isHead: true)])
        #expect(Set(commits[1].labels.map(\.fullName)) == ["refs/heads/side", "refs/tags/v1.0"])
        // --date sets the author date only; the commit date is now.
        #expect(commits[1].date == ISO8601DateFormatter().date(from: "2020-01-02T03:04:05Z"))
        #expect(try #require(commits[1].committerDate) > commits[1].date.addingTimeInterval(3600))

        #expect(try fixture.repository.messageBody(of: commits[1].id) == "Why it changed.\n\n    indented code\nMore detail.")
        #expect(try fixture.repository.messageBody(of: commits[0].id) == "")

        // Detached, HEAD labels the commit on its own and the branch loses its HEAD mark.
        try fixture.git(["checkout", "--quiet", "--detach", commits[0].id])
        let detached = try #require(try fixture.repository.commits(limit: 1).first)
        #expect(detached.labels.sortedForDisplay.first == GitCommitLabel(name: "HEAD", fullName: "HEAD", kind: .head))
        #expect(detached.labels.contains(GitCommitLabel(name: branch, fullName: "refs/heads/\(branch)", kind: .branch)))
    }

    @Test("add-add conflicts load ours and theirs in every scope")
    func addAddConflictSnapshots() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("seed\n", to: "seed.txt")
        try fixture.commitAll("base")
        let primaryBranch = try fixture.git(["branch", "--show-current"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["branch", "other"])

        try fixture.write("primary addition\n", to: "added.txt")
        try fixture.commitAll("primary add")
        try fixture.git(["checkout", "--quiet", "other"])
        try fixture.write("other addition\n", to: "added.txt")
        try fixture.commitAll("other add")
        do {
            try fixture.git(["merge", "--no-edit", primaryBranch])
            Issue.record("Expected the merge to produce an add/add conflict")
        } catch {}

        for scope in WorkingScope.allCases {
            let file = try #require(try fixture.repository.workingChanges(scope: scope)
                .first { $0.path == "added.txt" && $0.status == .conflicted })
            let comparison = fixture.repository.makeComparison(
                file: file, a: .ref("HEAD"), aLabel: "HEAD",
                b: .workingCopy, bLabel: "Working Copy")
            #expect(try comparison.a.loadText() == "other addition\n", "scope: \(scope)")
            #expect(try comparison.b.loadText() == "primary addition\n", "scope: \(scope)")

            // No common ancestor: the merge's Base is an absent side, not a failed `:1:` read.
            let merge = try #require(fixture.repository.conflictMerge(for: file), "scope: \(scope)")
            let base = try #require(merge.base)
            #expect(base.isAbsent, "scope: \(scope)")
            #expect(try base.loadData().isEmpty)
            #expect(try merge.a.loadText() == "other addition\n", "scope: \(scope)")
            #expect(try merge.b.loadText() == "primary addition\n", "scope: \(scope)")
        }
    }

    @Test("delete-modify conflicts use an empty missing stage in every scope")
    func deleteModifyConflictSnapshots() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "conflict.txt")
        try fixture.commitAll("base")
        let primaryBranch = try fixture.git(["branch", "--show-current"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["branch", "other"])

        try fixture.write("primary modification\n", to: "conflict.txt")
        try fixture.commitAll("primary modify")
        try fixture.git(["checkout", "--quiet", "other"])
        try fixture.git(["rm", "--quiet", "--", "conflict.txt"])
        try fixture.git(["commit", "--quiet", "--message", "other delete"])
        do {
            try fixture.git(["merge", "--no-edit", primaryBranch])
            Issue.record("Expected the merge to produce a delete/modify conflict")
        } catch {}

        for scope in WorkingScope.allCases {
            let file = try #require(try fixture.repository.workingChanges(scope: scope)
                .first { $0.path == "conflict.txt" && $0.status == .conflicted })
            let comparison = fixture.repository.makeComparison(
                file: file, a: .ref("HEAD"), aLabel: "HEAD",
                b: .workingCopy, bLabel: "Working Copy")
            #expect(try comparison.a.loadData().isEmpty, "scope: \(scope)")
            #expect(try comparison.b.loadText() == "primary modification\n", "scope: \(scope)")
            #expect(comparison.a.displayName == "conflict.txt — Ours (absent)")
            #expect(comparison.b.displayName == "conflict.txt — Theirs")

            // A merge can only save text, and an empty file is not "deleted": not offered.
            #expect(file.comparison?.base == .indexStage(1), "scope: \(scope)")
            #expect(fixture.repository.conflictMerge(for: file) == nil, "scope: \(scope)")
        }
    }

    @Test("unborn SHA-256 repositories derive their own empty tree")
    func unbornSHA256() throws {
        let fixture = try TemporaryGitRepository(objectFormat: "sha256")
        #expect(try fixture.repository.commits().isEmpty)
        try fixture.write("staged bytes\n", to: "file.txt")
        try fixture.git(["add", "--", "file.txt"])

        let staged = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.staged))
        let file = try #require(staged.files.first { $0.path == "file.txt" })
        let comparison = fixture.repository.makeComparison(
            file: file, a: staged.a, aLabel: staged.aLabel,
            b: staged.b, bLabel: staged.bLabel)
        #expect(try comparison.a.loadData().isEmpty)
        #expect(try comparison.b.loadText() == "staged bytes\n")
    }

    @Test("option-like refs fail cleanly and never reach git as options")
    func optionLikeRefsRejected() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        let target = fixture.directory.appendingPathComponent("x")
        let injected = "--output=\(target.path)"

        let sides: [(CustomSide, CustomSide)] = [
            (.commit(injected), .reference("HEAD")),
            (.reference("HEAD"), .commit(injected)),
            (.commit(injected), .workingCopy(.staged)),
            (.commit(injected), .workingCopy(.all)),
        ]
        for (a, b) in sides {
            let error = #expect(throws: GitError.self) {
                try fixture.repository.customChangeset(a: a, b: b)
            }
            guard case .unknownRevision(let ref)? = error else {
                Issue.record("Expected unknownRevision, got \(String(describing: error))")
                continue
            }
            #expect(ref == injected)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))

        // The lower-level entry points pass revisions after --end-of-options, so even an
        // unvalidated caller makes git report a bad revision rather than write the file.
        #expect(throws: GitError.self) { try fixture.repository.changedFiles(from: injected, to: "HEAD") }
        #expect(throws: GitError.self) { try fixture.repository.changedFiles(inCommit: injected) }
        #expect(throws: GitError.self) { try fixture.repository.changedFilesFromReferenceToIndex(injected) }
        #expect(throws: GitError.self) { try fixture.repository.blobData(ref: injected, path: "file.txt") }
        #expect(fixture.repository.parentSHA(of: injected) == nil)
        #expect(!FileManager.default.fileExists(atPath: target.path))

        #expect(CustomSide.commit(injected).hasOptionLikeRef)
        #expect(!CustomSide.reference("main").hasOptionLikeRef)
        #expect(!CustomSide.workingCopy(.all).hasOptionLikeRef)
    }

    @Test("unknown refs report a clean error instead of raw git output")
    func unknownRefRejected() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")

        let error = #expect(throws: GitError.self) {
            try fixture.repository.customChangeset(a: .commit("deadbeef"), b: .reference("HEAD"))
        }
        #expect(error?.localizedDescription == "Unknown commit or reference “deadbeef”.")

        // HEAD is only exempt from the lookup as a working-copy base; ref↔ref on an unborn HEAD
        // still gets the clean error.
        let unborn = try TemporaryGitRepository()
        let unbornError = #expect(throws: GitError.self) {
            try unborn.repository.customChangeset(a: .reference("HEAD"), b: .reference("HEAD"))
        }
        #expect(unbornError?.localizedDescription == "Unknown commit or reference “HEAD”.")
        #expect(throws: GitError.self) {
            try fixture.repository.customChangeset(a: .commit(""), b: .reference("HEAD"))
        }
    }

    /// main: base → main-only; feature (from base): feature-only. Returns the base commit's SHA.
    @discardableResult
    private func divergedBranches(_ fixture: TemporaryGitRepository) throws -> String {
        try fixture.write("shared\n", to: "shared.txt")
        try fixture.commitAll("base")
        try fixture.git(["branch", "-M", "main"])
        let base = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["checkout", "--quiet", "-b", "feature"])
        try fixture.write("feature\n", to: "feature.txt")
        try fixture.write("shared on feature\n", to: "shared.txt")
        try fixture.commitAll("feature work")
        try fixture.git(["checkout", "--quiet", "main"])
        try fixture.write("main only\n", to: "main-only.txt")
        try fixture.commitAll("unrelated work on main")
        try fixture.git(["checkout", "--quiet", "feature"])
        return base
    }

    @Test("since common ancestor lists only the right side's changes, like a pull request")
    func mergeBaseExcludesBaseBranchCommits() throws {
        let fixture = try TemporaryGitRepository()
        let base = try divergedBranches(fixture)

        // Two-dot also shows main's later commit, as a deletion from main's point of view.
        let twoDot = try fixture.repository.customChangeset(
            a: .reference("main"), b: .reference("feature"))
        #expect(Set(twoDot.files.map(\.path)) == ["feature.txt", "main-only.txt", "shared.txt"])

        let threeDot = try fixture.repository.customChangeset(
            a: .reference("refs/heads/main"), b: .reference("refs/heads/feature"), sinceMergeBase: true)
        #expect(threeDot.files.map(\.path).sorted() == ["feature.txt", "shared.txt"])
        #expect(threeDot.a == .ref(base))
        #expect(threeDot.aLabel == "main (merge base \(base.prefix(7)))")
        #expect(threeDot.b == .ref("refs/heads/feature"))
        #expect(threeDot.bLabel == "feature")
        #expect(try fixture.repository.mergeBase("main", "feature") == base)

        let shared = try #require(threeDot.files.first { $0.path == "shared.txt" })
        let comparison = fixture.repository.makeComparison(
            file: shared, a: threeDot.a, aLabel: threeDot.aLabel, b: threeDot.b, bLabel: threeDot.bLabel)
        #expect(try comparison.a.loadText() == "shared\n")
        #expect(try comparison.b.loadText() == "shared on feature\n")

        // A working-copy side uses HEAD's merge base with A, then compares to the index/worktree.
        try fixture.write("worked\n", to: "worked.txt")
        try fixture.git(["add", "--", "worked.txt"])
        let staged = try fixture.repository.customChangeset(
            a: .reference("main"), b: .workingCopy(.staged), sinceMergeBase: true)
        #expect(staged.a == .ref(base))
        #expect(staged.b == .index)
        #expect(staged.files.map(\.path).sorted() == ["feature.txt", "shared.txt", "worked.txt"])
        let all = try fixture.repository.customChangeset(
            a: .reference("main"), b: .workingCopy(.all), sinceMergeBase: true)
        #expect(all.a == .ref(base))
        #expect(all.files.map(\.path).sorted() == ["feature.txt", "shared.txt", "worked.txt"])
    }

    @Test("since common ancestor accepts commits, annotated tags, and an unborn HEAD")
    func mergeBaseOtherSides() throws {
        let fixture = try TemporaryGitRepository()
        let base = try divergedBranches(fixture)
        try fixture.git(["checkout", "--quiet", "main"])
        let mainTip = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["tag", "--no-sign", "-a", "-m", "release", "release", "main"])
        try fixture.git(["checkout", "--quiet", "feature"])

        let fromCommit = try fixture.repository.customChangeset(
            a: .commit(mainTip), b: .reference("feature"), sinceMergeBase: true)
        #expect(fromCommit.a == .ref(base))
        #expect(fromCommit.aLabel == "\(mainTip.prefix(7)) (merge base \(base.prefix(7)))")
        #expect(fromCommit.files.map(\.path).sorted() == ["feature.txt", "shared.txt"])

        let fromTag = try fixture.repository.customChangeset(
            a: .reference("refs/tags/release"), b: .reference("refs/heads/feature"), sinceMergeBase: true)
        #expect(fromTag.a == .ref(base))
        #expect(fromTag.aLabel.hasPrefix("release (merge base "))
        #expect(fromTag.files.map(\.path).sorted() == ["feature.txt", "shared.txt"])

        // HEAD against the working copy is its own merge base, so an unborn HEAD still works.
        let unborn = try TemporaryGitRepository()
        try unborn.write("new\n", to: "new.txt")
        let resolved = try unborn.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all), sinceMergeBase: true)
        #expect(resolved.files.map(\.path) == ["new.txt"])
    }

    @Test("since common ancestor reports unrelated histories cleanly")
    func mergeBaseUnrelatedHistories() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "one.txt")
        try fixture.commitAll("first history")
        try fixture.git(["branch", "-M", "main"])
        try fixture.git(["checkout", "--quiet", "--orphan", "other"])
        try fixture.git(["rm", "-r", "--cached", "--quiet", "."])
        try fixture.write("two\n", to: "two.txt")
        try fixture.git(["add", "--", "two.txt"])
        try fixture.git(["commit", "--quiet", "--message", "second history"])

        let error = #expect(throws: GitError.self) {
            try fixture.repository.customChangeset(
                a: .reference("refs/heads/main"), b: .reference("refs/heads/other"), sinceMergeBase: true)
        }
        guard case .noCommonAncestor(let a, let b)? = error else {
            Issue.record("Expected noCommonAncestor, got \(String(describing: error))")
            return
        }
        #expect(a == "main")
        #expect(b == "other")
        #expect(error?.localizedDescription.hasPrefix("“main” and “other” have no common ancestor") == true)

        // The working copy (HEAD = other) has no common ancestor with main either.
        #expect(throws: GitError.self) {
            try fixture.repository.customChangeset(
                a: .reference("main"), b: .workingCopy(.all), sinceMergeBase: true)
        }
        // Without the toggle, unrelated histories still compare directly.
        let direct = try fixture.repository.customChangeset(
            a: .reference("main"), b: .reference("other"))
        #expect(Set(direct.files.map(\.path)) == ["one.txt", "two.txt"])
        // Unknown and option-like refs keep their own errors rather than "no common ancestor".
        #expect(throws: GitError.self) { try fixture.repository.mergeBase("--output=x", "main") }
        let unknown = #expect(throws: GitError.self) {
            try fixture.repository.customChangeset(
                a: .reference("missing"), b: .reference("main"), sinceMergeBase: true)
        }
        #expect(unknown?.localizedDescription == "Unknown commit or reference “missing”.")
    }

    @Test("a merge base beyond a shallow clone's history says so instead of 'unrelated'")
    func mergeBaseShallowClone() throws {
        let origin = try TemporaryGitRepository()
        try divergedBranches(origin)
        let clone = try TemporaryGitRepository()
        try clone.git(["fetch", "--quiet", "--depth", "1", "file://\(origin.directory.path)",
                       "+refs/heads/*:refs/remotes/origin/*"])

        let error = #expect(throws: GitError.self) {
            try clone.repository.customChangeset(
                a: .reference("refs/remotes/origin/main"), b: .reference("refs/remotes/origin/feature"),
                sinceMergeBase: true)
        }
        guard case .shallowHistory? = error else {
            Issue.record("Expected shallowHistory, got \(String(describing: error))")
            return
        }
    }

    @Test("unstaged changes compare index to working tree whatever Side A or the toggle say")
    func unstagedIgnoresSideA() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.write("working\n", to: "file.txt")

        for sinceMergeBase in [false, true] {
            let resolved = try fixture.repository.customChangeset(
                a: .reference("deleted-branch"), b: .workingCopy(.unstaged), sinceMergeBase: sinceMergeBase)
            #expect(resolved.a == .index)
            #expect(resolved.b == .workingCopy)
            #expect(resolved.files.map(\.path) == ["file.txt"])
        }
        #expect(CustomSide.title(a: .reference("main"), b: .workingCopy(.unstaged), sinceMergeBase: false)
                == "Index ↔ Working Copy · Unstaged")
        #expect(CustomSide.title(a: .reference("main"), b: .workingCopy(.unstaged), sinceMergeBase: true)
                == "Index ↔ Working Copy · Unstaged")
        #expect(CustomSide.title(a: .reference("refs/heads/main"), b: .reference("refs/remotes/origin/x"),
                                 sinceMergeBase: true) == "main…origin/x")
        #expect(CustomSide.title(a: .reference("refs/tags/v1"), b: .commit("0123456789abcdef0123456789abcdef01234567"),
                                 sinceMergeBase: false) == "v1 ↔ 0123456")
    }

    @Test("commit sides shorten hashes but not other revisions")
    func commitSideLabels() {
        #expect(CustomSide.commit("0123456789abcdef0123456789abcdef01234567").label == "0123456")
        #expect(CustomSide.commit("20261224").label == "20261224")
        #expect(CustomSide.commit("abc1").label == "abc1")
        #expect(CustomSide.commit("origin/main").label == "origin/main")
        #expect(CustomSide.commit("v1.2.3-beta").label == "v1.2.3-beta")
        #expect(CustomSide.commit("abcdef0~10").label == "abcdef0~10")
    }

    @Test("a repository git refuses to read keeps git's reason")
    func repositoryStatusKeepsReason() throws {
        let fixture = try TemporaryGitRepository()
        #expect(GitRepository.repositoryStatus(fixture.directory) == .repository)
        #expect(GitRepository.repositoryStatus(fixture.directory.appendingPathComponent(".git"))
                == .notARepository)
        #expect(GitRepository.repositoryStatus(fixture.directory.appendingPathComponent("missing"))
                == .notARepository)

        try fixture.write("[core\n", to: ".git/config")
        guard case .failed(let reason) = GitRepository.repositoryStatus(fixture.directory) else {
            Issue.record("a broken config file should be reported")
            return
        }
        #expect(reason.contains("config"))
        #expect(!reason.hasPrefix("fatal:"))
        #expect(!GitRepository.isRepository(fixture.directory))

        #expect(GitRepository.repositoryStatus(
            failureMessage: "fatal: not a git repository (or any of the parent directories): .git")
                == .notARepository)
        let owned = "detected dubious ownership in repository at '/Volumes/Disk/repo'"
        #expect(GitRepository.repositoryStatus(failureMessage: "fatal: \(owned)") == .failed(owned))
        let orphaned = "not a git repository: /Volumes/Disk/main/.git/worktrees/wt"
        #expect(GitRepository.repositoryStatus(failureMessage: "fatal: \(orphaned)") == .failed(orphaned))
        let denied = "cannot change to '/Users/me/Documents/repo': Operation not permitted"
        #expect(GitRepository.repositoryStatus(failureMessage: "fatal: \(denied)") == .failed(denied))
    }

    @Test("a repository folder whose name ends in a space opens")
    func rootKeepsTrailingSpace() throws {
        let fixture = try TemporaryGitRepository()
        let nested = fixture.directory.appendingPathComponent("project ", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try fixture.git(["init", "--quiet", "project "])
        #expect(try GitRepository(url: nested).root().lastPathComponent == "project ")
    }

    @Test("history reads as UTF-8 whatever git's log encoding is")
    func logOutputEncoding() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.git(["config", "i18n.logOutputEncoding", "ISO-8859-1"])
        try fixture.git(["config", "user.name", "Zoë"])
        try fixture.write("a\n", to: "file.txt")
        try fixture.commitAll("Café\n\nDéjà vu")
        let commit = try #require(try fixture.repository.commits().first)
        #expect(commit.author == "Zoë")
        #expect(commit.summary == "Café")
        #expect(try fixture.repository.messageBody(of: commit.id) == "Déjà vu")
        #expect(try fixture.repository.fullMessage(of: commit.id) == "Café\n\nDéjà vu")
        let history = try fixture.repository.fileHistoryPage(path: "file.txt", from: commit.id, limit: 5)
        #expect(history.revisions.first?.commit.summary == "Café")
    }

    @Test("conflicts whose names differ only in Unicode normalization don't crash the list")
    func conflictsWithEquivalentNames() {
        let composed = GitChangedFile(path: "caf\u{e9}.txt", oldPath: nil, status: .conflicted)
        let decomposed = GitChangedFile(path: "cafe\u{301}.txt", oldPath: nil, status: .conflicted)
        let modified = GitChangedFile(path: "caf\u{e9}.txt", oldPath: nil, status: .modified)
        let files = GitRepository.applying(conflicts: [composed, decomposed], to: [modified])
        #expect(files.map(\.status) == [.conflicted])
    }

    @Test("full ref names keep a branch and a tag with the same name apart")
    func fullRefNamesDisambiguate() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("tagged\n", to: "file.txt")
        try fixture.commitAll("tagged")
        try fixture.git(["tag", "--no-sign", "same"])
        try fixture.write("branched\n", to: "file.txt")
        try fixture.commitAll("branched")
        try fixture.git(["branch", "same"])
        try fixture.write("head\n", to: "file.txt")
        try fixture.commitAll("head")

        let refs = try fixture.repository.refs()
        #expect(refs.contains { $0.fullName == "refs/heads/same" && $0.kind == .branch })
        #expect(refs.contains { $0.fullName == "refs/tags/same" && $0.kind == .tag })

        let resolved = try fixture.repository.customChangeset(
            a: .reference("refs/tags/same"), b: .reference("refs/heads/same"))
        let file = try #require(resolved.files.first)
        let comparison = fixture.repository.makeComparison(
            file: file, a: resolved.a, aLabel: resolved.aLabel, b: resolved.b, bLabel: resolved.bLabel)
        #expect(try comparison.a.loadText() == "tagged\n")
        #expect(try comparison.b.loadText() == "branched\n")
        // Labels use git's short names, which stay distinct when a branch and a tag collide.
        #expect(resolved.aLabel == "tags/same")
        #expect(resolved.bLabel == "heads/same")
        #expect(CustomSide.title(a: .reference("refs/tags/same"), b: .reference("refs/heads/same"),
                                 sinceMergeBase: false, refs: refs) == "tags/same ↔ heads/same")

        // The popover's default "with:" ref is the checked-out branch's full name, even when a
        // tag shares its name (git's short form would be the ambiguous-looking `heads/same`).
        try fixture.git(["checkout", "--quiet", "same"])
        #expect(fixture.repository.currentBranchRef() == "refs/heads/same")
        try fixture.git(["checkout", "--quiet", "--detach"])
        #expect(fixture.repository.currentBranchRef() == nil)
        #expect(try TemporaryGitRepository().repository.currentBranchRef() == nil)  // unborn

        #expect(CustomSide.reference("").isEmptyRef)
        #expect(CustomSide.commit("  ").isEmptyRef)
        #expect(!CustomSide.workingCopy(.all).isEmptyRef)
        #expect(!CustomSide.reference("HEAD").isEmptyRef)
    }

    @Test("a branch named like a tracked file still compares")
    func branchNamedLikeFile() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "notes")
        try fixture.commitAll("base")
        try fixture.git(["branch", "notes"])
        try fixture.write("changed\n", to: "notes")
        try fixture.commitAll("changed")

        let commitRange = try fixture.repository.customChangeset(
            a: .reference("notes"), b: .reference("HEAD"))
        #expect(commitRange.files.map(\.path) == ["notes"])

        try fixture.write("working\n", to: "notes")
        try fixture.git(["add", "--", "notes"])
        let staged = try fixture.repository.customChangeset(
            a: .reference("notes"), b: .workingCopy(.staged))
        let file = try #require(staged.files.first { $0.path == "notes" })
        let comparison = fixture.repository.makeComparison(
            file: file, a: staged.a, aLabel: staged.aLabel, b: staged.b, bLabel: staged.bLabel)
        #expect(try comparison.a.loadText() == "base\n")
        #expect(try comparison.b.loadText() == "working\n")
    }

    @Test("re-resolving a Working Copy changeset picks up edits, new files, and reverts")
    func workingCopyChangesetRefresh() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("a\n", to: "a.txt")
        try fixture.write("b\n", to: "b.txt")
        try fixture.commitAll("base")
        try fixture.write("a changed\n", to: "a.txt")

        let opened = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all))
        #expect(opened.files.map(\.path) == ["a.txt"])

        try fixture.write("a\n", to: "a.txt")
        try fixture.write("b changed\n", to: "b.txt")
        try fixture.write("new\n", to: "new.txt")
        let refreshed = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all))
        #expect(Set(refreshed.files.map(\.path)) == ["b.txt", "new.txt"])

        // Staging the new file can change its row's status, and with it the row's ID. The
        // selection follows the path rather than falling back to the first row.
        let selected = try #require(refreshed.files.first { $0.path == "new.txt" })
        try fixture.git(["add", "--", "new.txt"])
        let staged = try fixture.repository.customChangeset(
            a: .reference("HEAD"), b: .workingCopy(.all))
        let stagedRow = try #require(staged.files.first { $0.path == "new.txt" })
        #expect(stagedRow.id != selected.id)
        #expect(GitChangedFile.selection(keeping: selected.id, path: selected.path, in: staged.files)
                == stagedRow.id)
    }

    @Test("a refreshed list keeps the selected row, else its path, else the first row")
    func changesetSelectionAcrossRefresh() {
        let modified = GitChangedFile(path: "src/a.swift", status: .modified)
        let untracked = GitChangedFile(path: "src/new.swift", status: .untracked)
        let added = GitChangedFile(path: "src/new.swift", status: .added)
        let other = GitChangedFile(path: "README.md", status: .modified)

        #expect(GitChangedFile.selection(keeping: modified.id, path: modified.path,
                                         in: [other, modified]) == modified.id)
        #expect(GitChangedFile.selection(keeping: untracked.id, path: untracked.path,
                                         in: [other, added]) == added.id)
        #expect(GitChangedFile.selection(keeping: modified.id, path: modified.path,
                                         in: [other, added]) == other.id)
        #expect(GitChangedFile.selection(keeping: nil, path: nil, in: [added, other]) == added.id)
        #expect(GitChangedFile.selection(keeping: modified.id, path: modified.path, in: []) == nil)
    }

    @Test("only the newest changeset refresh lands, and a close drops it")
    func latestRequestsSupersede() {
        // `finish` is mutating, which `#expect` can't call inside its expansion, so each result
        // is taken first.
        var requests = LatestRequests<String>()
        let first = requests.begin("changeset")
        let second = requests.begin("changeset")
        #expect(requests.isPending("changeset"))
        let firstLanded = requests.finish("changeset", first)
        #expect(!firstLanded)
        #expect(requests.isPending("changeset"))
        let secondLanded = requests.finish("changeset", second)
        #expect(secondLanded)
        #expect(!requests.isPending("changeset"))
        let secondLandedTwice = requests.finish("changeset", second)
        #expect(!secondLandedTwice)

        let closed = requests.begin("changeset")
        let other = requests.begin("other")
        requests.cancel("changeset")
        #expect(!requests.isPending("changeset"))
        let closedLanded = requests.finish("changeset", closed)
        #expect(!closedLanded)
        let otherLanded = requests.finish("other", other)
        #expect(otherLanded)
    }

    @Test("eol=crlf snapshots read as checked out, so HEAD vs Working Copy has no line-ending noise")
    func checkoutLineEndings() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("* text eol=crlf\n", to: ".gitattributes")
        try fixture.write("one\r\ntwo\r\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.write("one\r\nTWO\r\n", to: "file.txt")

        // Git stores the normalized LF blob; only the read path applies the CRLF conversion.
        let stored = try fixture.repository.rawBlobData(object: "HEAD:file.txt")
        #expect(String(decoding: stored, as: UTF8.self) == "one\ntwo\n")

        let head = ComparisonSource.gitBlob(repo: fixture.directory, ref: "HEAD", path: "file.txt", label: "HEAD")
        let working = ComparisonSource.workingCopy(repo: fixture.directory, path: "file.txt")
        let headText = try head.loadText()
        let workingText = try working.loadText()
        #expect(headText == "one\r\ntwo\r\n")
        #expect(textFormatDifferences(headText, workingText).isEmpty)

        let index = ComparisonSource.gitIndex(repo: fixture.directory, path: "file.txt")
        #expect(try index.loadText() == "one\r\ntwo\r\n")
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        #expect(FilePropertiesBuilder.properties(for: head)["Size"]?.contains("10 bytes") == true)
        #endif
    }

    @Test("smudge filters apply to commit, index, and conflict-stage reads")
    func smudgeFilterApplied() throws { try trustingEveryProgram {
        let fixture = try TemporaryGitRepository()
        try fixture.git(["config", "filter.upper.smudge", "tr a-z A-Z"])
        try fixture.write("*.up filter=upper\n", to: ".gitattributes")
        try fixture.write("hello\n", to: "greeting.up")
        try fixture.commitAll("base")
        let base = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)

        #expect(try fixture.repository.rawBlobData(object: "HEAD:greeting.up") == Data("hello\n".utf8))
        #expect(try fixture.repository.blobData(ref: "HEAD", path: "greeting.up") == Data("HELLO\n".utf8))
        #expect(try fixture.repository.blobData(ref: base, path: "greeting.up") == Data("HELLO\n".utf8))
        #expect(try fixture.repository.indexData(path: "greeting.up") == Data("HELLO\n".utf8))

        try fixture.git(["checkout", "--quiet", "-b", "other"])
        try fixture.write("theirs\n", to: "greeting.up")
        try fixture.commitAll("theirs")
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.write("ours\n", to: "greeting.up")
        try fixture.commitAll("ours")
        #expect(throws: GitError.self) { try fixture.git(["merge", "--quiet", "other"]) }

        #expect(try fixture.repository.blobData(ref: ":2", path: "greeting.up") == Data("OURS\n".utf8))
        #expect(try fixture.repository.blobData(ref: ":3", path: "greeting.up") == Data("THEIRS\n".utf8))
        // An unmerged path still has no single stage-0 snapshot, filtered or not.
        #expect(throws: GitError.self) { try fixture.repository.indexData(path: "greeting.up") }
    } }

    @Test("a required filter that cannot run falls back to the stored blob")
    func failingFilterFallsBack() throws { try trustingEveryProgram {
        let fixture = try TemporaryGitRepository()
        try fixture.write("*.bin filter=broken\n", to: ".gitattributes")
        try fixture.write("stored\n", to: "data.bin")
        try fixture.commitAll("base")
        try fixture.git(["config", "filter.broken.smudge", "differentialis-missing-filter-binary"])
        try fixture.git(["config", "filter.broken.required", "true"])

        #expect(throws: GitError.self) {
            try fixture.git(["cat-file", "--filters", "HEAD:data.bin"])
        }
        #expect(try fixture.repository.blobData(ref: "HEAD", path: "data.bin") == Data("stored\n".utf8))
        #expect(try fixture.repository.indexData(path: "data.bin") == Data("stored\n".utf8))

        // Falling back never turns a missing object into an empty or wrong read.
        #expect(throws: GitError.self) { try fixture.repository.blobData(ref: "HEAD", path: "missing.bin") }
        #expect(throws: GitError.self) { try fixture.repository.indexData(path: "missing.bin") }
    } }

    @Test("a non-required filter that fails passes the stored blob through")
    func optionalFilterPassesThrough() throws { try trustingEveryProgram {
        let fixture = try TemporaryGitRepository()
        try fixture.write("*.txt filter=flaky\n", to: ".gitattributes")
        try fixture.write("stored\n", to: "note.txt")
        try fixture.commitAll("base")
        try fixture.git(["config", "filter.flaky.smudge", "false"])

        #expect(try fixture.repository.blobData(ref: "HEAD", path: "note.txt") == Data("stored\n".utf8))
    } }

    @Test("a filter that outlives the timeout is stopped, and falls back to the stored blob promptly")
    func slowFilterTimesOut() throws { try trustingEveryProgram {
        let fixture = try TemporaryGitRepository()
        try fixture.write("*.txt filter=slow\n", to: ".gitattributes")
        try fixture.write("stored\n", to: "note.txt")
        try fixture.commitAll("base")
        try fixture.git(["config", "filter.slow.smudge", "sleep 9; touch .git/ran; tr a-z A-Z"])

        let start = Date()
        let data = try fixture.repository.checkoutData(object: "HEAD:note.txt", timeout: 1)
        #expect(data == Data("stored\n".utf8))
        #expect(Date().timeIntervalSince(start) < 8)
        Thread.sleep(until: start + 9.5)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent(".git/ran").path))
    } }

    @Test("an LFS pointer above the smudge limit is compared as its pointer")
    func largeLFSPointerIsNotSmudged() throws { try trustingEveryProgram {
        let fixture = try TemporaryGitRepository()
        let pointer = """
            version https://git-lfs.github.com/spec/v1
            oid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393
            size \(GitLFSPointer.smudgeLimit + 1)

            """
        // A stand-in filter name: CI machines may have git-lfs configured globally for `lfs`.
        try fixture.write("*.mov filter=fakelfs\n", to: ".gitattributes")
        try fixture.write(pointer, to: "movie.mov")
        try fixture.commitAll("base")
        // Had the read smudged, the bytes would come back uppercased.
        try fixture.git(["config", "filter.fakelfs.smudge", "tr a-z A-Z"])

        let head = ComparisonSource.gitBlob(repo: fixture.directory, ref: "HEAD", path: "movie.mov", label: "HEAD")
        #expect(try head.loadData() == Data(pointer.utf8))
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        let size = FilePropertiesBuilder.properties(for: head)["Size"]
        #expect(size?.hasSuffix("in Git LFS") == true)
        #expect(size?.contains((GitLFSPointer.smudgeLimit + 1).formatted()) == true)
        #endif
    } }

    @Test("LFS pointers parse their declared size and reject other text")
    func lfsPointerParsing() {
        let pointer = """
            version https://git-lfs.github.com/spec/v1
            oid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393
            size 12345

            """
        #expect(GitLFSPointer(data: Data(pointer.utf8))?.size == 12345)
        #expect(GitLFSPointer(data: Data("hello\n".utf8)) == nil)
        #expect(GitLFSPointer(data: Data("version https://git-lfs.github.com/spec/v1\nsize 5\n".utf8)) == nil)
        #expect(GitLFSPointer(data: Data((pointer + String(repeating: "x", count: 2_000)).utf8)) == nil)
    }

    @Test("remote HEAD symrefs are not listed as an extra ref named after the remote")
    func refsSkipRemoteHead() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.git(["branch", "-M", "main"])
        try fixture.git(["branch", "feature/HEAD"])

        let remote = fixture.directory.appendingPathComponent("remote.git", isDirectory: true)
        try fixture.git(["init", "--quiet", "--bare", remote.path])
        try fixture.git(["remote", "add", "origin", remote.path])
        try fixture.git(["push", "--quiet", "origin", "main", "feature/HEAD"])
        try fixture.git(["fetch", "--quiet", "origin"])
        try fixture.git(["remote", "set-head", "origin", "main"])
        #expect(try fixture.git(["for-each-ref", "--format=%(refname:short)",
                                 "refs/remotes/origin/HEAD"])
                .trimmingCharacters(in: .whitespacesAndNewlines) == "origin")

        let refs = try fixture.repository.refs()
        let names = refs.map(\.name)
        #expect(!names.contains("origin"))
        #expect(!refs.contains { $0.fullName == "refs/remotes/origin/HEAD" })
        #expect(names.filter { $0 == "origin/main" }.count == 1)
        #expect(refs.first { $0.name == "origin/main" }?.kind == .remoteBranch)
        // Local and remote branches whose last component is HEAD are real branches and stay listed.
        #expect(refs.first { $0.name == "feature/HEAD" }?.kind == .branch)
        // So does a real remote branch ending in /HEAD (it is not a symref).
        #expect(refs.contains {
            $0.fullName == "refs/remotes/origin/feature/HEAD" && $0.kind == .remoteBranch
        })
    }

    @Test("git runs without variables inherited from a git command that launched the app")
    func repositoryVariablesAreDropped() throws {
        let inherited = ["GIT_DIR": "/elsewhere/.git", "GIT_WORK_TREE": ".", "GIT_INDEX_FILE": "/elsewhere/index",
                         "GIT_EXTERNAL_DIFF": "tool", "GIT_CONFIG_GLOBAL": "/me/.gitconfig", "PATH": "/usr/bin"]
        #expect(GitRepository.withoutRepositoryVariables(inherited)
                == ["GIT_CONFIG_GLOBAL": "/me/.gitconfig", "PATH": "/usr/bin"])
        // Everything this git calls local to a repository.
        let local = try GitRepository(url: FileManager.default.temporaryDirectory)
            .run(["rev-parse", "--local-env-vars"]).split(separator: "\n").map(String.init)
        #expect(!local.isEmpty)
        #expect(Set(local).subtracting(GitRepository.repositoryVariables).isEmpty)
    }

    @Test("filter search paths are appended once and keep the user's PATH first")
    func filterSearchPaths() {
        #expect(GitRepository.appendingSearchPaths(["/opt/homebrew/bin", "/usr/local/bin"],
                                                   to: "/usr/local/bin:/usr/bin")
                == "/usr/local/bin:/usr/bin:/opt/homebrew/bin")
        #expect(GitRepository.appendingSearchPaths(["/opt/homebrew/bin"], to: nil)
                == "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin")
    }

    @Test("commit history ignores log.showSignature = true on signed commits")
    func signedCommitsIgnoreShowSignature() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("signed commit")

        // Craft a commit object with a gpgsig header and point gpg.program at a stub that prints
        // to stderr, reproducing what git emits when log.showSignature = true.
        let raw = try fixture.git(["cat-file", "commit", "HEAD"])
        let parts = raw.components(separatedBy: "\n\n")
        #expect(parts.count >= 2)
        let signed = parts[0]
            + "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n fake\n -----END PGP SIGNATURE-----\n\n"
            + parts.dropFirst().joined(separator: "\n\n")
        let commitFile = fixture.directory.appendingPathComponent(".git/fake-signed-commit")
        try Data(signed.utf8).write(to: commitFile)
        let sha = try fixture.git(["hash-object", "-t", "commit", "-w", commitFile.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["reset", "--hard", sha])

        let fakeGPG = fixture.directory.appendingPathComponent(".git/fake-gpg.sh")
        let script = "#!/bin/sh\necho \"gpg: Signature made Mon Jan 1 00:00:00 2026 UTC\" >&2\nexit 0\n"
        try Data(script.utf8).write(to: fakeGPG)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGPG.path)
        try fixture.git(["config", "gpg.program", fakeGPG.path])
        try fixture.git(["config", "log.showSignature", "true"])

        let commits = try fixture.repository.commits(limit: 10)
        #expect(commits.count == 1)
        #expect(commits[0].id == sha)
        #expect(commits[0].summary == "signed commit")
        // Downstream changeset lookup must work with the parsed SHA.
        let changeset = try fixture.repository.changeset(forCommit: commits[0])
        #expect(changeset.files.map(\.path) == ["file.txt"])
    }
}

extension GitComparisonTests {
    private func link(_ path: String, to destination: String, in fixture: TemporaryGitRepository) throws {
        let url = fixture.directory.appendingPathComponent(path)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: destination)
    }

    private func comparison(for path: String, in changeset: ResolvedChangeset,
                            fixture: TemporaryGitRepository) throws -> Comparison {
        let file = try #require(changeset.files.first { $0.path == path })
        #expect(file.isLinkOrSubmodule)
        return fixture.repository.makeComparison(file: file, a: changeset.a, aLabel: changeset.aLabel,
                                                 b: changeset.b, bLabel: changeset.bLabel)
    }

    /// Each change is exported from the working copy and applied to a clone of HEAD, which must then
    /// stage exactly what the original does.
    @Test("exported patches keep executable bits, links, and type changes")
    func patchesKeepFileModes() throws {
        let fixture = try TemporaryGitRepository()
        func chmod(_ path: String, _ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode],
                                                  ofItemAtPath: fixture.directory.appendingPathComponent(path).path)
        }
        for name in ["became-script", "became-link", "gone.sh", "edited.sh"] { try fixture.write("one\ntwo\n", to: name) }
        try chmod("gone.sh", 0o755)
        try chmod("edited.sh", 0o755)
        try link("link", to: "edited.sh", in: fixture)
        try fixture.git(["add", "-A"])
        try fixture.git(["commit", "-m", "base"])
        let copy = fixture.directory.appendingPathComponent(".git/copy", isDirectory: true)
        try fixture.git(["clone", "--quiet", ".", copy.path])

        try fixture.write("one\nTWO\n", to: "became-script")
        try chmod("became-script", 0o755)
        try link("became-link", to: "edited.sh", in: fixture)
        try fixture.git(["rm", "--quiet", "gone.sh"])
        try fixture.write("one\nTWO\n", to: "edited.sh")
        try chmod("edited.sh", 0o755)
        try link("link", to: "became-script", in: fixture)
        try fixture.write("#!/bin/sh\n", to: "new.sh")
        try chmod("new.sh", 0o755)
        try link("new-link", to: "new.sh", in: fixture)

        let repo = fixture.directory
        let clone = GitRepository(url: copy)
        for path in ["became-script", "became-link", "gone.sh", "edited.sh", "link", "new.sh", "new-link"] {
            let isNew = path.hasPrefix("new"), isGone = path == "gone.sh"
            let patch = try ComparisonPatch.make(
                a: isNew ? .empty(name: path) : .gitBlob(repo: repo, ref: "HEAD", path: path, label: "HEAD"),
                b: isGone ? .empty(name: path) : .workingCopy(repo: repo, path: path))
            let file = copy.appendingPathComponent(".git/change.patch")
            try Data(patch.utf8).write(to: file)
            try clone.run(["apply", "--index", file.path])
        }
        try fixture.git(["add", "-A"])
        #expect(try clone.run(["ls-files", "--stage"]) == fixture.repository.run(["ls-files", "--stage"]))
    }

    /// Between commits, the index, and the working copy, with contents that aren't UTF-8 too: with no
    /// lines in the patch, their encoding doesn't matter.
    @Test("a change of permissions alone is found, and its patch applies")
    func modeOnlyChange() throws {
        let fixture = try TemporaryGitRepository()
        let repo = fixture.directory
        func chmod(_ path: String, _ mode: Int) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode],
                                                  ofItemAtPath: repo.appendingPathComponent(path).path)
        }
        try fixture.write("one\n", to: "run.sh")
        try fixture.write("", to: "empty")
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: repo.appendingPathComponent("latin1"))
        let paths = ["run.sh", "empty", "latin1"]
        try fixture.commitAll("base")
        let copy = repo.appendingPathComponent(".git/copy", isDirectory: true)
        try fixture.git(["clone", "--quiet", ".", copy.path])
        let clone = GitRepository(url: copy)
        func head(_ path: String, _ ref: String = "HEAD") -> ComparisonSource {
            .gitBlob(repo: repo, ref: ref, path: path, label: ref)
        }

        for path in paths {
            let working = ComparisonSource.workingCopy(repo: repo, path: path)
            #expect(ComparisonPatch.modeChange(a: head(path), b: working) == nil)
            #expect(try ComparisonPatch.make(a: head(path), b: working) == "")

            try chmod(path, 0o755)
            let change = try #require(ComparisonPatch.modeChange(a: head(path), b: working))
            #expect(change.title == "File mode changed: 100644 → 100755")
            #expect(change.explanation == "A is a regular file; B is an executable file.")
            #expect(ComparisonPatch.modeChange(a: .gitIndex(repo: repo, path: path), b: working) == change)

            let patch = try ComparisonPatch.make(a: head(path), b: working)
            #expect(patch == "diff --git a/\(path) b/\(path)\nold mode 100644\nnew mode 100755\n")
            #expect(try ComparisonPatch.make(a: head(path), b: working, onlyHunkCovering: (old: 1, new: 1)) == "")
            let file = copy.appendingPathComponent(".git/change.patch")
            try Data(patch.utf8).write(to: file)
            try clone.run(["apply", "--index", file.path])
        }
        try fixture.git(["add", "-A"])
        for path in paths {   // Staged: HEAD against the index.
            #expect(ComparisonPatch.modeChange(a: head(path), b: .gitIndex(repo: repo, path: path))
                    == FileModeChange(old: "100644", new: "100755"))
        }
        try fixture.commitAll("chmod")
        #expect(try clone.run(["ls-files", "--stage"]) == fixture.repository.run(["ls-files", "--stage"]))

        for path in paths {
            #expect(ComparisonPatch.modeChange(a: head(path, "HEAD~1"), b: head(path))
                    == FileModeChange(old: "100644", new: "100755"))
            #expect(ComparisonPatch.modeChange(a: head(path), b: head(path, "HEAD~1"))
                    == FileModeChange(old: "100644", new: "100755")?.reversed)
            #expect(ComparisonPatch.modeChange(a: .empty(name: path), b: head(path)) == nil)
            #expect(ComparisonPatch.modeChange(a: head(path), b: .empty(name: path)) == nil)
        }
        // Renamed and made ordinary again, with no edits.
        try fixture.git(["mv", "run.sh", "renamed.sh"])
        try chmod("renamed.sh", 0o644)
        let renamed = ComparisonSource.workingCopy(repo: repo, path: "renamed.sh")
        #expect(ComparisonPatch.modeChange(a: head("run.sh"), b: renamed) == FileModeChange(old: "100755", new: "100644"))
        let patch = try ComparisonPatch.make(a: head("run.sh"), b: renamed)
        #expect(patch.contains("new mode 100644\nrename from run.sh\nrename to renamed.sh\n"))
        let file = copy.appendingPathComponent(".git/change.patch")
        try Data(patch.utf8).write(to: file)
        try clone.run(["apply", "--index", file.path])
        #expect(try clone.run(["ls-files", "--stage", "renamed.sh"]).hasPrefix("100644 "))
        // A plain folder where a file was isn't a submodule.
        try FileManager.default.removeItem(at: repo.appendingPathComponent("empty"))
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("empty"), withIntermediateDirectories: false)
        #expect(ComparisonPatch.modeChange(a: head("empty"), b: .workingCopy(repo: repo, path: "empty")) == nil)
        // Outside a repository there are no git modes to compare.
        #expect(ComparisonPatch.modeChange(a: .file(repo.appendingPathComponent("run.sh")),
                                           b: .file(copy.appendingPathComponent("run.sh"))) == nil)
    }

    @Test("a file replaced by a link holding the same bytes is a whole-file patch")
    func fileBecameLinkWithSameBytes() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("target", to: "file")
        try fixture.commitAll("base")
        try link("file", to: "target", in: fixture)
        let a = ComparisonSource.gitBlob(repo: fixture.directory, ref: "HEAD", path: "file", label: "HEAD")
        let b = ComparisonSource.workingCopy(repo: fixture.directory, path: "file")
        #expect(ComparisonPatch.modeChange(a: a, b: b)?.explanation == "A is a regular file; B is a symbolic link.")
        let patch = try ComparisonPatch.make(a: a, b: b)
        #expect(patch.contains("deleted file mode 100644") && patch.contains("new file mode 120000"))
        let file = fixture.directory.appendingPathComponent(".git/change.patch")
        try Data(patch.utf8).write(to: file)
        try fixture.git(["apply", "--cached", file.path])
        #expect(try fixture.git(["ls-files", "--stage", "file"]).hasPrefix("120000 "))
    }

    @Test("a working file's mode follows core.fileMode and core.symlinks")
    func workingCopyModeFollowsConfiguration() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("x\n", to: "file.txt")
        try fixture.git(["add", "-A"])
        let path = fixture.directory.appendingPathComponent("file.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        #expect(fixture.repository.workingCopyMode(path: "file.txt") == "100755")
        try fixture.git(["config", "core.fileMode", "false"])
        #expect(fixture.repository.workingCopyMode(path: "file.txt") == "100644")
        #expect(fixture.repository.workingCopyMode(path: "missing.txt") == nil)

        // A tracked link checked out as a file is still a link to git.
        try link("link", to: "file.txt", in: fixture)
        try fixture.git(["add", "-A"])
        try fixture.git(["config", "core.symlinks", "false"])
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("link"))
        try fixture.write("other.txt", to: "link")
        #expect(fixture.repository.workingCopyMode(path: "link") == "120000")
    }

    @Test("changed symlinks compare their destinations in commits and the working copy")
    func symlinksCompareDestinations() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("same\n", to: "one.txt")
        try fixture.write("same\n", to: "two.txt")
        try fixture.write("x\n", to: "dirA/file.txt")
        try fixture.write("x\n", to: "dirB/file.txt")
        try link("file-link.txt", to: "one.txt", in: fixture)
        try link("dir-link", to: "dirA", in: fixture)
        try link("broken.png", to: "missing-1.png", in: fixture)
        try fixture.commitAll("base")
        try fixture.git(["tag", "--no-sign", "base"])
        try link("file-link.txt", to: "two.txt", in: fixture)
        try link("dir-link", to: "dirB", in: fixture)
        try link("broken.png", to: "missing-2.png", in: fixture)
        try fixture.commitAll("retarget")

        let expected = ["file-link.txt": ("one.txt", "two.txt"), "dir-link": ("dirA", "dirB"),
                        "broken.png": ("missing-1.png", "missing-2.png")]
        let commits = try fixture.repository.customChangeset(a: .reference("base"), b: .reference("HEAD"))
        for (path, destinations) in expected {
            let compared = try comparison(for: path, in: commits, fixture: fixture)
            #expect(compared.mode == .text)
            #expect(try compared.a.loadText() == destinations.0)
            #expect(try compared.b.loadText() == destinations.1)
        }

        // Retarget again in the working tree; the working copy reads each link, never its target.
        try link("file-link.txt", to: "one.txt", in: fixture)
        try link("dir-link", to: "dirA", in: fixture)
        try link("broken.png", to: "missing-3.png", in: fixture)
        let working = try fixture.repository.customChangeset(a: .reference("HEAD"), b: .workingCopy(.unstaged))
        let workingExpected = ["file-link.txt": ("two.txt", "one.txt"), "dir-link": ("dirB", "dirA"),
                               "broken.png": ("missing-2.png", "missing-3.png")]
        for (path, destinations) in workingExpected {
            let compared = try comparison(for: path, in: working, fixture: fixture)
            #expect(compared.mode == .text)
            #expect(!compared.b.isDirectory)
            #expect(compared.b.kind == .text)
            #expect(try compared.a.loadText() == destinations.0)
            #expect(try compared.b.loadText() == destinations.1)
        }

        let all = try fixture.repository.customChangeset(a: .reference("base"), b: .workingCopy(.all))
        let dirLink = try comparison(for: "dir-link", in: all, fixture: fixture)
        #expect(dirLink.mode == .text)
        let workingLink = try comparison(for: "file-link.txt", in: working, fixture: fixture)
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        let properties = FilePropertiesBuilder.properties(for: workingLink.b)
        #expect(properties["Type"] == "Symbolic link")
        #expect(properties["Points To"] == "one.txt")
        let committed = FilePropertiesBuilder.properties(for: workingLink.a)
        #expect(committed["Type"] == "Symbolic link")
        #expect(committed["Points To"] == "two.txt")
        #endif
    }

    @Test("submodule updates show their recorded commits instead of failing")
    func submoduleGitlinks() throws {
        let fixture = try TemporaryGitRepository()
        let upstream = try TemporaryGitRepository()
        try upstream.write("one\n", to: "lib.txt")
        try upstream.commitAll("lib one")
        let first = try upstream.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)

        try fixture.write("app\n", to: "app.txt")
        try fixture.git(["-c", "protocol.file.allow=always", "submodule", "add", "--quiet",
                         upstream.directory.path, "vendor/lib"])
        try fixture.commitAll("add submodule")
        try fixture.git(["tag", "--no-sign", "base"])

        // Advance the submodule's checkout: an unstaged gitlink change.
        let submodule = ["-C", "vendor/lib", "-c", "user.name=Differentialis Tests",
                         "-c", "user.email=tests@example.invalid", "-c", "commit.gpgSign=false"]
        try fixture.write("two\n", to: "vendor/lib/lib.txt")
        try fixture.git(submodule + ["commit", "--quiet", "--all", "--message", "lib two"])
        let second = try fixture.git(["-C", "vendor/lib", "rev-parse", "HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let unstaged = try fixture.repository.customChangeset(a: .reference("HEAD"), b: .workingCopy(.unstaged))
        let workingComparison = try comparison(for: "vendor/lib", in: unstaged, fixture: fixture)
        #expect(workingComparison.mode == .text)
        #expect(try workingComparison.a.loadText() == "Subproject commit \(first)\n")
        #expect(try workingComparison.b.loadText() == "Subproject commit \(second)\n")
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        #expect(FilePropertiesBuilder.properties(for: workingComparison.b)["Type"] == "Git submodule")
        #endif

        // An untracked file inside the submodule doesn't make `git diff` print `-dirty`.
        try fixture.write("scratch\n", to: "vendor/lib/scratch.txt")
        #expect(try workingComparison.b.loadText() == "Subproject commit \(second)\n")
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("vendor/lib/scratch.txt"))

        // Uncommitted work inside the submodule marks the working copy dirty, as `git diff` does.
        try fixture.write("three\n", to: "vendor/lib/lib.txt")
        #expect(try workingComparison.b.loadText() == "Subproject commit \(second)-dirty\n")
        try fixture.git(["-C", "vendor/lib", "checkout", "--quiet", "--", "lib.txt"])

        // Commit the update: the commit-to-commit diff reads both gitlinks from the trees, although
        // neither commit object exists in this repository.
        try fixture.git(["add", "vendor/lib"])
        let staged = try fixture.repository.customChangeset(a: .reference("HEAD"), b: .workingCopy(.staged))
        let stagedComparison = try comparison(for: "vendor/lib", in: staged, fixture: fixture)
        #expect(try stagedComparison.b.loadText() == "Subproject commit \(second)\n")
        #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
        #expect(FilePropertiesBuilder.properties(for: stagedComparison.b)["Type"] == "Git submodule")
        #endif

        try fixture.git(["commit", "--quiet", "--message", "bump lib"])
        let head = try #require(try fixture.repository.commits().first)
        let commit = try fixture.repository.changeset(forCommit: head)
        let file = try #require(commit.files.first { $0.path == "vendor/lib" })
        #expect(file.isLinkOrSubmodule)
        let committed = fixture.repository.makeComparison(file: file, a: commit.a, aLabel: commit.aLabel,
                                                          b: commit.b, bLabel: commit.bLabel)
        #expect(committed.mode == .text)
        #expect(try committed.a.loadText() == "Subproject commit \(first)\n")
        #expect(try committed.b.loadText() == "Subproject commit \(second)\n")
    }

    @Test("history pages from a fixed start without repeating or skipping commits")
    func historyPaging() throws {
        let fixture = try TemporaryGitRepository()
        for index in 1...7 {
            try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "commit \(index)"])
        }
        let all = try fixture.repository.commits(limit: 100)
        #expect(all.map(\.summary) == (1...7).reversed().map { "commit \($0)" })

        let start = try #require(try fixture.repository.historyStart())
        #expect(start == all.first?.id)
        let first = try fixture.repository.historyPage(from: start, limit: 3)
        let second = try fixture.repository.historyPage(from: start, skip: 3, limit: 3)
        let third = try fixture.repository.historyPage(from: start, skip: 6, limit: 3)
        #expect(first.hasMore && second.hasMore && !third.hasMore)
        #expect(first.commits + second.commits + third.commits == all)
        // A page that ends exactly at the root has nothing more, and paging past it is empty.
        #expect(try fixture.repository.historyPage(from: start, skip: 4, limit: 3).hasMore == false)
        #expect(try fixture.repository.historyPage(from: start, skip: 7, limit: 3).commits.isEmpty)

        // A commit landing on the branch doesn't shift pages read from the start already resolved.
        try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "commit 8"])
        #expect(try fixture.repository.historyPage(from: start, skip: 3, limit: 3) == second)
        #expect(try fixture.repository.commits(limit: 1).first?.summary == "commit 8")
    }

    @Test("history lists another branch or tag without checking it out")
    func historyOfOtherRefs() throws {
        let fixture = try TemporaryGitRepository()
        #expect(try fixture.repository.historyStart() == nil)
        #expect(try fixture.repository.commits(from: "HEAD").isEmpty)
        try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "base"])
        try fixture.git(["tag", "--no-sign", "v1"])
        try fixture.git(["checkout", "--quiet", "-b", "feature"])
        try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "feature work"])
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "main work"])

        #expect(try fixture.repository.commits().map(\.summary) == ["main work", "base"])
        #expect(try fixture.repository.commits(from: "refs/heads/feature").map(\.summary) == ["feature work", "base"])
        #expect(try fixture.repository.commits(from: "refs/tags/v1").map(\.summary) == ["base"])
        let featureStart = try #require(try fixture.repository.historyStart("refs/heads/feature"))
        #expect(try fixture.repository.historyPage(from: featureStart, limit: 1).commits.map(\.summary) == ["feature work"])

        for ref in ["refs/heads/missing", "--all", "-n1"] {
            let error = #expect(throws: GitError.self) { try fixture.repository.historyStart(ref) }
            guard case .unknownRevision(let named)? = error else {
                Issue.record("expected unknownRevision for \(ref), got \(String(describing: error))")
                continue
            }
            #expect(named == ref)
        }
    }

    // MARK: - File history

    @Test("file history follows renames, pages without repeats, and compares each revision with its previous version")
    func fileHistoryFollowsRenames() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\n", to: "old.txt")
        try fixture.commitAll("add")
        try fixture.write("one\ntwo\n", to: "old.txt")
        try fixture.commitAll("edit")
        try fixture.write("unrelated\n", to: "other.txt")
        try fixture.commitAll("unrelated")
        try FileManager.default.createDirectory(at: fixture.directory.appendingPathComponent("docs"),
                                                withIntermediateDirectories: true)
        try fixture.git(["mv", "old.txt", "docs/new name.txt"])
        try fixture.commitAll("rename")
        try fixture.write("one\ntwo\nthree\n", to: "docs/new name.txt")
        try fixture.commitAll("edit again")
        let repo = fixture.repository
        let start = try #require(try repo.historyStart())

        let all = try repo.fileHistoryPage(path: "docs/new name.txt", from: start, limit: 100)
        #expect(!all.hasMore)
        #expect(all.revisions.map(\.commit.summary) == ["edit again", "rename", "edit", "add"])
        #expect(all.revisions.map(\.status) == [.modified, .renamed, .modified, .added])
        #expect(all.revisions.map(\.path) == ["docs/new name.txt", "docs/new name.txt", "old.txt", "old.txt"])
        #expect(all.revisions[1].oldPath == "old.txt")
        #expect(all.revisions[1].parentPath == "old.txt")
        #expect(all.revisions[3].parentSide == nil)
        #expect(all.revisions.allSatisfy { $0.commit.id.hasPrefix($0.commit.shortSHA) && $0.commit.shortSHA.count < $0.commit.id.count })

        // `--skip` miscounts with `--follow`; pages must still tile the history exactly.
        var paged: [GitFileRevision] = []
        var more = true
        while more {
            let page = try repo.fileHistoryPage(path: "docs/new name.txt", from: start, skip: paged.count, limit: 1)
            paged += page.revisions
            more = page.hasMore
        }
        #expect(paged == all.revisions)

        // A revision against its previous version, across the rename.
        let edit = repo.makeComparison(previousVersionOf: all.revisions[0])
        #expect(try edit.a.loadText() == "one\ntwo\n")
        #expect(try edit.b.loadText() == "one\ntwo\nthree\n")
        let rename = repo.makeComparison(previousVersionOf: all.revisions[1])
        #expect(try rename.a.loadText() == "one\ntwo\n")
        #expect(try rename.b.loadText() == "one\ntwo\n")
        let added = repo.makeComparison(previousVersionOf: all.revisions[3])
        guard case .empty = added.a else {
            Issue.record("an added file's previous version should be absent")
            return
        }
        #expect(try added.b.loadText() == "one\n")

        // Two revisions against each other, each under its own name, older on the left.
        let pair = repo.makeComparison(from: all.revisions[3], to: all.revisions[0])
        #expect(try pair.a.loadText() == "one\n")
        #expect(try pair.b.loadText() == "one\ntwo\nthree\n")

        try fixture.write("working\n", to: "docs/new name.txt")
        let working = repo.makeComparison(all.revisions[2], withWorkingCopyAt: "docs/new name.txt")
        #expect(try working.a.loadText() == "one\ntwo\n")
        #expect(try working.b.loadText() == "working\n")
    }

    @Test("file history follows a rename made on a merged branch, and lists the root commit whatever log.showRoot says")
    func fileHistoryRenameOnMergedBranch() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.git(["config", "log.showRoot", "false"])
        try fixture.write("a\n", to: "a.txt")
        try fixture.commitAll("root")
        try fixture.git(["checkout", "--quiet", "-b", "side"])
        try fixture.git(["mv", "a.txt", "b.txt"])
        try fixture.commitAll("side rename")
        try fixture.write("a\nb\n", to: "b.txt")
        try fixture.commitAll("side edit")
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.write("x\n", to: "other.txt")
        try fixture.commitAll("main work")
        try fixture.git(["merge", "--quiet", "--no-edit", "--no-ff", "side"])
        try fixture.write("a\nb\nc\n", to: "b.txt")
        try fixture.commitAll("after")
        let repo = fixture.repository
        let start = try #require(try repo.historyStart())

        let history = try repo.fileHistoryPage(path: "b.txt", from: start, limit: 100).revisions
        #expect(history.map(\.commit.summary) == ["after", "side edit", "side rename", "root"])
        #expect(history.map(\.status) == [.modified, .modified, .renamed, .added])
        #expect(history[2].oldPath == "a.txt")
    }

    @Test("file history keeps a merged branch's edits made under the old name of a file renamed on the mainline")
    func fileHistoryRenameOnMainline() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("a\n", to: "a.txt")
        try fixture.commitAll("root")
        try fixture.git(["checkout", "--quiet", "-b", "feature"])
        try fixture.write("a\nf\n", to: "a.txt")
        try fixture.commitAll("feature edit")
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.git(["mv", "a.txt", "b.txt"])
        try fixture.commitAll("main rename")
        try fixture.git(["merge", "--quiet", "--no-edit", "--no-ff", "feature"])
        let repo = fixture.repository
        let start = try #require(try repo.historyStart())

        let history = try repo.fileHistoryPage(path: "b.txt", from: start, limit: 100).revisions
        #expect(history.map(\.commit.summary) == ["main rename", "feature edit", "root"])
        #expect(history.map(\.path) == ["b.txt", "a.txt", "a.txt"])
    }

    @Test("file history lists deletions and merges that changed the file, and nothing for an unknown path")
    func fileHistoryDeletionsAndMerges() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.git(["checkout", "--quiet", "-b", "side"])
        try fixture.write("base\nside\n", to: "file.txt")
        try fixture.commitAll("side change")
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.write("main\n", to: "other.txt")
        try fixture.commitAll("main change")
        try fixture.git(["merge", "--quiet", "--no-edit", "--no-ff", "side"])
        try fixture.git(["rm", "--quiet", "file.txt"])
        try fixture.git(["commit", "--quiet", "--message", "delete"])
        let repo = fixture.repository
        let start = try #require(try repo.historyStart())

        let history = try repo.fileHistoryPage(path: "file.txt", from: start, limit: 100).revisions
        #expect(history.map(\.commit.summary).first == "delete")
        #expect(history.first?.status == .deleted)
        #expect(history.first?.side == nil)
        // The merge isn't listed; the commit it brought in is.
        #expect(!history.contains { $0.commit.parents.count == 2 })
        #expect(history.map(\.commit.summary).contains("side change"))
        #expect(!history.map(\.commit.summary).contains("main change"))
        #expect(history.last?.status == .added)

        let deleted = repo.makeComparison(previousVersionOf: history[0])
        #expect(try deleted.a.loadText() == "base\nside\n")
        guard case .empty = deleted.b else {
            Issue.record("a deleted file's new version should be absent")
            return
        }

        #expect(try repo.fileHistoryPage(path: "missing.txt", from: start, limit: 10).revisions.isEmpty)
        #expect(throws: GitError.self) { try repo.fileHistoryPage(path: "file.txt", from: "--all", limit: 10) }
    }

    @Test("Show File History starts at a commit row's commit, a deletion's parent, or HEAD for working rows")
    func fileHistoryTargets() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("a\n", to: "a.txt")
        try fixture.write("gone\n", to: "gone.txt")
        try fixture.commitAll("base")
        try fixture.git(["mv", "a.txt", "b.txt"])
        try fixture.git(["rm", "--quiet", "gone.txt"])
        try fixture.commitAll("rename and delete")
        let repo = fixture.repository
        let commit = try #require(try repo.commits(limit: 1).first)
        let changeset = try repo.changeset(forCommit: commit)
        let renamed = try #require(changeset.files.first { $0.status == .renamed })
        let deleted = try #require(changeset.files.first { $0.status == .deleted })

        #expect(repo.fileHistoryTarget(for: renamed, a: changeset.a, aLabel: changeset.aLabel,
                                       b: changeset.b, bLabel: changeset.bLabel)
                == FileHistoryTarget(path: "b.txt", start: commit.id, startLabel: commit.shortSHA))
        // A deletion starts at the deleting commit, so the history opens with it.
        #expect(repo.fileHistoryTarget(for: deleted, a: changeset.a, aLabel: changeset.aLabel,
                                       b: changeset.b, bLabel: changeset.bLabel)
                == FileHistoryTarget(path: "gone.txt", start: commit.id, startLabel: commit.shortSHA))
        #expect(try repo.fileHistoryPage(path: "gone.txt", from: commit.id, limit: 10).revisions.first?.status
                == .deleted)

        try fixture.write("b\n", to: "b.txt")
        try fixture.write("new\n", to: "new.txt")
        let working = try repo.workingChanges(scope: .all)
        let modified = try #require(working.first { $0.path == "b.txt" })
        let untracked = try #require(working.first { $0.path == "new.txt" })
        #expect(repo.fileHistoryTarget(for: modified, a: .ref("HEAD"), aLabel: "HEAD",
                                       b: .workingCopy, bLabel: "Working Copy")
                == FileHistoryTarget(path: "b.txt", start: "HEAD", startLabel: "HEAD", workingPath: "b.txt"))
        #expect(repo.fileHistoryTarget(for: untracked, a: .ref("HEAD"), aLabel: "HEAD",
                                       b: .workingCopy, bLabel: "Working Copy") == nil)
        #expect(try repo.headPath(forIndexPath: "b.txt") == "b.txt")
        #expect(try repo.headPath(forIndexPath: "new.txt") == nil)

        // A staged rename, edited again: the row has the new name, which HEAD doesn't have yet.
        try fixture.git(["mv", "b.txt", "c.txt"])
        try fixture.write("c\n", to: "c.txt")
        let renamedWorking = try #require(try repo.workingChanges(scope: .all).first { $0.path == "c.txt" })
        let target = try #require(repo.fileHistoryTarget(for: renamedWorking, a: .ref("HEAD"), aLabel: "HEAD",
                                                         b: .workingCopy, bLabel: "Working Copy"))
        #expect(target.start == "HEAD")
        #expect(target.workingPath == "c.txt")
        #expect(try repo.headPath(forIndexPath: target.path) == "b.txt")

        // A file added since an older ref still has history at HEAD once committed.
        try fixture.git(["tag", "--no-sign", "v1", "HEAD~1"])
        let sinceTag = try repo.customChangeset(a: .reference("refs/tags/v1"), b: .workingCopy(.all))
        let addedSinceTag = try #require(sinceTag.files.first { $0.path == "c.txt" })
        let tagTarget = try #require(repo.fileHistoryTarget(for: addedSinceTag, a: sinceTag.a, aLabel: sinceTag.aLabel,
                                                            b: sinceTag.b, bLabel: sinceTag.bLabel))
        #expect(tagTarget.start == "HEAD")
        #expect(try repo.headPath(forIndexPath: tagTarget.path) == "b.txt")
        let untrackedSinceTag = try #require(sinceTag.files.first { $0.path == "new.txt" })
        #expect(repo.fileHistoryTarget(for: untrackedSinceTag, a: sinceTag.a, aLabel: sinceTag.aLabel,
                                       b: sinceTag.b, bLabel: sinceTag.bLabel) == nil)
    }
}

/// Runs `body` as if the person had trusted every repository it opens.
func trustingEveryProgram(_ body: () throws -> Void) throws {
    let trust = RepositoryTrust(fileURL: nil)
    trust.observeBlocked { [weak trust] in trust?.trust($1) }
    try RepositoryTrust.$shared.withValue(trust, operation: body)
}

final class TemporaryGitRepository {
    let directory: URL
    let repository: GitRepository

    init(objectFormat: String? = nil) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisGitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        repository = GitRepository(url: directory)
        var initArguments = ["init", "--quiet"]
        if let objectFormat { initArguments.append("--object-format=\(objectFormat)") }
        try git(initArguments)
        let config = try FileHandle(forWritingTo: directory.appendingPathComponent(".git/config"))
        try config.seekToEnd()
        try config.write(contentsOf: Data("""
            [user]
            name = Differentialis Tests
            email = tests@example.invalid
            [commit]
            gpgSign = false
            [tag]
            gpgSign = false
            forceSignAnnotated = false
            [core]
            autocrlf = false

            """.utf8))
        try config.close()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func write(_ text: String, to path: String) throws {
        let destination = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: destination)
    }

    /// Sets something up, without the check for untrusted programs that the app's own git runs get: a Mac
    /// starts git slowly enough for it to double the time the tests take.
    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        String(decoding: try repository.launch(arguments), as: UTF8.self)
    }

    func commitAll(_ message: String) throws {
        try git(["add", "--all"])
        try git(["commit", "--quiet", "--message", message])
    }
}
