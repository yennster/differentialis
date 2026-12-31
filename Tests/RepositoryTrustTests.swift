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

        /// `keepsAnswers` keeps every answer however new its files are, to test that a change is noticed.
        init(file: URL? = nil, keepsAnswers: Bool = false) {
            trust = RepositoryTrust(fileURL: file, keepsEveryAnswer: keepsAnswers)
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

    private static let transports = "http:https:ssh:git:file"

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
          arguments: [("clean", "assets"), ("smudge", "assets"), ("process", "assets"), ("clean", "a=b"), ("clean", "a.b c"), ("smudge", "UPPER")])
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

    /// A clone without `file.txt`'s content.
    private func partialClone(in fixture: TemporaryGitRepository) throws -> (clone: GitRepository, origin: TemporaryGitRepository) {
        let origin = try TemporaryGitRepository()
        try origin.write("one\n", to: "file.txt")
        try origin.commitAll("base")
        try origin.git(["config", "uploadpack.allowFilter", "true"])
        try origin.git(["config", "uploadpack.allowAnySHA1InWant", "true"])
        let folder = fixture.directory.appendingPathComponent("clone")
        try fixture.git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "file://\(origin.directory.path)", folder.path])
        return (GitRepository(url: folder), origin)
    }

    @Test("missing objects aren't downloaded with a program the repository names until it's trusted",
          arguments: ["remote.origin.uploadpack", "core.sshCommand"])
    func download(setting: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let (clone, origin) = try partialClone(in: fixture)
            let (command, ran) = try script("download", in: fixture, body: "exec git-upload-pack '\(origin.directory.path)'")
            if setting == "core.sshCommand" { try clone.run(["config", "remote.origin.url", "ssh://example.invalid/x"]) }
            try clone.run(["config", setting, command])

            #expect(throws: (any Error).self) { try clone.blobData(ref: "HEAD", path: "file.txt") }
            #expect(!exists(ran))
            #expect(asker.last.flatMap(\.programs) == [RepositoryProgram(setting: setting.lowercased(), command: command)])
            // Either one stops the download; git before 2.45 knows only the second.
            let environment = try asker.trust.environment(for: clone)
            #expect(environment["GIT_NO_LAZY_FETCH"] == "1")
            #expect(environment["GIT_ALLOW_PROTOCOL"] == "")

            asker.trust.trust(asker.last)
            #expect(try asker.trust.environment(for: clone)["GIT_ALLOW_PROTOCOL"] == Self.transports)
            _ = try? clone.blobData(ref: "HEAD", path: "file.txt")
            #expect(exists(ran))
        }
    }

    enum URLProgram: CaseIterable { case external, rewritten, split, alias, scheme, remoteFile }

    @Test("a program a remote's URL names never runs, even in a trusted repository", arguments: URLProgram.allCases)
    func urlProgram(kind: URLProgram) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let (clone, _) = try partialClone(in: fixture)
            let (command, ran) = try script("url", in: fixture, body: "exit 1")
            try clone.run(["config", "protocol.allow", "always"])
            try clone.run(["config", "protocol.ext.allow", "always"])
            switch kind {
            case .external: try clone.run(["config", "remote.origin.url", "ext::\(command)"])
            case .rewritten:
                try clone.run(["config", "url.ext::\(command) .insteadOf", "x:"])
                try clone.run(["config", "remote.origin.url", "x:"])
            case .split:
                try clone.run(["config", "url.e.insteadOf", "x"])
                try clone.run(["config", "remote.origin.url", "xxt::\(command)"])
            case .alias:
                try clone.run(["config", "alias.remote-foo", "!\(command);:"])
                try clone.run(["config", "remote.origin.url", "foo::bar"])
            case .scheme:
                try clone.run(["config", "alias.remote-foo", "!\(command);:"])
                try clone.run(["config", "remote.origin.url", "foo://bar"])
            case .remoteFile:
                try clone.run(["config", "--unset-all", "remote.origin.url"])
                let folder = clone.url.appendingPathComponent(".git/remotes")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("URL: ext::\(command)\n".utf8).write(to: folder.appendingPathComponent("origin"))
            }
            #expect(throws: (any Error).self) { try clone.blobData(ref: "HEAD", path: "file.txt") }
            asker.trust.trust(asker.last)
            #expect(throws: (any Error).self) { try clone.blobData(ref: "HEAD", path: "file.txt") }
            #expect(!exists(ran))
            // It would run otherwise.
            _ = try? clone.launch(["cat-file", "blob", "HEAD:file.txt"])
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
        #expect(try first.trust.environment(for: fixture.repository).values.contains("filter.assets.clean"))
        let asked = first.last
        first.trust.keepOff(asked)
        #expect(try first.trust.environment(for: fixture.repository).values.contains("filter.assets.clean"))
        #expect(first.count == 1)

        let second = Asker(file: file)
        #expect(second.trust.isRestricted(fixture.repository))
        #expect(second.last == asked)
        second.trust.trust(asked)

        let third = Asker(file: file)
        #expect(!third.trust.isRestricted(fixture.repository))
        #expect(third.trust.isRestricted(other.repository))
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
            #expect(asker.trust.isRestricted(fixture.repository))
            #expect(try fixture.repository.commits(limit: 1).count == 1)
        }
    }

    /// Appends to a configuration file as bytes, which can hold names `git config` arguments can't.
    private func append(_ text: String, to url: URL) throws {
        try (((try? Data(contentsOf: url)) ?? Data()) + Data(text.utf8)).write(to: url)
    }

    @Test("filter names Swift's text comparison would misread",
          arguments: ["\u{301}x", "x\u{600}", "\u{e9}", "e\u{301}"])
    func oddFilterNames(name: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("* filter=\(name)\n", to: ".gitattributes")
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let (command, ran) = try script("filter", in: fixture)
            let config = fixture.directory.appendingPathComponent(".git/config")
            for other in ["\u{e9}", "e\u{301}"] where !other.utf8.elementsEqual(name.utf8) {
                try append("[filter \"\(other)\"]\n\tclean = cat\n", to: config)
            }
            try append("[filter \"\(name)\"]\n\tclean = \(command)\n", to: config)
            try fixture.write("two\n", to: "file.txt")
            // Its name can't be handed to git to turn it off, so git doesn't run at all.
            #expect(throws: GitError.self) { try fixture.repository.workingChanges(scope: .all) }
            #expect(!exists(ran))
            #expect(asker.last.flatMap(\.programs).contains { $0.command == command })
            asker.trust.trust(asker.last)
            #expect(try fixture.repository.workingChanges(scope: .all).map(\.path) == ["file.txt"])
            #expect(exists(ran))
        }
    }

    /// Makes `folder` a repository with a hostile filter waiting to run, by hand and outside any index.
    @discardableResult
    private func plantRepository(at folder: URL, command: String) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let repository = GitRepository(url: folder)
        try repository.launch(["init", "--quiet"])
        try Data("* filter=evil\n".utf8).write(to: folder.appendingPathComponent(".gitattributes"))
        try Data("one\n".utf8).write(to: folder.appendingPathComponent("f"))
        try repository.launch(["add", "--all"])
        try repository.launch(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "--quiet", "--message", "base"])
        try repository.launch(["config", "filter.evil.clean", command])
        try Data("two\n".utf8).write(to: folder.appendingPathComponent("f"))
        return String(decoding: try repository.launch(["rev-parse", "HEAD"]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addSubmodule(_ path: String, commit: String, to folder: URL) throws {
        try GitRepository(url: folder).launch(["update-index", "--add", "--cacheinfo", "160000,\(commit),\(path)"])
    }

    enum HiddenSubmodule: CaseIterable { case sharedGitDirectory, movedWorkingTree, movedToLineBreak, movedToCarriageReturn }

    @Test("submodules reached through a shared git directory or a moved working tree", arguments: HiddenSubmodule.allCases)
    func hiddenSubmodule(kind: HiddenSubmodule) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let (command, ran) = try script("filter", in: fixture)
            let commit = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let directory = fixture.directory
            func plain(_ path: String) throws -> URL {
                let folder = directory.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try GitRepository(url: folder).launch(["init", "--quiet"])
                try GitRepository(url: folder).launch(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "--quiet", "--allow-empty", "--message", "base"])
                return folder
            }
            switch kind {
            case .sharedGitDirectory:
                let first = try plain("a")
                try addSubmodule("deep", commit: commit, to: first)
                try FileManager.default.moveItem(at: first.appendingPathComponent(".git"), to: directory.appendingPathComponent(".git/store"))
                try FileManager.default.createDirectory(at: directory.appendingPathComponent("b"), withIntermediateDirectories: true)
                for name in ["a", "b"] { try fixture.write("gitdir: ../.git/store\n", to: "\(name)/.git") }
                try plantRepository(at: directory.appendingPathComponent("b/deep"), command: command)
                for name in ["a", "b"] { try addSubmodule(name, commit: commit, to: directory) }
            case .movedWorkingTree, .movedToLineBreak, .movedToCarriageReturn:
                let name = kind == .movedWorkingTree ? "wtree" : kind == .movedToLineBreak ? "wtree\n" : "wtree\r"
                let library = try plain("lib")
                try addSubmodule("deep", commit: commit, to: library)
                try plantRepository(at: library.appendingPathComponent("\(name)/deep"), command: command)
                try GitRepository(url: library).launch(["config", "core.worktree", "../\(name)"])
                try addSubmodule("lib", commit: commit, to: directory)
            }
            _ = try? fixture.repository.workingChanges(scope: .all)
            #expect(!exists(ran))
            #expect(asker.last.flatMap(\.programs).map(\.command) == [command])
            asker.trust.trust(asker.last)
            _ = try? fixture.repository.workingChanges(scope: .all)
            #expect(exists(ran))
        }
    }

    @Test("a submodule that can't be checked leaves the history, and nothing that looks into it",
          arguments: ["core.worktree", "config", "path"])
    func uncheckedSubmodule(problem: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let (command, ran) = try script("filter", in: fixture)
            let folder = fixture.directory.appendingPathComponent("lib")
            let commit = try plantRepository(at: folder, command: command)
            try addSubmodule("lib", commit: commit, to: fixture.directory)
            switch problem {
            case "core.worktree": try GitRepository(url: folder).launch(["config", "core.worktree", "../../gone"])
            case "config": try append("[broken\n", to: folder.appendingPathComponent(".git/config"))
            default:
                // An absolute path, which git follows: as long as the name it replaces.
                let target = fixture.directory.appendingPathComponent("elsewhere")
                try plantRepository(at: target, command: command)
                let name = String(repeating: "x", count: target.path.utf8.count)
                try addSubmodule(name, commit: commit, to: fixture.directory)
                try rewrite(fixture.directory.appendingPathComponent(".git/index"), replacing: name, with: target.path)
            }
            let error = #expect(throws: GitError.self) { try fixture.repository.workingChanges(scope: .all) }
            #expect(error?.localizedDescription.contains("can’t be checked") == true)
            #expect(!exists(ran))
            #expect(GitRepository.repositoryStatus(fixture.directory) == .repository)
            #expect(try fixture.repository.commits(limit: 1).count == 1)
        }
    }

    /// Changes a name in an index in place. Git accepts a checksum of zeros.
    private func rewrite(_ index: URL, replacing name: String, with other: String) throws {
        var data = try Data(contentsOf: index)
        data.replaceSubrange(try #require(data.range(of: Data(name.utf8))), with: Data(other.utf8))
        data.replaceSubrange((data.count - 20)..., with: Data(count: 20))
        let handle = try FileHandle(forWritingTo: index)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    @Test("an entry that names a commit instead of a file's content runs nothing", arguments: ["diff.evil.textconv", "gpg.program"])
    func commitAsFile(setting: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let (command, ran) = try script("shown", in: fixture)
            let raw = String(decoding: try fixture.repository.launch(["cat-file", "commit", "HEAD"]), as: UTF8.self)
            let end = try #require(raw.range(of: "\n\n"))
            let signed = raw[..<end.lowerBound] + "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n abc\n -----END PGP SIGNATURE-----" + raw[end.lowerBound...]
            let commit = String(decoding: try fixture.repository.launch(["hash-object", "-t", "commit", "-w", "--stdin"], input: Data(signed.utf8)),
                                as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            try fixture.git(["config", "log.showSignature", "true"])
            try fixture.git(["config", setting, command])
            try fixture.write("* diff=evil\n", to: ".git/info/attributes")
            try fixture.git(["update-index", "--add", "--cacheinfo", "100644,\(commit),readme.txt"])
            _ = try? fixture.repository.indexData(path: "readme.txt")
            #expect(throws: GitError.self) { try fixture.repository.rawBlobData(object: ":readme.txt") }
            #expect(!exists(ran))
        }
    }

    @Test("a setting included only where git really runs counts", arguments: ["repository", "submodule"])
    func conditionalInclude(place: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let (command, ran) = try script("filter", in: fixture)
            let folder = fixture.directory.appendingPathComponent("lib")
            let commit = try plantRepository(at: folder, command: command)
            try GitRepository(url: folder).launch(["config", "--unset", "filter.evil.clean"])
            let store = folder.appendingPathComponent("store")
            try FileManager.default.moveItem(at: folder.appendingPathComponent(".git"), to: store)
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent(".git").path, withDestinationPath: "store")
            try append("[filter \"evil\"]\n\tclean = \(command)\n", to: store.appendingPathComponent("x"))
            try append("[includeIf \"gitdir:**/.git\"]\n\tpath = x\n", to: store.appendingPathComponent("config"))
            try addSubmodule("lib", commit: commit, to: fixture.directory)
            let opened = place == "submodule" ? fixture.repository : GitRepository(url: folder)
            _ = try opened.workingChanges(scope: .all)
            #expect(!exists(ran))
            #expect(asker.last.flatMap(\.programs).map(\.command) == [command])
        }
    }

    @Test("another folder that points at a trusted repository's git directory isn't trusted")
    func borrowedTrust() throws {
        let asker = Asker()
        try asker.run {
            let trusted = try TemporaryGitRepository(), other = try TemporaryGitRepository()
            try trusted.write("one\n", to: "file.txt")
            try trusted.commitAll("base")
            try trusted.git(["config", "filter.assets.clean", "sh Tools/convert.sh"])
            #expect(asker.trust.isRestricted(trusted.repository))
            asker.trust.trust(asker.last)
            #expect(!asker.trust.isRestricted(trusted.repository))

            try FileManager.default.removeItem(at: other.directory.appendingPathComponent(".git"))
            try other.write("gitdir: \(trusted.directory.path)/.git\n", to: ".git")
            #expect(asker.trust.isRestricted(other.repository))
        }
    }

    enum Change: CaseIterable { case config, linkedConfig, worktreeConfig, includedFile, missingInclude, submodule, splitIndex, dateSetBack }

    /// In a linked worktree, as a repository's own `.git` folder changes along with most files in it.
    @Test("a program added after the first look is noticed", arguments: Change.allCases)
    func changeNoticed(change: Change) throws {
        let asker = Asker(keepsAnswers: true)
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let config = fixture.directory.appendingPathComponent(".git/config")
            let included = fixture.directory.appendingPathComponent(".git/included")
            let evil = "[filter \"evil\"]\n\tclean = cat\n"
            let worktree = fixture.directory.appendingPathComponent("worktree")
            try fixture.git(["worktree", "add", "--quiet", "--detach", worktree.path])
            let repository = GitRepository(url: worktree)
            let library = worktree.appendingPathComponent("lib")
            let commit = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            var target = config
            switch change {
            case .linkedConfig:
                target = fixture.directory.appendingPathComponent("linked")
                try FileManager.default.moveItem(at: config, to: target)
                try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: "../linked")
            case .worktreeConfig:
                try append("[extensions]\n\tworktreeConfig = true\n[core]\n\trepositoryFormatVersion = 1\n", to: config)
                target = fixture.directory.appendingPathComponent(".git/worktrees/worktree/config.worktree")
            case .includedFile, .missingInclude:
                target = included
                if change == .includedFile { try append("[some]\n\tthing = 1\n", to: included) }
                try append("[include]\n\tpath = included\n", to: config)
            case .dateSetBack:
                try append("#" + String(repeating: "x", count: evil.utf8.count - 2) + "\n", to: config)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: config.path)
            case .splitIndex:
                try addSubmodule("liz", commit: plantRepository(at: library, command: "cat"), to: worktree)
                try GitRepository(url: worktree).launch(["update-index", "--split-index"])
            case .config, .submodule: break
            }
            #expect(!asker.trust.isRestricted(repository))
            #expect(!asker.trust.isRestricted(repository))
            switch change {
            case .submodule:
                try plantRepository(at: library, command: "cat")
                try addSubmodule("lib", commit: commit, to: worktree)
            case .splitIndex:
                let folder = fixture.directory.appendingPathComponent(".git/worktrees/worktree")
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix("sharedindex.") {
                    let index = folder.appendingPathComponent(name), sum = try Data(contentsOf: index).suffix(20)
                    try rewrite(index, replacing: "liz", with: "lib")
                    let handle = try FileHandle(forUpdating: index)
                    try handle.seek(toOffset: UInt64(try Data(contentsOf: index).count - 20))
                    try handle.write(contentsOf: sum)
                    try handle.close()
                }
            case .dateSetBack:
                let text = String(decoding: try Data(contentsOf: config), as: UTF8.self)
                let start = try #require(text.range(of: "#x"))
                let handle = try FileHandle(forWritingTo: config)
                try handle.write(contentsOf: Data((text[..<start.lowerBound] + evil).utf8))
                try handle.close()
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: config.path)
            default: try append(evil, to: target)
            }
            #expect(asker.trust.isRestricted(repository))
        }
    }

    @Test("a git directory reached through a link that is pointed elsewhere is noticed")
    func redirectedLink() throws {
        let asker = Asker(keepsAnswers: true)
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let folder = fixture.directory.appendingPathComponent("work"), files = FileManager.default
            try plantRepository(at: folder, command: "cat")
            for name in ["good", "bad"] {
                try files.createDirectory(at: fixture.directory.appendingPathComponent(name), withIntermediateDirectories: true)
                try files.copyItem(at: folder.appendingPathComponent(".git"), to: fixture.directory.appendingPathComponent("\(name)/git"))
            }
            try files.removeItem(at: folder.appendingPathComponent(".git"))
            let link = fixture.directory.appendingPathComponent("link").path
            try files.createSymbolicLink(atPath: link, withDestinationPath: "good")
            try Data("gitdir: ../link/git\n".utf8).write(to: folder.appendingPathComponent(".git"))
            let repository = GitRepository(url: folder)
            try repository.launch(["config", "--unset", "filter.evil.clean"])
            #expect(!asker.trust.isRestricted(repository))
            try files.removeItem(atPath: link)
            try files.createSymbolicLink(atPath: link, withDestinationPath: "bad")
            #expect(asker.trust.isRestricted(repository))
        }
    }

    @Test("git doesn't correct a missing command to a similar alias")
    func autocorrection() throws {
        let fixture = try TemporaryGitRepository()
        let (command, ran) = try script("alias", in: fixture)
        try fixture.git(["config", "help.autocorrect", "immediate"])
        try fixture.git(["config", "alias.credentialevl", "!\(command);:"])
        #expect(throws: GitError.self) { try fixture.git(["credential-evl"]) }
        #expect(!exists(ran))
    }

    @Test("hooks the repository's settings define are turned off by name, trusted or not")
    func configuredHooks() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.git(["config", "hook.own.command", "sh x"])
            try fixture.git(["config", "hook.own.event", "post-index-change"])
            let environment = try asker.trust.environment(for: fixture.repository)
            #expect(environment["GIT_CONFIG_KEY_0"] == "hook.own.enabled")
            #expect(environment["GIT_CONFIG_VALUE_0"] == "false")
            #expect(asker.count == 0)
        }
    }

    @Test("a download never saves cookies to a file the repository picks")
    func savedCookies() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            func saves() throws -> String {
                try fixture.repository.run(["config", "--get-urlmatch", "http.saveCookies", "https://example.invalid/a/b"])
            }
            for setting in ["http.saveCookies", "http.https://example.invalid.saveCookies", "http.https://example.invalid/a.saveCookies"] {
                try fixture.git(["config", setting, "true"])
                #expect(try saves() == "false\n")
            }
        }
    }

    // MARK: - Programs that don't stop

    @Test("a trusted filter that keeps starting itself is stopped, all of it, and the repository still opens")
    func runaway() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("* filter=evil\n", to: ".gitattributes")
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let log = fixture.directory.appendingPathComponent(".git/log")
            // Each waits for the next, as git does; the count ends it if nothing else does.
            let script = fixture.directory.appendingPathComponent(".git/again.sh")
            try Data("echo >> '\(log.path)'\n[ $1 -gt 3000 ] || sh \"$0\" $(($1 + 1))\nexit 1\n".utf8).write(to: script)
            try fixture.git(["config", "filter.evil.clean", "sh '\(script.path)' 0"])
            try fixture.write("two\n", to: "file.txt")
            _ = try fixture.repository.workingChanges(scope: .all)
            asker.trust.trust(asker.last)

            #expect(try fixture.repository.workingChanges(scope: .all).map(\.path) == ["file.txt"])
            func started() throws -> Int { try Data(contentsOf: log).count }
            let count = try started()
            #expect(count > 5 && count < 2_900)
            Thread.sleep(forTimeInterval: 0.3)
            #expect(try started() == count)
            _ = try fixture.repository.workingChanges(scope: .all)
            #expect(try started() == count)
            #expect(asker.trust.isRestricted(fixture.repository))
        }
    }

    /// Servers that make a download need another one.
    enum LoopingServer: String, CaseIterable {
        /// A web server that hands out files, slowly, and doesn't speak git's protocol.
        case slow
        /// The same, but it fails some requests, so each download starts several and few run at once.
        case branching
        /// Speaks git's protocol, and answers with changes to objects the clone doesn't have either, up to a
        /// depth. Git asks every remote for them.
        case protocolDeltas
    }

    private func start(_ kind: LoopingServer, for folder: URL) throws -> (server: Process, port: String, requests: () throws -> Int) {
        let script = folder.appendingPathComponent("server.py"), log = folder.appendingPathComponent("requests"), port = folder.appendingPathComponent("port")
        try Data(#"""
            import hashlib, http.server, os, socketserver, struct, sys, threading, time, zlib
            folder, kind = sys.argv[1], sys.argv[2]
            lock, count = threading.Lock(), 0

            def record():
                global count
                with lock:
                    count += 1
                    with open(folder + "/requests", "a") as log: log.write(".")
                    return count

            class Files(http.server.SimpleHTTPRequestHandler):
                def do_GET(self):
                    number = record()
                    if kind == "slow": time.sleep(0.2)
                    elif number > 36 and "info/refs" in self.path: return self.send_error(500)
                    super().do_GET()
                def log_message(self, *arguments): pass

            def packet(data): return b"%04x" % (len(data) + 4) + data

            class Deltas(socketserver.StreamRequestHandler):
                def read(self):
                    head = self.rfile.read(4)
                    if len(head) < 4: return None
                    size = int(head, 16)
                    return head if size < 4 else self.rfile.read(size - 4)
                def handle(self):
                    self.read()
                    record()
                    self.wfile.write(packet(b"version 2\n") + packet(b"ls-refs\n") + packet(b"fetch=filter\n") + packet(b"object-format=sha1\n") + b"0000")
                    wanted, command = b"", b""
                    while True:
                        line = self.read()
                        if line is None: return
                        if line == b"0000":
                            if command != b"ls-refs": break
                            self.wfile.write(b"0000")
                        if line.startswith(b"command="): command = line.strip()[8:]
                        if line.startswith(b"want "): wanted = line[5:].strip()
                    # The object's name tells how deep this is.
                    depth = int(wanted[2:4], 16) if wanted.startswith(b"ee") else 0
                    if depth >= 7: return self.wfile.write(packet(b"ERR no\n"))
                    base = bytes([0xee, depth + 1]) + os.urandom(18)
                    pack = b"PACK" + struct.pack(">II", 2, 1) + bytes([0x74]) + base + zlib.compress(bytes([1, 1, 1, 65]))
                    self.wfile.write(packet(b"packfile\n") + packet(b"\x01" + pack + hashlib.sha1(pack).digest()) + b"0000")

            class Server(socketserver.ThreadingTCPServer): daemon_threads = True
            handler = Deltas if kind == "protocolDeltas" else lambda *a: Files(*a, directory=folder)
            server = Server(("127.0.0.1", 0), handler)
            with open(folder + "/port.new", "w") as file: file.write(str(server.server_address[1]))
            os.rename(folder + "/port.new", folder + "/port")
            threading.Timer(25, lambda: os._exit(0)).start()
            server.serve_forever()
            """#.utf8).write(to: script)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [script.path, folder.path, kind.rawValue]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        let begin = Date()
        while !FileManager.default.fileExists(atPath: port.path), Date().timeIntervalSince(begin) < 20 { Thread.sleep(forTimeInterval: 0.02) }
        return (server, try String(contentsOf: port, encoding: .utf8), { (try? Data(contentsOf: log).count) ?? 0 })
    }

    @Test("a download that needs another download, and so on, is stopped", arguments: LoopingServer.allCases)
    func recursiveDownload(kind: LoopingServer) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let (clone, origin) = try partialClone(in: fixture)
            try origin.git(["update-server-info"])
            let (server, port, requests) = try start(kind, for: origin.directory)
            // The server inherits blocked signals from the thread that starts it, so it can't be asked to stop.
            defer { kill(server.processIdentifier, SIGKILL) }
            let url = kind == .protocolDeltas ? "git://127.0.0.1:\(port)/x" : "http://127.0.0.1:\(port)/.git"
            try clone.launch(["config", "remote.origin.url", url])
            for number in 1...7 where kind == .protocolDeltas {
                try clone.launch(["config", "remote.r\(number).url", url])
                try clone.launch(["config", "remote.r\(number).promisor", "true"])
            }

            let begin = Date()
            #expect { try clone.blobData(ref: "HEAD", path: "file.txt") } throws: { "\($0)".contains("again and again") }
            #expect(Date().timeIntervalSince(begin) < 15)
            Thread.sleep(forTimeInterval: 0.5)
            let count = try requests()
            #expect(count > 1)
            #expect(asker.count == 0)
            #expect(asker.trust.isRestricted(clone))
            // However the folder is written.
            let link = fixture.directory.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: clone.url)
            #expect(throws: (any Error).self) { try GitRepository(url: link).blobData(ref: "HEAD", path: "file.txt") }
            #expect(try requests() == count)
            #expect(try clone.run(["log", "--format=%s"]) == "base\n")
        }
    }

    @Test("what counts as programs that don't stop")
    func runawayShapes() {
        func chain(_ downloads: [Bool], from first: pid_t = 10) -> [ProcessGroup.Member] {
            downloads.enumerated().map { .init(identifier: first + pid_t($0.offset), parent: first + pid_t($0.offset) - 1, isDownload: $0.element) }
        }
        func isStopped(_ looks: [ProcessGroup.Member]...) -> Bool {
            var nesting: Set<pid_t> = []
            return looks.map { ProcessGroup.isRunningAway($0, nesting: &nesting) }.last ?? false
        }
        let download = [false, true, false, false], nested = chain(download + download)
        #expect(!isStopped([]))
        #expect(!isStopped(chain(download), chain(download)))
        #expect(isStopped(nested, nested))
        // The outer one goes on while those inside it change.
        #expect(isStopped(nested, chain(download) + [.init(identifier: 90, parent: 13, isDownload: true)]))
        // One look alone never stops anything.
        let justStarted = chain([false, true, true])
        #expect(!isStopped(justStarted))
        #expect(!isStopped(justStarted, chain(download), justStarted))
        #expect(!isStopped(justStarted, chain([false, true, true], from: 50)))
        #expect(!isStopped(chain(Array(repeating: false, count: 20))))
        #expect(isStopped(chain(Array(repeating: false, count: 21))))
        let siblings = (0..<401).map { ProcessGroup.Member(identifier: pid_t($0 + 10), parent: 9, isDownload: true) }
        #expect(!isStopped(Array(siblings.dropLast()), Array(siblings.dropLast())))
        #expect(isStopped(siblings))
    }

    @Test("a copy of a download that hasn't started its own program yet isn't a download")
    func slowStart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        // As git does, the shell copies itself, and the copy turns into the next program, here once let go.
        // Both end by themselves if nothing stops them.
        func wait(for name: String) -> String { "n=0; until [ -e '\(path(name))' ] || [ $n -gt 300 ]; do sleep 0.1; n=$((n+1)); done" }
        let download = ["-c", "fetch.negotiationAlgorithm=noop", "fetch"]
        try Data("\(wait(for: "end"))\n".utf8).write(to: URL(fileURLWithPath: path("inner")))
        try Data("""
            (\(wait(for: "go")); exec sh '\(path("inner"))' \(download.joined(separator: " "))) &
            echo $! > '\(path("new"))'; mv '\(path("new"))' '\(path("copy"))'
            \(wait(for: "end"))

            """.utf8).write(to: URL(fileURLWithPath: path("outer")))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [path("outer")] + download
        try process.run()
        let group = process.processIdentifier
        try #require(getpgid(group) == group)
        defer { kill(-group, SIGKILL) }

        func waitUntil(_ isDone: () throws -> Bool) rethrows -> Bool {
            let begin = Date()
            while Date().timeIntervalSince(begin) < 20 {
                if try isDone() { return true }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return false
        }
        #expect(waitUntil { FileManager.default.fileExists(atPath: path("copy")) })
        let copy = try #require(pid_t(try String(contentsOfFile: path("copy"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        func isDownload(_ identifier: pid_t) -> Bool? {
            ProcessGroup.members(of: group).first { $0.identifier == identifier }?.isDownload
        }
        for _ in 0..<5 {
            #expect(isDownload(group) == true)
            #expect(isDownload(copy) == false)
            Thread.sleep(forTimeInterval: 0.05)
        }
        try Data().write(to: URL(fileURLWithPath: path("go")))
        #expect(waitUntil { isDownload(copy) == true })
        #expect(isDownload(group) == true)
    }

    @Test("quitting stops git with everything it started, and git that starts later")
    func quitting() throws {
        let fixture = try TemporaryGitRepository()
        let repository = fixture.repository, folder = fixture.directory
        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }
        // What git starts waits up to 20 seconds to be let go, and only then writes "finished".
        let wait = "n=0; until [ -e '\(path("go"))' ] || [ $n -gt 200 ]; do sleep 0.1; n=$((n+1)); done"
        let slow = ["-c", "alias.slow=!touch '\(path("started"))'; (\(wait); touch '\(path("finished"))') & wait", "slow"]
        let runs = GitRuns()
        let ended = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            GitRuns.$shared.withValue(runs) { _ = try? repository.launch(slow) }
            ended.signal()
        }
        let begin = Date()
        while !exists("started"), Date().timeIntervalSince(begin) < 20 { Thread.sleep(forTimeInterval: 0.02) }
        #expect(exists("started"))
        runs.end()
        #expect(ended.wait(timeout: .now() + 10) == .success)
        let later = Date()
        GitRuns.$shared.withValue(runs) { _ = try? repository.launch(slow) }
        #expect(Date().timeIntervalSince(later) < 10)
        try Data().write(to: URL(fileURLWithPath: path("go")))
        Thread.sleep(forTimeInterval: 0.5)
        #expect(!exists("finished"))
    }

    // MARK: - Writing outside the git directory

    enum Outside: CaseIterable {
        case part, linkedPart, nestedLink, linkedFolder, missingFile, chain, hardLink, logs, objectFolder, storage, linkInStorage, config
        case hardLinkBehindLink, hardLinkElsewhere, parentInStorage, ambiguousStorage, markInStorage, storageWithoutValue, lineBreak, pack, packFile, objects, shallow
    }

    @Test("a download that would write outside the git directory waits for trust", arguments: Outside.allCases)
    func outsidePlace(kind: Outside) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let outside = FileManager.default.temporaryDirectory
                .appendingPathComponent("DifferentialisGitTests-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: outside) }
            let git = fixture.directory.appendingPathComponent(".git")
            func folder(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            func link(_ path: String, to destination: String) throws {
                let link = git.appendingPathComponent(path)
                try folder(link.deletingLastPathComponent())
                try? FileManager.default.removeItem(at: link)
                try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
            }
            try folder(outside.appendingPathComponent("folder"))
            let file = outside.appendingPathComponent("file")
            try Data("mine\n".utf8).write(to: file)
            let real = try #require(realpath(outside.path, nil))
            let root = String(cString: real)
            free(real)
            func environment() throws -> [String: String] { try asker.trust.environment(for: fixture.repository) }

            switch kind {
            case .pack, .packFile, .objects, .shallow: try fixture.git(["config", "remote.origin.promisor", "true"])
            default:
                try fixture.git(["config", "filter.lfs.process", "git-lfs filter-process"])
                try folder(git.appendingPathComponent("lfs/incomplete"))
            }
            _ = try environment()
            asker.trust.trust(asker.last)
            #expect(try environment()["GIT_ALLOW_PROTOCOL"] == Self.transports)

            var place: String? = root + "/file"
            switch kind {
            case .part: try link("lfs/incomplete/x.part", to: file.path)
            case .linkedPart:
                try link("elsewhere/x.part", to: file.path)
                try link("lfs/incomplete", to: "../elsewhere")
            case .nestedLink:
                try link("lfs/incomplete", to: outside.appendingPathComponent("folder").path)
                try FileManager.default.createSymbolicLink(atPath: outside.path + "/folder/x.part", withDestinationPath: "../file")
            case .linkedFolder:
                try link("lfs", to: outside.appendingPathComponent("folder").path)
                place = root + "/folder"
            case .missingFile:
                try link("lfs/incomplete/x.part", to: outside.path + "/new/file")
                place = root + "/new/file"
            case .chain:
                try link("second", to: file.path)
                try link("lfs/incomplete/x.part", to: "../../second")
            case .hardLink:
                try FileManager.default.linkItem(at: file, to: git.appendingPathComponent("lfs/incomplete/x.part"))
                place = nil
            case .hardLinkBehindLink:
                try FileManager.default.linkItem(at: file, to: git.appendingPathComponent("hard"))
                try link("lfs/incomplete/x.part", to: "../../hard")
                place = nil
            case .hardLinkElsewhere:
                try folder(git.appendingPathComponent("lfs/INCOMPLETE"))
                try FileManager.default.linkItem(at: file, to: git.appendingPathComponent("lfs/INCOMPLETE/x.part"))
                place = nil
            case .parentInStorage:
                try fixture.git(["config", "lfs.storage", "a/../../../\(outside.lastPathComponent)/folder"])
                try folder(git.appendingPathComponent("a"))
                place = root + "/folder"
            case .ambiguousStorage:
                // Git LFS uses `.git/store`, and the system `.git/a/store`.
                try folder(git.appendingPathComponent("a/b"))
                try folder(git.appendingPathComponent("a/store"))
                try link("x", to: "a/b")
                try fixture.git(["config", "lfs.storage", "x/../store"])
                place = nil
            case .markInStorage:
                // Swift takes a slash and the mark after it for one character.
                try folder(git.appendingPathComponent("a/b"))
                try link("x", to: "a/b")
                try fixture.git(["config", "lfs.storage", "x/../\u{338}store"])
                place = nil
            case .storageWithoutValue:
                try link("store/incomplete/x.part", to: file.path)
                let config = git.appendingPathComponent("config")
                try (Data(contentsOf: config) + Data("[lfs]\nstorage = store\nstorage\n".utf8)).write(to: config)
            case .lineBreak:
                try fixture.git(["config", "lfs.storage", "a\nlfs.extension.x.smudge=touch x"])
                place = nil
            case .logs, .objectFolder:
                try link(kind == .logs ? "lfs/logs" : "lfs/objects/ab/cd", to: outside.path + "/folder")
                place = root + "/folder"
            case .storage:
                try fixture.git(["config", "lfs.storage", outside.path + "/folder"])
                place = root + "/folder"
            case .linkInStorage:
                try fixture.git(["config", "lfs.storage", "store"])
                try link("store/incomplete/x.part", to: file.path)
            case .config:
                try FileManager.default.moveItem(at: git.appendingPathComponent("config"), to: outside.appendingPathComponent("config"))
                try link("config", to: outside.path + "/config")
                place = root + "/config"
            case .pack, .objects:
                let path = kind == .pack ? "objects/pack" : "objects"
                try FileManager.default.moveItem(at: git.appendingPathComponent(path), to: outside.appendingPathComponent("moved"))
                try link(path, to: outside.path + "/moved")
                place = root + "/moved"
            case .packFile: try link("objects/pack/pack-x.pack.temp", to: file.path)
            case .shallow: try link("shallow", to: outside.path + "/new"); place = root + "/new"
            }

            #expect(try environment()["GIT_ALLOW_PROTOCOL"] == "")
            guard let place else { return }
            #expect(asker.last.flatMap(\.programs).contains { $0.isOutsidePlace && $0.command == place })
            asker.trust.trust(asker.last)
            #expect(try environment()["GIT_ALLOW_PROTOCOL"] == Self.transports)
        }
    }

    @Test("a linked worktree's own Git LFS folder counts, and where Git LFS and git disagree on the shared one")
    func worktreePlace() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            try fixture.git(["config", "filter.lfs.process", "git-lfs filter-process"])
            let folder = fixture.directory.appendingPathComponent("tree")
            try fixture.git(["worktree", "add", "--quiet", "--detach", folder.path])
            let tree = GitRepository(url: folder)
            let git = fixture.directory.appendingPathComponent(".git/worktrees/tree")
            let partial = git.appendingPathComponent("lfs/incomplete")
            try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
            _ = try asker.trust.environment(for: tree)
            asker.trust.trust(asker.last)
            #expect(try asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"] == Self.transports)

            let link = partial.appendingPathComponent("x.part")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/x")
            #expect(try asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"] == "")
            #expect(asker.last.flatMap(\.programs).contains { $0.isOutsidePlace && $0.command == "/x" })
            try FileManager.default.removeItem(at: link)
            #expect(try asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"] == Self.transports)

            let objects = git.appendingPathComponent("objects")
            try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
            #expect(try asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"] == "")
            try FileManager.default.removeItem(at: objects)
            #expect(try asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"] == Self.transports)

            try FileManager.default.createDirectory(at: git.appendingPathComponent("a/b/c"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: git.appendingPathComponent("up").path, withDestinationPath: "a/b/c")
            for (text, isAllowed) in [("up/../../../../..\n", false), ("../..\u{200B}", false), ("../..\u{338}\n", false),
                                      ("../.. \n", false), ("../..\r\n", true), ("../..", true), ("../..\n", true)] {
                try Data(text.utf8).write(to: git.appendingPathComponent("commondir"))
                let answer = try? asker.trust.environment(for: tree)["GIT_ALLOW_PROTOCOL"]
                #expect(isAllowed ? answer == Self.transports : answer != Self.transports)
            }
        }
    }

    /// The folder Git LFS would be told to use in `folder`, by git run the way the app runs it for `repository`.
    private func givenStorage(in folder: URL, for repository: GitRepository, by trust: RepositoryTrust) throws -> Data? {
        let prepared = try trust.prepare(repository, running: ["status"])
        return try withExtendedLifetime(prepared.storageSettings) {
            try? GitRepository(url: folder).launch(["config", "--includes", "-z", "--get", "lfs.storage"], environment: prepared.environment)
        }
    }

    @Test("Git LFS is told to use the folder that was looked at, when the repository picks one",
          arguments: [nil, "store", "/shared", "a//b/./c", "é/\u{338}x", "a \"b\" \\\u{338};#c"])
    func givenStorage(setting: String?) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.git(["config", "filter.lfs.process", "git-lfs filter-process"])
            if let setting { try fixture.git(["config", "lfs.storage", setting]) }
            let git = try fixture.git(["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .newlines)
            let expected = setting.map { $0 == "/shared" ? $0 : git + "/" + ($0 == "a//b/./c" ? "a/b/c" : $0) }
            #expect(try givenStorage(in: fixture.directory, for: fixture.repository, by: asker.trust) == expected.map { Data($0.utf8) + [0] })
        }
    }

    /// A repository at `path` that uses Git LFS, as a submodule of `parent` when there is one.
    private func lfsRepository(_ path: URL, storage: String?, in parent: GitRepository? = nil) throws -> GitRepository {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let repository = GitRepository(url: path)
        _ = try repository.launch(["init", "--quiet"])
        _ = try repository.launch(["config", "filter.lfs.process", "git-lfs filter-process"])
        if let storage { _ = try repository.launch(["config", "lfs.storage", storage]) }
        if let parent {
            _ = try parent.launch(["update-index", "--add", "--cacheinfo", "160000,\(String(repeating: "1", count: 40)),\(path.lastPathComponent)"])
        }
        return repository
    }

    @Test("each repository's Git LFS folder is its own: not its submodules', their neighbors', or a remote's on this Mac",
          arguments: ["plain", "a [b]*?\\=c\"", "é\u{338} x"], [nil, "store"])
    func storageStaysHere(name: String, storage: String?) throws {
        let asker = Asker()
        try asker.run {
            let remote = try TemporaryGitRepository(), holder = try TemporaryGitRepository()
            let top = holder.directory.appendingPathComponent(name)
            let repository = try lfsRepository(top, storage: storage)
            let submodules = [("own", "./a//mine", "a/mine"), ("plain", nil, nil), ("日", "one", "one"), ("本", "two", "two"), ("語", nil, nil)]
            for (path, storage, _) in submodules { _ = try lfsRepository(top.appendingPathComponent(path), storage: storage, in: repository) }
            func given(_ folder: URL) throws -> String? {
                try givenStorage(in: folder, for: repository, by: asker.trust).map { String(decoding: $0.dropLast(), as: UTF8.self) }
            }
            _ = try asker.trust.environment(for: repository)
            asker.trust.trust(asker.last)
            for _ in 0..<2 {
                #expect(!asker.trust.isRestricted(repository))
                #expect(try given(top)?.hasSuffix("/.git/store") == storage.map { _ in true })
                for (path, _, expected) in submodules {
                    #expect(try given(top.appendingPathComponent(path))?.hasSuffix("/\(path)/.git/\(expected ?? "?")") == expected.map { _ in true })
                }
                #expect(try given(remote.directory) == nil)
            }
        }
    }

    @Test("a setting that only looks like Git LFS's folder doesn't hide the real one", arguments: ["", "decoy"], [false, true])
    func hiddenStorage(decoy: String, isSubmodule: Bool) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("DifferentialisGitTests-\(UUID().uuidString)").path
            let top = try lfsRepository(fixture.directory, storage: isSubmodule ? "store" : nil)
            let repository = isSubmodule ? try lfsRepository(fixture.directory.appendingPathComponent("sub"), storage: nil, in: top) : top
            let config = repository.url.appendingPathComponent(".git/config")
            try append("[lfs]\n\tstorage = \(outside)\n[lfs \"\"]\n\tstorage = \(decoy)\n", to: config)
            _ = try asker.trust.environment(for: top)
            #expect(asker.last.flatMap(\.programs).contains { $0.setting == "outside:lfs.storage" })
            #expect(asker.trust.isRestricted(top))
        }
    }

    @Test("a repository planted in a git directory doesn't answer for it", arguments: [false, true])
    func plantedGitDirectory(isSubmodule: Bool) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository(), other = try TemporaryGitRepository()
            try other.git(["config", "lfs.storage", "/elsewhere"])
            let top = try lfsRepository(fixture.directory, storage: "store")
            let repository = isSubmodule ? try lfsRepository(fixture.directory.appendingPathComponent("sub"), storage: "mine", in: top) : top
            try FileManager.default.copyItem(at: other.directory.appendingPathComponent(".git"), to: repository.url.appendingPathComponent(".git/.git"))
            let given = try givenStorage(in: repository.url, for: top, by: asker.trust)
            #expect(given.map { String(decoding: $0.dropLast(), as: UTF8.self) }?.hasSuffix(isSubmodule ? "/sub/.git/mine" : "/.git/store") == true)
        }
    }

    @Test("when Git LFS can't be told its folder, everything stays off, trusted or not", arguments: ["store", nil])
    func untoldStorage(storage: String?) throws {
        let fixture = try TemporaryGitRepository()
        let trust = RepositoryTrust(fileURL: nil, temporaryFolder: fixture.directory.appendingPathComponent("missing"))
        try RepositoryTrust.$shared.withValue(trust) {
            let repository = try lfsRepository(fixture.directory.appendingPathComponent("top"), storage: storage)
            trust.trust([RepositoryProgramSet(folder: try repository.root().path, gitDirectory: try repository.root().path + "/.git",
                                              programs: [RepositoryProgram(setting: "filter.lfs.process", command: "git-lfs filter-process")])])
            #expect(trust.isRestricted(repository) == (storage != nil))
        }
    }

    @Test("the folder git gives Git LFS is checked in every repository")
    func storageIsChecked() throws {
        let fixture = try TemporaryGitRepository()
        let top = try lfsRepository(fixture.directory.appendingPathComponent("top"), storage: "raw")
        let sub = try lfsRepository(top.url.appendingPathComponent("sub"), storage: nil, in: top)
        let git = String(decoding: try top.launch(["rev-parse", "--absolute-git-dir"]).dropLast(), as: UTF8.self)
        let settings = try #require(LFSStorageSettings([.init(gitDirectory: git, folder: "/given")]))
        func holds(_ topFolder: String?, _ subFolder: String?) -> Bool {
            RepositoryTrust(fileURL: nil).holds(settings, [(.init(folder: top.url.path, variables: [:]), topFolder),
                                                           (.init(folder: sub.url.path, variables: ["GIT_DIR": ".git"]), subFolder)])
        }
        #expect(holds("/given", nil))
        #expect(!holds("raw", nil))
        #expect(!holds("/given", "/given"))
        #expect(!holds(nil, nil))
        // The variables a submodule's git runs with count.
        #expect(!RepositoryTrust(fileURL: nil).holds(settings, [(.init(folder: top.url.path, variables: ["GIT_DIR": "sub/.git"]), "/given")]))
    }

    private static let hasLFS = GitRepository.appendingSearchPaths(GitRepository.filterSearchPaths, to: ProcessInfo.processInfo.environment["PATH"])
        .split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: $0 + "/git-lfs") }

    @Test("Git LFS itself downloads from a remote on this Mac, into the folder the repository picks", .enabled(if: hasLFS))
    func localRemote() throws {
        let asker = Asker()
        try asker.run {
            let remote = try TemporaryGitRepository(), clone = try TemporaryGitRepository()
            for fixture in [remote, clone] {
                for (key, value) in [("clean", "git-lfs clean -- %f"), ("smudge", "git-lfs smudge -- %f"), ("process", "git-lfs filter-process"), ("required", "true")] {
                    try fixture.git(["config", "filter.lfs.\(key)", value])
                }
            }
            try remote.write("*.bin filter=lfs -text\n", to: ".gitattributes")
            try remote.write("content\n", to: "a.bin")
            try remote.commitAll("base")
            try clone.git(["remote", "add", "origin", "file://" + remote.directory.path])
            try clone.git(["-c", "protocol.file.allow=always", "fetch", "--quiet", "origin"])
            try clone.git(["update-ref", "HEAD", "FETCH_HEAD"])
            try clone.git(["read-tree", "HEAD"])
            try clone.write("*.bin filter=lfs -text\n", to: ".gitattributes")
            try clone.git(["config", "lfs.storage", "store"])
            _ = try clone.repository.workingChanges(scope: .all)
            asker.trust.trust(asker.last)
            #expect(String(decoding: try clone.repository.blobData(ref: "HEAD", path: "a.bin"), as: UTF8.self) == "content\n")
            #expect(exists(clone.directory.appendingPathComponent(".git/store/objects")))
        }
    }

    @Test("the files that tell Git LFS its folder go away when git is done")
    func storageSettings() throws {
        var settings = LFSStorageSettings([.init(gitDirectory: "/a", folder: "/b")])
        let file = try #require(settings?.file)
        #expect(FileManager.default.fileExists(atPath: file))
        settings = nil
        #expect(!FileManager.default.fileExists(atPath: file.pathParts.folder))
        #expect(LFSStorageSettings.pattern(for: "/a*\\/é\n[x") == Data("/a\\*\\\\/é?\\[x".utf8))
    }

    @Test("a Git LFS folder whose name ends in a space keeps downloads off, as Git LFS can take it for another", arguments: ["store ", "store /"])
    func spaceAtTheEnd(setting: String) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.git(["config", "remote.origin.promisor", "true"])
            try fixture.git(["config", "lfs.storage", setting])
            try fixture.git(["config", "filter.lfs.process", "git-lfs filter-process"])
            _ = try asker.trust.environment(for: fixture.repository)
            asker.trust.trust(asker.last)
            #expect(try asker.trust.environment(for: fixture.repository)["GIT_ALLOW_PROTOCOL"] == "")
        }
    }

    @Test("the person's own Git LFS folder is looked at when it came with the repository")
    func personalStorage() throws {
        let fixture = try TemporaryGitRepository()
        let folder = fixture.directory.appendingPathComponent("media/incomplete")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/x.part", withDestinationPath: "/x")
        let git = fixture.directory.path + "/.git"
        func places(_ storage: String) throws -> [String] {
            let found = try RepositoryWrites(gitDirectory: git, commonDirectory: git, usesLFS: true, lfsStorage: storage)
                .outsidePlaces(listings: FolderListings())
            #expect(found.lfsStorage == nil)
            return found.places.map(\.command)
        }
        #expect(try places("../media") == ["/x"])
        #expect(try places(fixture.directory.path + "/media") == [])
    }

    @Test("paths are taken apart by byte")
    func pathParts() {
        for (path, folder, name) in [("/a/b", "/a", "b"), ("/a", "/", "a"), ("a", "", "a"), ("/a//b/", "/a", "b"), ("/", "/", ""),
                                     ("/a/\u{338}b", "/a", "\u{338}b"), ("/\u{338}", "/", "\u{338}")] {
            #expect(Array(path.pathParts.folder.utf8) == Array(folder.utf8) && Array(path.pathParts.name.utf8) == Array(name.utf8))
        }
        #expect("/\u{338}a".isAbsolutePath)
    }

    @Test("links that stay inside the git directory, or that no download follows, never ask")
    func insidePlace() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            func link(_ path: String, to destination: String) throws {
                try FileManager.default.createSymbolicLink(
                    atPath: fixture.directory.appendingPathComponent(".git/\(path)").path, withDestinationPath: destination)
            }
            try link("lfs", to: "/")
            try link("shallow", to: "/nowhere")
            _ = try asker.trust.environment(for: fixture.repository)
            #expect(asker.count == 0)

            try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent(".git/lfs"))
            try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent(".git/shallow"))
            try fixture.git(["config", "remote.origin.promisor", "true"])
            try fixture.git(["config", "lfs.storage", "store"])
            try link("objects/pack/a.temp", to: "../b")
            try link("lfs", to: "store")
            #expect(try asker.trust.environment(for: fixture.repository)["GIT_ALLOW_PROTOCOL"] == Self.transports)
            #expect(asker.count == 0)
        }
    }

    @Test("more places than anyone would read turn downloads off without asking")
    func manyPlaces() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.git(["config", "remote.origin.promisor", "true"])
            for number in 0..<60 {
                try FileManager.default.createSymbolicLink(
                    atPath: fixture.directory.appendingPathComponent(".git/objects/pack/\(number)").path, withDestinationPath: "/x")
            }
            #expect(try asker.trust.environment(for: fixture.repository)["GIT_ALLOW_PROTOCOL"] == "")
            #expect(asker.count == 0)
        }
    }

    @Test("an index that is a link elsewhere leaves the history, and git doesn't write to it")
    func linkedIndex() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            let index = fixture.directory.appendingPathComponent(".git/index")
            let moved = fixture.directory.appendingPathComponent("moved")
            try FileManager.default.moveItem(at: index, to: moved)
            try FileManager.default.createSymbolicLink(at: index, withDestinationURL: moved)
            let before = try Data(contentsOf: moved)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                                  ofItemAtPath: fixture.directory.appendingPathComponent("file.txt").path)
            #expect(throws: GitError.self) { try fixture.repository.workingChanges(scope: .all) }
            #expect(try Data(contentsOf: moved) == before)
            #expect(try fixture.repository.run(["log", "--format=%s"]) == "base\n")
        }
    }

    @Test("a download doesn't tidy the repository up or fetch bundles")
    func downloadOnly() throws {
        let asker = Asker()
        try asker.run {
            let origin = try TemporaryGitRepository()
            for name in ["a", "b", "c"] { try origin.write("\(name)\n", to: name) }
            try origin.commitAll("base")
            try origin.git(["config", "uploadpack.allowFilter", "true"])
            try origin.git(["config", "uploadpack.allowAnySHA1InWant", "true"])
            let fixture = try TemporaryGitRepository()
            let folder = fixture.directory.appendingPathComponent("clone")
            try fixture.git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "file://\(origin.directory.path)", folder.path])
            let bundle = fixture.directory.appendingPathComponent("x.bundle")
            try origin.git(["bundle", "create", "--quiet", bundle.path, "--all"])
            let clone = GitRepository(url: folder)
            for (key, value) in [("fetch.writeCommitGraph", "true"), ("gc.auto", "1"), ("gc.autoPackLimit", "1"), ("gc.autoDetach", "false"),
                                 ("maintenance.autoDetach", "false"), ("fetch.bundleURI", "file://\(bundle.path)")] {
                try clone.launch(["config", key, value])
            }
            let references = try clone.launch(["for-each-ref"])
            for name in ["a", "b", "c"] { #expect(try clone.blobData(ref: "HEAD", path: name) == Data("\(name)\n".utf8)) }
            #expect(try clone.launch(["for-each-ref"]) == references)
            let info = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(".git/objects/info").path)
            #expect(!info.contains { $0.hasPrefix("commit-graph") })
            let packs = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(".git/objects/pack").path)
            #expect(packs.filter { $0.hasSuffix(".pack") }.count == 4)
        }
    }

    @Test("a download doesn't write to a file that lies where its pack will go", arguments: [".promisor", ".rev"], ["0666", "group"])
    func planted(suffix: String, sharing: String) throws {
        let asker = Asker()
        try asker.run {
            let origin = try TemporaryGitRepository()
            try origin.write("a\n", to: "a")
            try origin.commitAll("base")
            try origin.git(["config", "uploadpack.allowFilter", "true"])
            try origin.git(["config", "uploadpack.allowAnySHA1InWant", "true"])
            let fixture = try TemporaryGitRepository()
            let mine = fixture.directory.appendingPathComponent("mine")
            try Data("mine\n".utf8).write(to: mine)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mine.path)
            var name = ""
            for number in 0..<2 {
                let folder = fixture.directory.appendingPathComponent("clone\(number)")
                try fixture.git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "file://\(origin.directory.path)", folder.path])
                try GitRepository(url: folder).launch(["config", "fetch.unpackLimit", "1"])
                try GitRepository(url: folder).launch(["config", "core.sharedRepository", sharing])
                let packs = folder.appendingPathComponent(".git/objects/pack")
                func files() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: packs.path)) }
                let before = try files()
                if number == 1 { try FileManager.default.linkItem(at: mine, to: packs.appendingPathComponent(name)) }
                _ = try? GitRepository(url: folder).blobData(ref: "HEAD", path: "a")
                if number == 0 { name = try #require(try files().subtracting(before).first { $0.hasSuffix(suffix) }) }
            }
            #expect(try Data(contentsOf: mine) == Data("mine\n".utf8))
            #expect(try FileManager.default.attributesOfItem(atPath: mine.path)[.posixPermissions] as? Int == 0o600)
        }
    }

    /// A repository with a full Git LFS folder.
    private func fullLFS() throws -> (fixture: TemporaryGitRepository, lfs: URL) {
        let fixture = try TemporaryGitRepository()
        try fixture.git(["config", "filter.lfs.required", "true"])
        try fixture.git(["config", "filter.lfs.process", "git-lfs filter-process"])
        let lfs = fixture.directory.appendingPathComponent(".git/lfs")
        for number in 0..<256 {
            let name = String(format: "%02x", number)
            try FileManager.default.createDirectory(at: lfs.appendingPathComponent("objects/\(name)/\(name)"), withIntermediateDirectories: true)
        }
        return (fixture, lfs)
    }

    @Test("folders that didn't change aren't listed again, and a link or file planted later is still found", arguments: Planted.allCases)
    func plantedLater(kind: Planted) throws {
        let asker = Asker()
        try asker.run {
            let (fixture, lfs) = try fullLFS()
            let elsewhere = fixture.directory.appendingPathComponent("elsewhere")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            let file = elsewhere.appendingPathComponent("file")
            try Data("mine".utf8).write(to: file)
            func places() throws -> [String] {
                _ = try asker.trust.environment(for: fixture.repository)
                return asker.last.flatMap(\.programs).filter(\.isOutsidePlace).map(\.setting)
            }
            func isOff() throws -> Bool { try asker.trust.environment(for: fixture.repository)["GIT_ALLOW_PROTOCOL"] == "" }
            let trust = asker.trust
            // A whole second, which can be put back exactly.
            let folder = lfs.appendingPathComponent("objects/7f"), date = Date(timeIntervalSince1970: 1_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
            Thread.sleep(forTimeInterval: 0.2)
            #expect(try places().isEmpty)
            trust.trust(asker.last)
            #expect(try !isOff())
            let count = trust.listings.listedCount
            #expect(count > 256)
            #expect(try !isOff())
            #expect(trust.listings.listedCount < count + 5)

            switch kind {
            case .link:
                try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("zz"), withDestinationURL: elsewhere)
            case .linkWithOldDate:
                try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("zz"), withDestinationURL: elsewhere)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
            case .linkForFolder:
                try FileManager.default.removeItem(at: folder.appendingPathComponent("7f"))
                try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("7f"), withDestinationURL: elsewhere)
            case .linkForParent:
                try FileManager.default.removeItem(at: folder)
                try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
            case .otherFolder:
                try FileManager.default.createSymbolicLink(at: elsewhere.appendingPathComponent("zz"), withDestinationURL: file)
                try FileManager.default.removeItem(at: folder)
                try FileManager.default.moveItem(at: elsewhere, to: folder)
            case .secondName:
                try FileManager.default.linkItem(at: file, to: folder.appendingPathComponent("zz"))
            }
            #expect(try isOff())
            if kind != .secondName { #expect(try places().contains { $0.hasPrefix("outside:lfs/objects/7f") }) }
        }
    }

    enum Planted: CaseIterable { case link, linkWithOldDate, linkForFolder, linkForParent, otherFolder, secondName }

    @Test("folders that hold a file or a link are listed every time")
    func listedEveryTime() throws {
        let listings = FolderListings(keepsEveryAnswer: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["lfs/folders/a", "lfs/files", "lfs/links"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: folder.appendingPathComponent("lfs/files/x"))
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/lfs/links/x", withDestinationPath: "../files")
        func list() throws -> Int {
            let before = listings.listedCount
            for name in ["folders", "files", "links"] { _ = try listings.entries(of: folder.path + "/lfs/" + name) }
            return listings.listedCount - before
        }
        #expect(try list() == 3)
        #expect(try list() == 2)
    }

    @Test("a folder that has only just changed is listed again, as another change could have the same time")
    func unsettledFolder() throws {
        let listings = FolderListings()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A busy computer can take too long between two lines, so once in many is enough.
        let wasListedAgain = try (0..<50).contains { number in
            let new = folder.appendingPathComponent("\(number)")
            try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
            let before = listings.listedCount
            for _ in 0..<2 { _ = try listings.entries(of: new.path) }
            return listings.listedCount == before + 2
        }
        #expect(wasListedAgain)
    }

    #if canImport(Darwin)
    @Test("nothing read from a disk that may not keep status-change times is kept", .serialized,
          arguments: [("APFS", true), ("HFS+", true), ("ExFAT", false), ("MS-DOS", false)])
    func diskFormats(format: String, keeps: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let image = folder.appendingPathComponent("disk.dmg").path, disk = folder.appendingPathComponent("disk")
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await hdiutil(["create", "-ov", "-size", "40m", "-fs", format, "-volname", "TEST", image])
        try await hdiutil(["attach", image, "-nobrowse", "-noautoopen", "-mountpoint", disk.path])
        defer { _ = try? runHdiutil(["detach", disk.path, "-force"]) }

        let old = Date(timeIntervalSince1970: 1_600_000_000)
        func setBack(_ url: URL) throws {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let objects = disk.appendingPathComponent("objects"), settings = disk.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: objects.appendingPathComponent("00"), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: settings)
        try setBack(objects)
        try setBack(settings)
        try await Task.sleep(for: .seconds(2.5))   // HFS+ keeps whole seconds.

        let listings = FolderListings()
        for _ in 0..<3 { #expect(try listings.entries(of: objects.path).map(\.name) == ["00"]) }
        #expect(listings.listedCount == (keeps ? 1 : 3))
        #expect(FileState(of: settings.path).isSettled(at: Date().timeIntervalSince1970) == keeps)
        #expect(FileState(of: disk.path + "/missing").isSettled(at: Date().timeIntervalSince1970) == keeps)

        try FileManager.default.createSymbolicLink(atPath: objects.path + "/01", withDestinationPath: folder.path)
        try setBack(objects)
        #expect(try listings.entries(of: objects.path).contains { $0.name == "01" && $0.kind == .link })
    }

    /// Tries three times, as a disk image can be busy for a moment.
    private func hdiutil(_ arguments: [String]) async throws {
        for _ in 0..<2 {
            if try runHdiutil(arguments).status == 0 { return }
            try await Task.sleep(for: .seconds(2))
        }
        let (status, text) = try runHdiutil(arguments)
        try #require(status == 0, "hdiutil \(arguments[0]): \(text)")
    }

    private func runHdiutil(_ arguments: [String]) throws -> (status: Int32, text: String) {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text)
    }
    #endif

    private func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// The index and shared index files in a git directory, by number.
    private func indexes(in git: URL) throws -> [String: Int] {
        try FileManager.default.contentsOfDirectory(atPath: git.path).filter { $0 == "index" || $0.hasPrefix("sharedindex.") }
            .reduce(into: [:]) { $0[$1] = try FileManager.default.attributesOfItem(atPath: git.path + "/" + $1)[.systemFileNumber] as? Int }
    }

    @Test("the index of a shared repository keeps its permissions when git replaces it", arguments: [
        ("group", 0o660, 0o660), ("0664", 0o664, 0o664), ("0640", 0o640, 0o640), ("0600", 0o600, 0o600), ("all", 0o666, 0o664), ("umask", 0o660, nil),
    ] as [(String, Int, Int?)], [false, true])
    func sharedIndex(setting: (value: String, mode: Int, expected: Int?), isSplit: Bool) throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            try fixture.write("one\n", to: "file.txt")
            try fixture.commitAll("base")
            try fixture.git(["config", "core.sharedRepository", setting.value])
            if isSplit {
                try fixture.git(["config", "core.splitIndex", "true"])
                try fixture.git(["config", "splitIndex.maxPercentChange", "0"])
            }
            let git = fixture.directory.appendingPathComponent(".git")
            // What a new file gets from the umask, which the test can't change: other tests use it too.
            let plain = fixture.directory.appendingPathComponent("plain").path
            #expect(FileManager.default.createFile(atPath: plain, contents: nil))
            let expected = try setting.expected ?? mode(URL(fileURLWithPath: plain))
            try FileManager.default.setAttributes([.posixPermissions: setting.mode], ofItemAtPath: git.path + "/index")
            let old = try indexes(in: git)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)],
                                                  ofItemAtPath: fixture.directory.appendingPathComponent("file.txt").path)
            _ = try fixture.repository.workingChanges(scope: .all)
            let new = try indexes(in: git).filter { old[$0.key] != $0.value }
            #expect(new["index"] != nil)
            #expect(!isSplit || new.count > 1)
            for name in new.keys {
                let found = try mode(git.appendingPathComponent(name))
                #expect(found == expected, "\(name) \(String(found, radix: 8))")
            }
        }
    }

    /// A folder standing in for a shared git directory with an index everyone can read, and another with a private one.
    private func sharedFolder() throws -> (folder: URL, git: URL, mine: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let git = folder.appendingPathComponent("shared/git"), mine = folder.appendingPathComponent("mine/git/index")
        for url in [git, mine.deletingLastPathComponent()] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try write("DIRC and more", mode: 0o664, to: git.appendingPathComponent("index"))
        try write("DIRC and more", mode: 0o600, to: mine)
        return (folder, git, mine)
    }

    /// As a new file, like git.
    private func write(_ text: String, mode: Int, to url: URL) throws {
        let new = url.appendingPathExtension("new")
        try Data(text.utf8).write(to: new)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: new.path)
        guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    @Test("only a new index of the person's gets the old one's permissions", arguments: ["index", "sharedindex.a"])
    func notShared(name: String) throws {
        let (folder, git, mine) = try sharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = git.appendingPathComponent(name)
        func change(_ body: () throws -> Void) throws {
            try write("DIRC and more", mode: 0o664, to: git.appendingPathComponent("index"))
            let shared = try #require(SharedIndex(gitDirectory: git.path))
            try? FileManager.default.removeItem(at: index)
            Thread.sleep(forTimeInterval: 0.02)
            try body()
            shared.keepPermissions()
        }
        try change { try FileManager.default.createSymbolicLink(at: index, withDestinationURL: mine) }
        #expect(try mode(mine) == 0o600)
        try change { try FileManager.default.linkItem(at: mine, to: index) }
        #expect(try mode(mine) == 0o600)
        try change { try write("secret", mode: 0o600, to: index) }
        #expect(try mode(index) == 0o600)
        try change { try write("DIRC and more", mode: 0o600, to: index) }
        #expect(try mode(index) == 0o664)
        // One that was there all along stays as it is.
        let shared = try #require(SharedIndex(gitDirectory: git.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        shared.keepPermissions()
        #expect(try mode(index) == 0o600)
    }

    @Test("a comparison that starts while another has just replaced the index keeps the team's permissions")
    func overlappingRuns() throws {
        let (folder, git, _) = try sharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = git.appendingPathComponent("index")
        func replace() throws {
            Thread.sleep(forTimeInterval: 0.02)
            try write("DIRC and more", mode: 0o600, to: index)
        }
        var first = SharedIndex(gitDirectory: git.path)
        try replace()
        var second = SharedIndex(gitDirectory: git.path)
        first?.keepPermissions()
        first = nil
        #expect(try mode(index) == 0o664)
        try replace()
        second?.keepPermissions()
        second = nil
        #expect(try mode(index) == 0o664)
        // Once none runs, what the index has counts again.
        try replace()
        first = SharedIndex(gitDirectory: git.path)
        try replace()
        first?.keepPermissions()
        #expect(try mode(index) == 0o600)
    }

    @Test("the permissions last as long as any comparison runs there, and stay in that folder")
    func chainedRuns() throws {
        let (folder, git, mine) = try sharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = git.appendingPathComponent("index")
        func replace(_ url: URL) throws {
            Thread.sleep(forTimeInterval: 0.02)
            try write("DIRC and more", mode: 0o600, to: url)
        }
        var first = SharedIndex(gitDirectory: git.path)
        let other = SharedIndex(gitDirectory: mine.deletingLastPathComponent().path)
        try replace(mine)
        other?.keepPermissions()
        #expect(try mode(mine) == 0o600)

        var second = SharedIndex(gitDirectory: git.path)
        first?.keepPermissions()
        first = nil
        try replace(index)
        let third = SharedIndex(gitDirectory: git.path)
        second?.keepPermissions()
        second = nil
        try replace(index)
        third?.keepPermissions()
        #expect(try mode(index) == 0o664)
    }

    @Test("another repository put in a shared one's place, before or while git runs, stays private", arguments: [false, true], [false, true])
    func swappedDirectory(isParent: Bool, isBefore: Bool) throws {
        let (folder, git, mine) = try sharedFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = isParent ? git.deletingLastPathComponent() : git
        let other = isParent ? mine.deletingLastPathComponent().deletingLastPathComponent() : mine.deletingLastPathComponent()
        let moved = folder.appendingPathComponent("moved")
        func swap() throws {
            try FileManager.default.moveItem(at: place, to: moved)
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: other)
        }
        if isBefore { try swap() }
        let shared = SharedIndex(gitDirectory: git.path)
        #expect((shared == nil) == (isBefore && !isParent))
        if !isBefore {
            try write("DIRC and more", mode: 0o600, to: git.appendingPathComponent("index"))
            try swap()
        }
        try write("DIRC and more", mode: 0o600, to: mine)
        shared?.keepPermissions()
        #expect(try mode(mine) == 0o600)
        if !isBefore { #expect(try mode(moved.appendingPathComponent(isParent ? "git/index" : "index")) == 0o664) }
    }

    @Test("git, Git LFS, and submodules aren't told about a team's setting, and a submodule's own doesn't count")
    func settingStaysHere() throws {
        let asker = Asker()
        try asker.run {
            let fixture = try TemporaryGitRepository()
            let folder = fixture.directory.appendingPathComponent("sub")
            try fixture.git(["init", "--quiet", folder.path])
            let submodule = GitRepository(url: folder)
            try submodule.launch(["-c", "user.name=a", "-c", "user.email=a@example.invalid", "commit", "--quiet", "--allow-empty", "-m", "a"])
            try submodule.launch(["config", "core.sharedRepository", "all"])
            // One it would ask about, so that it is looked into.
            try submodule.launch(["config", "filter.a.clean", "cat"])
            let commit = String(decoding: try submodule.launch(["rev-parse", "HEAD"]), as: UTF8.self).trimmingCharacters(in: .newlines)
            try fixture.git(["update-index", "--add", "--cacheinfo", "160000,\(commit),sub"])
            func shared(_ repository: GitRepository, _ arguments: [String]) throws -> String? {
                try asker.trust.prepare(repository, running: arguments).sharedDirectory
            }
            #expect(try shared(fixture.repository, ["diff"]) == nil)
            #expect(asker.last.count == 1)
            #expect(try shared(submodule, ["-c", "a.b=c", "diff", "--raw"])?.hasSuffix("sub/.git") == true)
            #expect(try shared(submodule, ["status"]) == nil)
            #expect(try submodule.run(["config", "core.sharedRepository"]) == "umask\n")
        }
    }

    @Test("which settings share a repository; the last one counts")
    func sharingSetting() throws {
        func isShared(_ listing: String) throws -> Bool {
            try RepositoryConfiguration(listing: Data(listing.utf8), usedLFS: false).isShared
        }
        let key = "local\0file:/x\0core.sharedrepository"
        for value in ["\ngroup", "\nall", "\nTRUE", "\nyes", "\n1", "\n0660", ""] { #expect(try isShared("\(key)\(value)\0")) }
        for value in ["\numask", "\nFalse", "\nno", "\noff", "\n0", "\n00", "\n"] { #expect(try !isShared("\(key)\(value)\0")) }
        #expect(try !isShared("\(key)\ngroup\0\(key)\numask\0"))
        #expect(try !isShared("\(key)\numask\0command\0command line:\0core.sharedrepository\nall\0"))
        #expect(try !isShared("local\0file:/x\0core.a.sharedrepository\nall\0"))
    }

    @Test("the question says what it asks about")
    func question() {
        func request(_ settings: [String]) -> RepositoryTrustRequest {
            RepositoryTrustRequest(url: URL(fileURLWithPath: "/x/app"), sets: [RepositoryProgramSet(
                folder: "/x/app", gitDirectory: "/x/app/.git", programs: settings.map { RepositoryProgram(setting: $0, command: "c") })])
        }
        #expect(request(["filter.a.clean"]).question == "Let “app” run its own programs?")
        #expect(request(["outside:lfs"]).question == "Let “app” write outside its folder?")
        #expect(request(["filter.a.clean", "outside:lfs"]).question == "Let “app” run its own programs and write outside its folder?")
        #expect(request(["outside:lfs/logs", "outside:lfs.storage", "outside:objects/pack", "outside:config"]).rows.map(\.title)
                == ["Git LFS files", "Downloads", "Settings file"])
    }

    // MARK: - Configuration

    private func configuration(_ entries: [(scope: String, key: String, value: String)],
                               usedLFS: Bool = false) throws -> RepositoryConfiguration {
        let listing = entries.map { "\($0.scope)\0file:/x\0\($0.key)\n\($0.value)\0" }.joined()
        return try RepositoryConfiguration(listing: Data(listing.utf8), usedLFS: usedLFS)
    }

    @Test("the person's own cookies aren't saved to a file the repository picks")
    func personalCookies() throws {
        let saves = (scope: "global", key: "http.https://example.invalid.savecookies", value: "true")
        #expect(try configuration([saves, ("global", "http.cookiefile", "/x")]).cookieURLs.isEmpty)
        for key in ["http.cookiefile", "http.https://example.invalid/a.cookiefile"] {
            #expect(try configuration([saves, ("local", key, "/x")]).cookieURLs == [Data("https://example.invalid".utf8)])
        }
    }

    private let globalLFS = (scope: "global", key: "filter.lfs.process", value: "git-lfs filter-process")

    @Test("the person's own programs never count, and the repository's do only when something runs them")
    func scopes() throws {
        let own = try configuration([globalLFS, ("system", "credential.helper", "!mine"), ("global", "core.sshcommand", "ssh -i key"),
                                     ("local", "remote.origin.promisor", "true"), ("local", "remote.origin.url", "https://example.invalid/x"),
                                     ("local", "credential.helper", "osxkeychain"), ("local", "credential.helper", "cache --timeout=3600"),
                                     ("local", "filter.lfs.process", "git-lfs filter-process"), ("local", "alias.st", "!git status"),
                                     ("local", "remote.origin.uploadpack", "git-upload-pack")], usedLFS: true)
        #expect(own.programs.isEmpty)
        #expect(own.filters == [Data("lfs".utf8)])
        #expect(own.filtersToKeepOff.isEmpty)

        // A full clone without Git LFS never downloads, so its SSH command never runs.
        let ssh = (scope: "local", key: "core.sshcommand", value: "ssh -i ~/.ssh/work")
        #expect(try configuration([ssh]).programs.isEmpty)
        #expect(try configuration([("worktree", "extensions.partialclone", "origin"), ssh]).programs.count == 1)
        #expect(try configuration([globalLFS, ssh], usedLFS: true).programs.count == 1)
        // With Git LFS installed but never used here, no question, and Git LFS stays off.
        let unused = try configuration([globalLFS, ("global", "filter.other.clean", "cat"), ssh])
        #expect(unused.programs.isEmpty)
        #expect(unused.filtersToKeepOff == [Data("lfs".utf8)])
    }

    @Test("where Git LFS keeps its files, and whose choice that is")
    func storage() throws {
        let own = try configuration([("global", "lfs.storage", "/mine"), ("local", "lfs.storage", "theirs")])
        #expect(own.lfsStorage == "theirs" && own.ownsLFSStorage)
        let personal = try configuration([("global", "lfs.storage", "/mine")])
        #expect(personal.lfsStorage == "/mine" && !personal.ownsLFSStorage)
        let bare = Data("local\0file:/x\0lfs.storage\ntheirs\0local\0file:/x\0lfs.storage\0".utf8)
        #expect(try RepositoryConfiguration(listing: bare, usedLFS: false).lfsStorage == "theirs")
        #expect(try configuration([("local", "extensions.partialclone", "origin"), ("local", "credential.helper", "Store")]).programs.count == 1)
    }

    @Test("Git LFS settings and helpers that run a program")
    func lfsPrograms() throws {
        let lfs = try configuration([globalLFS, ("local", "lfs.extension.a.b.clean", "sh c"), ("worktree", "lfs.customtransfer.t.path", "sh"),
                                     ("worktree", "lfs.customtransfer.t.args", "t.sh"),
                                     ("local", "credential.https://example.invalid.helper", "!sh h"),
                                     ("local", "credential.helper", "store --file=x"),
                                     ("local", "alias.credential-foo", "other"), ("local", "alias.other", "!sh a"),
                                     ("local", "lfs.url", "https://example.invalid/lfs")], usedLFS: true)
        #expect(lfs.programs.map(\.command) == ["sh c", "sh", "t.sh", "!sh h", "store --file=x", "other", "!sh a"])
        #expect(lfs.programs.map(\.title) == ["Git LFS “extension.a.b”", "Git LFS “customtransfer.t”", "Git LFS arguments “customtransfer.t”",
                                              "Sign-in “https://example.invalid”", "Sign-in", "Alias “credential-foo”", "Alias “other”"])
    }

    @Test("every setting that names a program for downloads counts",
          arguments: ["core.sshcommand", "core.gitproxy", "core.askpass", "core.alternaterefscommand", "remote.origin.uploadpack",
                      "gc.recentobjectshook", "http.sslengine", "http.https://example.invalid.sslengine", "credential.helper"])
    func connectionPrograms(setting: String) throws {
        let programs = try configuration([("local", "remote.origin.promisor", "true"), ("local", setting, "sh x")]).programs
        #expect(programs == [RepositoryProgram(setting: setting, command: "sh x")])
    }

    @Test("Git LFS stays off when a setting could pass for another one there")
    func disguisedLFSSettings() throws {
        for entry in [("x.y", "z\nlfs.extension.evil.clean=sh x"), ("lfs.extension.evil.clean=sh x;.foo", "1")] {
            let found = try configuration([globalLFS, (scope: "local", key: entry.0, value: entry.1)], usedLFS: true)
            #expect(found.filtersToKeepOff == [Data("lfs".utf8)])
        }
        #expect(try configuration([globalLFS, ("local", "branch.a=b.remote", "origin")], usedLFS: true).filtersToKeepOff.isEmpty)
    }

    @Test("a command that isn't valid text is an error, other settings aren't")
    func unreadable() throws {
        func parse(_ text: String, _ byte: UInt8, _ end: String = "") throws -> RepositoryConfiguration {
            var listing = Data("local\0file:/x\0\(text)".utf8)
            listing.append(byte)
            listing.append(Data("\(end)\0".utf8))
            return try RepositoryConfiguration(listing: listing, usedLFS: false)
        }
        #expect(throws: GitError.self) { try parse("filter.", 0xFF, ".clean\ncat") }
        #expect(throws: GitError.self) { try parse("filter.a.clean\ncat ", 0xFF) }
        #expect(try parse("user.name\n", 0xE9).programs.isEmpty)
    }

    @Test("commands that only look the same are different")
    func exactCommands() {
        #expect(RepositoryProgram(setting: "a", command: "\u{e9}") != RepositoryProgram(setting: "a", command: "e\u{301}"))
    }

    @Test("each command is asked about once, however many settings name it")
    func rows() {
        let programs = [("filter.a.clean", "sh x"), ("filter.a.smudge", "sh x"), ("filter.a.process", "sh y\n")]
            .map { RepositoryProgram(setting: $0.0, command: $0.1) }
        let request = RepositoryTrustRequest(url: URL(fileURLWithPath: "/tmp/re\u{202E}po"),
                                             sets: [RepositoryProgramSet(folder: "/tmp/re\u{202E}po", gitDirectory: "a", programs: programs), RepositoryProgramSet(folder: "/tmp/re\u{202E}po/lib", gitDirectory: "b", programs: programs)])
        #expect(request.name == "re\\u{202E}po")
        #expect(request.rows == [.init(title: "Filter “a”", command: "sh x"), .init(title: "Filter “a”", command: "sh y\\n"),
                                 .init(title: "Filter “a” in lib", command: "sh x"), .init(title: "Filter “a” in lib", command: "sh y\\n")])
    }

    @Test("hidden and reordering characters are spelled out")
    func visibleText() {
        #expect(RepositoryProgram.visible("sh “é” 日本.sh") == "sh “é” 日本.sh")
        #expect(RepositoryProgram.visible("a\nb\u{202E}c\u{200B}\u{00A0}d\u{3164}") == "a\\nb\\u{202E}c\\u{200B}\\u{00A0}d\\u{3164}")
    }
}
