import Foundation
import Testing
@testable import Differentialis

@Suite("Whole-commit patches")
struct CommitPatchTests {
    @Test("text, binary, mode, rename, link, and type changes, additions and deletions")
    func everyKindOfChange() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("one\ntwo\nthree\n", to: "edited.txt")
        try fixture.write("#!/bin/sh\n", to: "script.sh")
        try fixture.write((1...20).map { "line \($0)\n" }.joined(), to: "old name.txt")
        try fixture.write("gone\n", to: "deleted.txt")
        try fixture.write("a file\n", to: "becomes-link")
        try fixture.write("no newline", to: "ünïcode \"quoted\".txt")
        try write(Data((0...255).map { UInt8($0) }), to: "image.bin", in: fixture)
        try write(Data([0, 9, 9]), to: "deleted.bin", in: fixture)
        try fixture.commitAll("base")

        try fixture.write("one\r\nTWO\nthree", to: "edited.txt")
        try fixture.git(["mv", "old name.txt", "new name.txt"])
        for path in ["deleted.txt", "deleted.bin", "becomes-link"] {
            try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent(path))
        }
        try FileManager.default.createSymbolicLink(
            atPath: fixture.directory.appendingPathComponent("becomes-link").path, withDestinationPath: "edited.txt")
        try fixture.write("newline\n", to: "ünïcode \"quoted\".txt")
        try write(Data((0...255).reversed().map { UInt8($0) }), to: "image.bin", in: fixture)
        try write(Data([0, 1, 2, 255]), to: "added.bin", in: fixture)
        try write(Data(), to: "empty.txt", in: fixture)
        try write(Data([0x63, 0x61, 0x66, 0xE9, 0x0A]), to: "latin1.txt", in: fixture)
        try fixture.git(["add", "--all"])
        try fixture.git(["update-index", "--chmod=+x", "script.sh"])
        try fixture.git(["commit", "--quiet", "--message", "everything"])

        let patch = try expectPatchReproducesHead(of: fixture)
        let text = String(decoding: patch, as: UTF8.self)
        #expect(text.contains("rename from old name.txt\nrename to new name.txt\n"))
        #expect(text.contains("old mode 100644\nnew mode 100755\n"))
        #expect(text.contains("GIT binary patch\n"))
        #expect(patch.range(of: Data([0x2B, 0x63, 0x61, 0x66, 0xE9, 0x0A])) != nil)
    }

    @Test("a root commit is all additions", arguments: ["sha1", "sha256"])
    func rootCommit(objectFormat: String) throws {
        let fixture = try TemporaryGitRepository(objectFormat: objectFormat)
        try fixture.write("first\n", to: "folder/file.txt")
        try write(Data([0, 1, 2]), to: "file.bin", in: fixture)
        try fixture.commitAll("root")
        try expectPatchReproducesHead(of: fixture)
    }

    @Test("a merge is compared with its first parent")
    func mergeCommit() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "base.txt")
        try fixture.commitAll("base")
        try fixture.git(["checkout", "--quiet", "-b", "side"])
        try fixture.write("side\n", to: "side.txt")
        try fixture.commitAll("side")
        try fixture.git(["checkout", "--quiet", "-"])
        try fixture.write("main\n", to: "main.txt")
        try fixture.commitAll("main")
        try fixture.git(["merge", "--quiet", "--no-ff", "--message", "merge", "side"])

        let patch = String(decoding: try expectPatchReproducesHead(of: fixture), as: UTF8.self)
        #expect(patch.contains("side.txt"))
        #expect(!patch.contains("main.txt"))
    }

    @Test("a submodule's new commit, whatever the repository says to ignore")
    func submodule() throws {
        let fixture = try TemporaryGitRepository()
        let old = String(repeating: "1", count: 40), new = String(repeating: "2", count: 40)
        try fixture.write("[submodule \"lib\"]\n\tpath = lib\n\turl = ./lib\n\tignore = all\n", to: ".gitmodules")
        try fixture.git(["add", ".gitmodules"])
        try fixture.git(["update-index", "--add", "--cacheinfo", "160000,\(old),lib"])
        try fixture.git(["commit", "--quiet", "--message", "base"])
        try fixture.git(["update-index", "--cacheinfo", "160000,\(new),lib"])
        try fixture.git(["commit", "--quiet", "--message", "bump"])
        try fixture.git(["config", "submodule.lib.ignore", "all"])
        try fixture.git(["config", "diff.ignoreSubmodules", "all"])
        try fixture.git(["config", "diff.submodule", "log"])

        let patch = String(decoding: try expectPatchReproducesHead(of: fixture), as: UTF8.self)
        #expect(patch.contains("-Subproject commit \(old)\n+Subproject commit \(new)\n"))
    }

    @Test("diff programs and settings the repository configures leave the patch as it was",
          arguments: ["diff.external", "diff.custom.command", "diff.custom.textconv"])
    func repositoryConfiguration(programKey: String) throws {
        let fixture = try TemporaryGitRepository()
        let lines = (1...30).map { $0 % 5 == 0 ? "\n" : "line \($0)\n" }
        try fixture.write(lines.joined(), to: "folder/é.txt")
        try fixture.write("*.txt diff=custom\n", to: ".gitattributes")
        try fixture.commitAll("base")
        try fixture.write((lines[..<14] + ["changed\n"] + lines[15...]).joined(), to: "folder/é.txt")
        try fixture.commitAll("change")
        let plain = try fixture.repository.patch(forCommit: head(of: fixture))

        let program = try Program(in: fixture, printing: "converted\n")
        try fixture.git(["config", programKey, program.path])
        for (key, value) in [
            ("diff.noprefix", "true"), ("diff.mnemonicPrefix", "true"), ("diff.context", "0"),
            ("diff.relative", "true"), ("diff.renames", "false"), ("diff.suppressBlankEmpty", "true"),
            ("core.quotePath", "false"), ("color.ui", "always"), ("color.diff", "always"),
        ] {
            try fixture.git(["config", key, value])
        }
        // It does run for an ordinary `git diff`, so the check below means something.
        try fixture.git(["diff", "HEAD~1", "HEAD"])
        #expect(program.hasRun)
        program.forget()

        let patch = try expectPatchReproducesHead(of: fixture)
        #expect(patch == plain)
        #expect(!program.hasRun)
    }

    @Test("an uncommitted edit git is told not to notice stays out of the patch")
    func uncommittedEditHiddenByStatSettings() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("aaaa\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.git(["config", "core.trustctime", "false"])
        try fixture.git(["config", "core.checkStat", "minimal"])
        let file = fixture.directory.appendingPathComponent("file.txt")
        let old: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)]
        try fixture.write("bbbb\n", to: "file.txt")
        try FileManager.default.setAttributes(old, ofItemAtPath: file.path)
        try fixture.commitAll("change")
        try fixture.write("cccc\n", to: "file.txt")
        try FileManager.default.setAttributes(old, ofItemAtPath: file.path)
        // Git itself is fooled, so the check below means something.
        #expect(try fixture.git(["diff-tree", "-p", "HEAD~1", "HEAD"]).contains("+cccc"))

        let patch = String(decoding: try expectPatchReproducesHead(of: fixture), as: UTF8.self)
        #expect(patch.contains("+bbbb"))
    }

    @Test("a configured file system monitor doesn't run or hide an uncommitted edit from git")
    func uncommittedEditHiddenByMonitor() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.write("committed\n", to: "file.txt")
        try fixture.commitAll("change")
        let monitor = try Program(in: fixture, printing: "token\\0")
        try fixture.git(["config", "core.fsmonitor", monitor.path])
        // The app's own git runs turn the monitor off, so these turn it back on.
        let monitored = ["-c", "core.fsmonitor=\(monitor.path)"]
        try fixture.git(monitored + ["update-index", "--fsmonitor"])
        try fixture.git(monitored + ["update-index", "--fsmonitor-valid", "file.txt"])
        try fixture.write("uncommitted secret\n", to: "file.txt")
        #expect(try fixture.git(monitored + ["diff-tree", "-p", "HEAD~1", "HEAD"]).contains("+uncommitted secret"))
        #expect(monitor.hasRun)
        monitor.forget()

        let patch = String(decoding: try fixture.repository.patch(forCommit: head(of: fixture)), as: UTF8.self)
        #expect(!monitor.hasRun)
        #expect(patch.contains("+committed\n"))
        #expect(!patch.contains("secret"))
        try expectPatchReproducesHead(of: fixture)
    }

    @Test("a commit that changed nothing has an empty patch")
    func emptyCommit() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        try fixture.git(["commit", "--quiet", "--allow-empty", "--message", "nothing"])
        #expect(try fixture.repository.patch(forCommit: head(of: fixture)).isEmpty)
    }

    @Test("a commit that is gone fails with git's reason")
    func missingCommit() throws {
        let fixture = try TemporaryGitRepository()
        try fixture.write("base\n", to: "file.txt")
        try fixture.commitAll("base")
        let gone = commit(id: String(repeating: "a", count: 40), summary: "gone")
        #expect(throws: GitError.self) { try fixture.repository.patch(forCommit: gone) }
    }

    @Test("export names keep only a subject's letters and digits", arguments: [
        ("Fix the parser (#12)", "abc1234-Fix-the-parser-12.patch"),
        ("../../etc/passwd: \u{202E}hidden\u{0}", "abc1234-etc-passwd-hidden.patch"),
        ("Größe ändern", "abc1234-Größe-ändern.patch"),
        ("🚀🚀", "abc1234.patch"),
        ("", "abc1234.patch"),
    ])
    func fileName(summary: String, expected: String) {
        #expect(commit(id: "abc1234", summary: summary).patchFileName == expected)
    }

    @Test("a long subject still makes a name the file system takes")
    func longFileName() {
        for word in ["word ", "漢字", "𠀀"] {
            let name = commit(id: "abc1234", summary: String(repeating: word, count: 1_000)).patchFileName
            #expect(name.utf8.count <= 255)
            #expect(!name.contains("-.patch"))
        }
    }

    /// A script in the repository that leaves a mark when it runs.
    private struct Program {
        let path: String
        private let marker: String

        init(in fixture: TemporaryGitRepository, printing output: String) throws {
            let folder = fixture.directory.appendingPathComponent(".git")
            path = folder.appendingPathComponent("program.sh").path
            marker = folder.appendingPathComponent("program-ran").path
            try Data("#!/bin/sh\ntouch '\(marker)'\nprintf '\(output)'\n".utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }

        var hasRun: Bool { FileManager.default.fileExists(atPath: marker) }
        func forget() { try? FileManager.default.removeItem(atPath: marker) }
    }

    private func commit(id: String, summary: String) -> GitCommit {
        GitCommit(id: id, shortSHA: String(id.prefix(7)), summary: summary, author: "", date: .distantPast, parents: [])
    }

    private func head(of fixture: TemporaryGitRepository) throws -> GitCommit {
        try #require(try fixture.repository.commits(limit: 1).first)
    }

    private func write(_ data: Data, to path: String, in fixture: TemporaryGitRepository) throws {
        try data.write(to: fixture.directory.appendingPathComponent(path))
    }

    /// Applies HEAD's patch to its first parent's tree (an empty one for a root commit) and expects
    /// exactly HEAD's tree: every path, mode, and object.
    @discardableResult
    private func expectPatchReproducesHead(of fixture: TemporaryGitRepository) throws -> Data {
        let commit = try head(of: fixture)
        let patch = try fixture.repository.patch(forCommit: commit)
        let file = fixture.directory.appendingPathComponent(".git/commit.patch")
        try patch.write(to: file)
        try fixture.git(commit.firstParent.map { ["read-tree", $0] } ?? ["read-tree", "--empty"])
        try fixture.git(["apply", "--cached", "--whitespace=nowarn", file.path])
        #expect(try fixture.git(["write-tree"]) == fixture.git(["rev-parse", "\(commit.id)^{tree}"]))
        return patch
    }
}
