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
            #expect(try asker.trust.environment(for: clone) == ["GIT_ALLOW_PROTOCOL": Self.transports])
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
