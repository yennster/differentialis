import Foundation
import Testing
@testable import Differentialis

@Suite("Repository trust")
struct RepositoryTrustTests {
    /// A trust store that remembers what it would have asked about.
    private final class Asker: @unchecked Sendable {
        let trust: RepositoryTrust
        private let lock = NSLock()
        private var requests: [[RepositoryProgramSet]] = []
        var last: [RepositoryProgramSet] { lock.withLock { requests.last ?? [] } }
        var count: Int { lock.withLock { requests.count } }

        init(file: URL? = nil) {
            trust = RepositoryTrust(fileURL: file)
            trust.observeBlocked { [weak self] _, sets in
                guard let self else { return }
                self.lock.withLock { self.requests.append(sets) }
            }
        }

        func run<T>(_ body: () throws -> T) rethrows -> T { try RepositoryTrust.$shared.withValue(trust, operation: body) }
    }

    /// Writes a script that leaves `name` behind when it runs, then does `body`.
    private func script(_ name: String, in fixture: TemporaryGitRepository, body: String = "cat") throws -> (path: String, ran: URL) {
        let script = fixture.directory.appendingPathComponent(".git/\(name).sh")
        let ran = fixture.directory.appendingPathComponent(".git/\(name)-ran")
        try Data("#!/bin/sh\ntouch '\(ran.path)'\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (script.path, ran)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Everything the app reads that can run a filter.
    private func readEverything(_ repository: GitRepository, path: String) throws {
        _ = try repository.workingChanges(scope: .all)
        _ = try repository.workingChanges(scope: .unstaged)
        _ = try? repository.lineStats(for: repository.workingChanges(scope: .all), a: .ref("HEAD"), b: .workingCopy)
        _ = repository.workingEntries(paths: [path])
        _ = try? repository.blobData(ref: "HEAD", path: path)
        _ = try? repository.indexData(path: path)
    }

    @Test("a filter the repository names runs only once it's trusted, and not after its command changes",
          arguments: ["clean", "smudge", "process"], ["assets", "a=b", "a.b c", "UPPER"])
    func filter(kind: String, name: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("* filter=\(name.contains(" ") ? "other" : name)\n", to: ".gitattributes")
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let used = name.contains(" ") ? "other" : name
            let (command, ran) = try script("filter", in: fixture)
            try fixture.git(["config", "filter.\(used).\(kind)", command])
            if name.contains(" ") { try fixture.git(["config", "filter.\(name).\(kind)", command]) }
            try fixture.git(["config", "filter.\(used).required", "true"])
            try fixture.write("two\n", to: "file.txt")

            try readEverything(fixture.repository, path: "file.txt")
            #expect(!exists(ran))
            #expect(try fixture.repository.workingChanges(scope: .all).map(\.path) == ["file.txt"])
            #expect(try fixture.repository.blobData(ref: "HEAD", path: "file.txt") == Data("one\n".utf8))
            #expect(asker.last.flatMap(\.programs).contains(RepositoryProgram(setting: "filter.\(used).\(kind)", command: command)))

            asker.trust.trust(asker.last)
            let asked = asker.count
            _ = try? fixture.repository.workingChanges(scope: .all)
            _ = try? fixture.repository.blobData(ref: "HEAD", path: "file.txt")
            #expect(exists(ran))
            #expect(asker.count == asked)

            let (changed, changedRan) = try script("changed", in: fixture)
            try fixture.git(["config", "filter.\(used).\(kind)", changed])
            try readEverything(fixture.repository, path: "file.txt")
            #expect(!exists(changedRan))
            #expect(asker.last.flatMap(\.programs).contains { $0.command == changed })
        }
    }

    @Test("a submodule's own filter, one in a file its settings include, and one in a nested submodule",
          arguments: ["submodule", "include", "nested"])
    func submoduleFilter(place: String) throws {
        let asker = Asker()
        try asker.run {
            let inner = try TemporaryGitRepository()
            try inner.write("* filter=assets\n", to: ".gitattributes")
            try inner.write("one\n", to: "lib.txt")
            try inner.commitAll("inner")
            let middle = try TemporaryGitRepository()
            try middle.write("* filter=assets\n", to: ".gitattributes")
            try middle.write("one\n", to: "lib.txt")
            try middle.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", inner.directory.path, "deep"])
            try middle.commitAll("middle")
            let fixture = try TemporaryGitRepository()
            try fixture.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", middle.directory.path, "lib"])
            try fixture.commitAll("base")
            try fixture.git(["-c", "protocol.file.allow=always", "submodule", "--quiet", "update", "--init", "--recursive"])

            let folder = fixture.directory.appendingPathComponent(place == "nested" ? "lib/deep" : "lib")
            let library = GitRepository(url: folder)
            let (command, ran) = try script("filter", in: fixture)
            if place == "include" {
                let included = fixture.directory.appendingPathComponent(".git/included")
                try Data("[filter \"assets\"]\n\tclean = \(command)\n".utf8).write(to: included)
                try library.run(["config", "include.path", included.path])
            } else {
                try library.run(["config", "filter.assets.clean", command])
            }
            try Data("two\n".utf8).write(to: folder.appendingPathComponent("lib.txt"))

            try readEverything(fixture.repository, path: "lib")
            _ = try GitRepository.submoduleWorkingData(at: fixture.directory.appendingPathComponent("lib"))
            #expect(try fixture.repository.workingChanges(scope: .all).map(\.path) == ["lib"])
            #expect(!exists(ran))
            #expect(asker.last.flatMap(\.programs).map(\.command) == [command])

            asker.trust.trust(asker.last)
            _ = try fixture.repository.workingChanges(scope: .all)
            #expect(exists(ran))
        }
    }

    @Test("missing objects aren't downloaded with a program the repository names until it's trusted",
          arguments: ["remote.origin.uploadpack", "remote.origin.url", "core.sshCommand", "url"])
    func download(setting: String) throws {
        let asker = Asker()
        try asker.run {
            let origin = try TemporaryGitRepository()
            try origin.write("one\n", to: "file.txt")
            try origin.commitAll("base")
            try origin.git(["config", "uploadpack.allowFilter", "true"])
            try origin.git(["config", "uploadpack.allowAnySHA1InWant", "true"])
            let fixture = try TemporaryGitRepository()
            let folder = fixture.directory.appendingPathComponent("clone")
            try fixture.git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "file://\(origin.directory.path)", folder.path])
            let clone = GitRepository(url: folder)
            let (command, ran) = try script("download", in: fixture, body: "exec git-upload-pack '\(origin.directory.path)'")
            switch setting {
            case "remote.origin.url":
                try clone.run(["config", "protocol.ext.allow", "always"])
                try clone.run(["config", setting, "ext::\(command)"])
            case "core.sshCommand":
                try clone.run(["config", "remote.origin.url", "ssh://example.invalid/x"])
                try clone.run(["config", setting, command])
            case "url":
                try clone.run(["config", "protocol.ext.allow", "always"])
                try clone.run(["config", "url.ext::\(command) .insteadOf", "x:"])
                try clone.run(["config", "remote.origin.url", "x:"])
            default:
                try clone.run(["config", "remote.origin.url", "file://\(origin.directory.path)"])
                try clone.run(["config", setting, command])
            }

            #expect(throws: (any Error).self) { try clone.blobData(ref: "HEAD", path: "file.txt") }
            #expect(!exists(ran))
            #expect(!asker.last.isEmpty)

            asker.trust.trust(asker.last)
            _ = try? clone.blobData(ref: "HEAD", path: "file.txt")
            #expect(exists(ran))
        }
    }

    @Test("an ordinary partial clone downloads without asking")
    func ordinaryPartialClone() throws {
        let asker = Asker()
        try asker.run {
            let origin = try TemporaryGitRepository()
            try origin.write("one\n", to: "file.txt")
            try origin.commitAll("base")
            try origin.git(["config", "uploadpack.allowFilter", "true"])
            try origin.git(["config", "uploadpack.allowAnySHA1InWant", "true"])
            let fixture = try TemporaryGitRepository()
            let clone = fixture.directory.appendingPathComponent("clone")
            try fixture.git(["clone", "--quiet", "--bare", "--filter=blob:none", "file://\(origin.directory.path)", clone.path])
            #expect(try GitRepository(url: clone).blobData(ref: "HEAD", path: "file.txt") == Data("one\n".utf8))
            #expect(asker.count == 0)
        }
    }

    @Test("trust is remembered, by repository, across launches; keeping programs off isn't")
    func remembered() throws {
        let fixture = try TemporaryGitRepository(), other = try TemporaryGitRepository()
        let file = fixture.directory.appendingPathComponent("trust/trusted.json")
        try fixture.git(["config", "filter.assets.clean", "cat"])
        try other.git(["config", "filter.assets.clean", "cat"])

        let first = Asker(file: file)
        #expect(try !first.trust.restrictions(for: fixture.repository).isEmpty)
        let asked = first.last
        first.trust.keepOff(asked)
        #expect(try !first.trust.restrictions(for: fixture.repository).isEmpty)
        #expect(first.count == 1)

        let second = Asker(file: file)
        #expect(try !second.trust.restrictions(for: fixture.repository).isEmpty)
        #expect(second.last == asked)
        second.trust.trust(asked)

        let third = Asker(file: file)
        #expect(try third.trust.restrictions(for: fixture.repository).isEmpty)
        #expect(try !third.trust.restrictions(for: other.repository).isEmpty)
        #expect(third.count == 1)
    }

    @Test("with an index git can't read, everything stays off")
    func damagedIndex() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            try fixture.write("not an index", to: ".git/index")
            #expect(try !asker.trust.restrictions(for: fixture.repository).isEmpty)
            #expect(try fixture.repository.commits(limit: 1).count == 1)
        }
    }

    // MARK: - Configuration

    private func configuration(_ entries: [(scope: String, key: String, value: String)]) throws -> RepositoryConfiguration {
        try RepositoryConfiguration(listing: Data(entries.map { "\($0.scope)\0\($0.key)\n\($0.value)\0" }.joined().utf8))
    }

    @Test("the person's own programs never count, and the repository's do only when something runs them")
    func scopes() throws {
        let own = try configuration([("global", "filter.lfs.process", "git-lfs filter-process"),
                                     ("system", "credential.helper", "!mine"), ("global", "core.sshcommand", "ssh -i key"),
                                     ("local", "remote.origin.promisor", "true"), ("local", "remote.origin.url", "https://example.invalid/x"),
                                     ("local", "credential.helper", "osxkeychain"), ("local", "filter.lfs.process", "git-lfs filter-process"),
                                     ("local", "remote.origin.uploadpack", "git-upload-pack")])
        #expect(own.programs.isEmpty)
        #expect(own.filters == ["lfs"])

        // A full clone without Git LFS never downloads, so its SSH command never runs.
        #expect(try configuration([("local", "core.sshcommand", "sh x")]).programs.isEmpty)
        for enabler in [("global", "filter.lfs.smudge", "git-lfs smudge -- %f"), ("worktree", "extensions.partialclone", "origin")] {
            #expect(try configuration([enabler, ("local", "core.sshcommand", "sh x")]).programs.map(\.command) == ["sh x"])
        }
        let lfs = try configuration([("global", "filter.lfs.smudge", "git-lfs smudge -- %f"),
                                     ("local", "lfs.extension.a.b.clean", "sh c"), ("worktree", "lfs.customtransfer.t.path", "sh t"),
                                     ("local", "credential.https://example.invalid.helper", "!sh h"),
                                     ("local", "lfs.url", "https://example.invalid/lfs")])
        #expect(lfs.programs.map(\.command) == ["sh c", "sh t", "!sh h"])
        #expect(lfs.programs.map(\.title) == ["Git LFS “extension.a.b”", "Git LFS “customtransfer.t”", "Sign-in “https://example.invalid”"])
    }

    @Test("a filter that isn't valid text is an error, other settings aren't")
    func unreadable() throws {
        var filter = Data("local\0filter.".utf8)
        filter += [0xFF] + Data(".clean\ncat\0".utf8)
        #expect(throws: GitError.self) { try RepositoryConfiguration(listing: filter) }
        var command = Data("local\0filter.a.clean\ncat ".utf8)
        command += [0xFF, 0]
        #expect(throws: GitError.self) { try RepositoryConfiguration(listing: command) }
        var name = Data("local\0user.name\n".utf8)
        name += [0xE9, 0]
        #expect(try RepositoryConfiguration(listing: name).programs.isEmpty)
    }

    @Test("each command is asked about once, with the hidden command of a URL rule")
    func rows() {
        let programs = [("filter.a.clean", "sh x"), ("filter.a.smudge", "sh x"), ("filter.a.process", "sh y\n"), ("url.ext::sh z.insteadof", "x:")]
            .map { RepositoryProgram(setting: $0.0, command: $0.1) }
        let request = RepositoryTrustRequest(url: URL(fileURLWithPath: "/tmp/re\u{202E}po"),
                                             sets: [RepositoryProgramSet(path: "a", programs: programs), RepositoryProgramSet(path: "b", programs: programs)])
        #expect(request.name == "re\\u{202E}po")
        #expect(request.rows == [.init(title: "Filter “a”", command: "sh x"), .init(title: "Filter “a”", command: "sh y\\n"),
                                 .init(title: "Download", command: "ext::sh z")])
    }

    @Test("hidden and reordering characters are spelled out")
    func visibleText() {
        #expect(RepositoryProgram.visible("sh “é” 日本.sh") == "sh “é” 日本.sh")
        #expect(RepositoryProgram.visible("a\nb\u{202E}c\u{200B}\u{00A0}d\u{3164}") == "a\\nb\\u{202E}c\\u{200B}\\u{00A0}d\\u{3164}")
    }
}
