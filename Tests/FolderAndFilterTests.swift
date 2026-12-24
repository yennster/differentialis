import Testing
import Foundation
@testable import Differentialis

@Suite("Folder scanning")
struct FolderScannerTests {
    @Test("package descendants participate in comparisons")
    func packageContentsAreCompared() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }

        let relative = "Example.app/Contents/config.txt"
        try FileManager.default.createDirectory(
            at: a.appendingPathComponent(relative).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: b.appendingPathComponent(relative).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("left".utf8).write(to: a.appendingPathComponent(relative))
        try Data("right".utf8).write(to: b.appendingPathComponent(relative))

        let result = FolderScanner.scanDetailed(a: a, b: b)
        #expect(result.issues.isEmpty)
        #expect(result.entries.count == 1)
        #expect(result.entries.first?.relativePath == relative)
        #expect(result.entries.first?.status == .modified)
    }

    @Test("an unreadable root is reported instead of appearing identical")
    func missingRootIsAnIssue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let missing = root.appendingPathComponent("missing")
        let present = root.appendingPathComponent("present")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)

        let result = FolderScanner.scanDetailed(a: missing, b: present)
        #expect(result.entries.isEmpty)
        #expect(!result.issues.isEmpty)
    }

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
    }

    private func write(_ text: String, to relative: String, in root: URL) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test("default patterns prune noise and count each ignored item once")
    func defaultPatternsPrune() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("same", to: "src/main.swift", in: a)
        try write("same", to: "src/main.swift", in: b)
        try write("x", to: ".DS_Store", in: a)
        try write("y", to: "src/.DS_Store", in: b)
        try write("left", to: "node_modules/pkg/index.js", in: a)
        try write("right", to: "node_modules/pkg/index.js", in: b)
        try write("ref: refs/heads/main", to: ".git/HEAD", in: b)

        let result = FolderScanner.scanDetailed(a: a, b: b, options: .standard)
        #expect(result.issues.isEmpty)
        #expect(result.entries.map(\.relativePath) == ["src/main.swift"])
        // node_modules is one item (never walked into), and paths ignored on both sides count once.
        #expect(result.ignored == [".DS_Store", "node_modules", "src/.DS_Store"])

        // With no patterns, .git directories are still skipped (and not counted as ignored);
        // everything else is compared.
        let unfiltered = FolderScanner.scanDetailed(a: a, b: b, options: .unfiltered)
        #expect(unfiltered.ignored.isEmpty)
        #expect(unfiltered.entries.contains { $0.relativePath == "node_modules/pkg/index.js" && $0.status == .modified })
        #expect(!unfiltered.entries.contains { $0.relativePath.hasPrefix(".git/") })
    }

    @Test("a .git file (worktree or submodule link) is compared like any file")
    func gitLinkFileIsCompared() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("gitdir: ../one", to: "sub/.git", in: a)
        try write("gitdir: ../two", to: "sub/.git", in: b)
        let result = FolderScanner.scanDetailed(a: a, b: b, options: .standard)
        #expect(result.entries.map(\.relativePath) == ["sub/.git"])
        #expect(result.entries.first?.status == .modified)
    }

    @Test("ignore patterns: names, paths, wildcards, and folder-only rules")
    func ignoreRuleSemantics() {
        let rules = FolderIgnoreRules(patterns: ["*.log", "docs/build", "/Generated", "cache/", "a?c"])
        #expect(rules.matches(relativePath: "debug.log", isDirectory: false))
        #expect(rules.matches(relativePath: "deep/nested/debug.log", isDirectory: false))
        #expect(rules.matches(relativePath: "docs/build", isDirectory: true))
        #expect(!rules.matches(relativePath: "other/docs/build", isDirectory: true))
        #expect(rules.matches(relativePath: "Generated", isDirectory: true))
        #expect(!rules.matches(relativePath: "src/Generated", isDirectory: true))
        #expect(rules.matches(relativePath: "src/cache", isDirectory: true))
        #expect(!rules.matches(relativePath: "src/cache", isDirectory: false))
        #expect(rules.matches(relativePath: "abc", isDirectory: false))
        #expect(!rules.matches(relativePath: "abbc", isDirectory: false))
        #expect(!rules.matches(relativePath: "main.swift", isDirectory: false))
        #expect(FolderIgnoreRules(patterns: ["", "/", "  "]).isEmpty)
        // Decomposed and precomposed spellings of a name match each other.
        #expect(FolderIgnoreRules(patterns: ["caf\u{E9}"]).matches(relativePath: "cafe\u{301}", isDirectory: false))
    }

    @Test("Settings text parses one pattern per line, skipping blanks and comments")
    func parsePatternsText() {
        let options = FolderScanOptions(patternsText: "  .DS_Store \n\n# build output\nbuild/\r\n*.tmp",
                                        honorGitignore: true)
        #expect(options.ignorePatterns == [".DS_Store", "build/", "*.tmp"])
        #expect(FolderScanOptions.parsePatterns(FolderScanOptions.defaultIgnorePatternsText)
                == FolderScanOptions.defaultIgnorePatterns)
    }

    @Test("git ls-files output parses into ignored files and folders")
    func parseGitIgnored() {
        let parsed = GitIgnoredPaths.parse(lsFilesOutput: "build/\0top.log\0sub/node_modules/\0./\0")
        #expect(parsed.directories == ["build", "sub/node_modules"])
        #expect(parsed.files == ["top.log"])
        #expect(parsed.ignores(relativePath: "build", isDirectory: true))
        #expect(!parsed.ignores(relativePath: "build", isDirectory: false))
        #expect(parsed.ignores(relativePath: "build/deep/x.o", isDirectory: false))
        #expect(parsed.ignores(relativePath: "sub/node_modules/a/b.js", isDirectory: false))
        #expect(!parsed.ignores(relativePath: "sub/main.js", isDirectory: false))
        #expect(!parsed.ignores(relativePath: "buildings/x", isDirectory: false))
    }

    private func makeRepository(_ root: URL, gitignore: String, tracked: [String] = [],
                                forced: [String] = []) throws {
        try write(gitignore, to: ".gitignore", in: root)
        let repo = GitRepository(url: root)
        try repo.run(["init", "-q"])
        try repo.run(["add", ".gitignore"] + tracked)
        if !forced.isEmpty { try repo.run(["add", "-f"] + forced) }
    }

    private var gitignoreOptions: FolderScanOptions {
        var options = FolderScanOptions.standard
        options.honorGitignore = true
        return options
    }

    @Test("Honor .gitignore leaves out what both checkouts ignore, but never tracked files")
    func honorsGitignore() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        for (side, text) in [(a, "1"), (b, "2")] {
            try write("app\(text)", to: "app.swift", in: side)
            try write("log\(text)", to: "debug.log", in: side)
            try write("forced\(text)", to: "kept.log", in: side)
            try write(text, to: "out/x.o", in: side)
        }
        try write("3", to: "out/y.o", in: b)
        try makeRepository(a, gitignore: "*.log\nout/\n", tracked: ["app.swift"], forced: ["kept.log"])
        try makeRepository(b, gitignore: "*.log\nout/\n", tracked: ["app.swift"], forced: ["kept.log"])

        let result = FolderScanner.scanDetailed(a: a, b: b, options: gitignoreOptions)
        #expect(result.issues.isEmpty)
        #expect(result.entries.map(\.relativePath) == [".gitignore", "app.swift", "kept.log"])
        #expect(result.entries.first { $0.relativePath == "kept.log" }?.status == .modified)
        #expect(result.ignored == ["debug.log", "out"])

        // Off: only the built-in patterns apply.
        let plain = FolderScanner.scanDetailed(a: a, b: b, options: .standard)
        #expect(plain.entries.contains { $0.relativePath == "out/y.o" && $0.status == .added })
        #expect(plain.ignored.isEmpty)
    }

    @Test("a file one side ignores but the other tracks is still compared")
    func gitignoreIsPerSide() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("local", to: "config.local", in: a)
        try write("shared", to: "config.local", in: b)
        try makeRepository(a, gitignore: "config.local\n")
        try makeRepository(b, gitignore: "", tracked: ["config.local"])

        let result = FolderScanner.scanDetailed(a: a, b: b, options: gitignoreOptions)
        #expect(result.entries.first { $0.relativePath == "config.local" }?.status == .modified)
        #expect(!result.ignored.contains("config.local"))
    }

    @Test("a folder git ignores on one side doesn't hide the other side's files in it")
    func ignoredFolderOnOneSideOnly() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        // In A, logs/ holds only ignored files, so git reports the folder itself as ignored.
        try write("a", to: "logs/a.log", in: a)
        try makeRepository(a, gitignore: "*.log\n")
        // B is a plain copy (no repository) whose logs/ also has a real file.
        try write("a", to: "logs/a.log", in: b)
        try write("notes", to: "logs/notes.txt", in: b)
        try write("extra", to: "extra.log", in: b)

        let result = FolderScanner.scanDetailed(a: a, b: b, options: gitignoreOptions)
        #expect(result.issues.isEmpty)
        let paths = result.entries.map(\.relativePath)
        #expect(paths.contains("logs/notes.txt"))
        // B has no rules of its own, so its copies of A-ignored files are compared too.
        #expect(paths.contains("logs/a.log"))
        #expect(paths.contains("extra.log"))
    }

    @Test("folders inside an ignored folder are compared in full")
    func foldersInsideIgnoredFolder() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("1", to: "build/v1/out/app.o", in: root)
        try write("2", to: "build/v2/out/app.o", in: root)
        try makeRepository(root, gitignore: "build/\n")

        let result = FolderScanner.scanDetailed(
            a: root.appendingPathComponent("build/v1"), b: root.appendingPathComponent("build/v2"),
            options: gitignoreOptions)
        #expect(result.issues.isEmpty)
        #expect(result.entries.map(\.relativePath) == ["out/app.o"])
        #expect(result.entries.first?.status == .modified)
    }

    @Test("a plain folder never launches git")
    func noGitOutsideRepository() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("x", to: "plain/file.txt", in: root)
        #expect(!GitIgnoredPaths.hasGitEntry(atOrAbove: root.appendingPathComponent("plain")))
        try write("gitdir: elsewhere", to: ".git", in: root)
        #expect(GitIgnoredPaths.hasGitEntry(atOrAbove: root.appendingPathComponent("plain")))
    }

    @Test("a folder outside any repository scans normally with Honor .gitignore on")
    func gitignoreOutsideRepository() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("*.txt\n", to: ".gitignore", in: a)
        try write("left", to: "note.txt", in: a)
        try write("right", to: "note.txt", in: b)

        let result = FolderScanner.scanDetailed(
            a: a, b: b, options: FolderScanOptions(ignorePatterns: [], honorGitignore: true))
        #expect(result.issues.isEmpty)
        #expect(result.entries.contains { $0.relativePath == "note.txt" && $0.status == .modified })
    }

    @Test("entries carry the newer side's size and date")
    func entryMetadata() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("abc", to: "changed.txt", in: a)
        try write("abcdef", to: "changed.txt", in: b)
        try write("12345", to: "gone.txt", in: a)

        let entries = FolderScanner.scanDetailed(a: a, b: b, options: .unfiltered).entries
        #expect(entries.first { $0.relativePath == "changed.txt" }?.size == 6)
        #expect(entries.first { $0.relativePath == "gone.txt" }?.size == 5)
        #expect(entries.allSatisfy { $0.modified != nil })
    }

    @Test("an unreadable subdirectory is reported as a scan issue")
    func unreadableSubdirectoryIsAnIssue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        let locked = a.appendingPathComponent("locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data("same".utf8).write(to: a.appendingPathComponent("same.txt"))
        try Data("same".utf8).write(to: b.appendingPathComponent("same.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let result = FolderScanner.scanDetailed(a: a, b: b)
        #expect(result.entries.allSatisfy { !$0.status.isChange })
        #expect(result.issues.contains { $0.contains("locked") })
        #expect(FolderListPlaceholder.resolve(entries: result.entries, changesOnly: true, query: "", statusFilter: nil,
                                              issueCount: result.issues.count)
                == .noDifferencesFound(issueCount: result.issues.count))
    }

    @Test("files under a folder one side can't read are unknown, not added or removed")
    func filesUnderUnreadableFolderAreUnknown() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        let lockedB = b.appendingPathComponent("sub")
        let lockedA = a.appendingPathComponent("other")
        defer {
            for locked in [lockedA, lockedB] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            }
            try? FileManager.default.removeItem(at: root)
        }
        let fm = FileManager.default
        for dir in [a.appendingPathComponent("sub/deep"), lockedB, lockedA, b.appendingPathComponent("other")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("one".utf8).write(to: a.appendingPathComponent("sub/one.txt"))
        try Data("two".utf8).write(to: a.appendingPathComponent("sub/deep/two.txt"))
        try Data("x".utf8).write(to: lockedB.appendingPathComponent("hidden.txt"))
        try Data("new".utf8).write(to: b.appendingPathComponent("other/new.txt"))
        // A sibling whose name starts with the locked folder's name is still a real removal.
        try Data("gone".utf8).write(to: a.appendingPathComponent("subway.txt"))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedB.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedA.path)

        let result = FolderScanner.scanDetailed(a: a, b: b)
        let byPath = Dictionary(uniqueKeysWithValues: result.entries.map { ($0.relativePath, $0) })

        for path in ["sub/one.txt", "sub/deep/two.txt"] {
            let entry = try #require(byPath[path])
            #expect(entry.status == .unknown)
            #expect(entry.error?.contains("side B") == true)
            #expect(entry.error?.contains("“sub”") == true)
        }
        let added = try #require(byPath["other/new.txt"])
        #expect(added.status == .unknown)
        #expect(added.error?.contains("side A") == true)
        #expect(byPath["subway.txt"]?.status == .removed)
        #expect(byPath["subway.txt"]?.error == nil)
        #expect(byPath["sub/hidden.txt"] == nil)

        // Each locked folder is one scan issue; its files point at it rather than adding their own.
        #expect(result.issues.contains { $0.hasPrefix("Side B") && $0.contains("sub") })
        #expect(result.issues.contains { $0.hasPrefix("Side A") && $0.contains("other") })
        #expect(!result.issues.contains { $0.contains("one.txt") || $0.contains("two.txt") || $0.contains("new.txt") })
        #expect(!result.entries.contains { $0.status == .added || ($0.status == .removed && $0.relativePath != "subway.txt") })
    }

    @Test("symlinked root folders are scanned instead of appearing empty")
    func symlinkedRootsAreScanned() throws {
        let root = makeRoot()
        let realA = root.appendingPathComponent("realA")
        let realB = root.appendingPathComponent("realB")
        let linkA = root.appendingPathComponent("linkA")
        let linkB = root.appendingPathComponent("linkB")
        defer { try? FileManager.default.removeItem(at: root) }

        try write("same", to: "nested/keep.txt", in: realA)
        try write("same", to: "nested/keep.txt", in: realB)
        try write("before", to: "changed.txt", in: realA)
        try write("after", to: "changed.txt", in: realB)
        try FileManager.default.createSymbolicLink(at: linkA, withDestinationURL: realA)
        try FileManager.default.createSymbolicLink(at: linkB, withDestinationURL: realB)

        let result = FolderScanner.scanDetailed(a: linkA, b: linkB)
        #expect(result.issues.isEmpty)
        #expect(result.entries.map(\.relativePath) == ["changed.txt", "nested/keep.txt"])
        #expect(result.entries.first { $0.relativePath == "changed.txt" }?.status == .modified)
        #expect(result.entries.first { $0.relativePath == "nested/keep.txt" }?.status == .identical)
    }

    @Test("a changed symlink compares its link destinations, never what it points to")
    func symlinksCompareDestinations() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        try write("same", to: "v1/file.txt", in: a)
        try write("same", to: "v2/file.txt", in: b)
        try write("same\n", to: "one.txt", in: a)
        try write("same\n", to: "two.txt", in: b)
        // A link to a folder, a link to identical file contents, and a broken link.
        try fm.createSymbolicLink(atPath: a.appendingPathComponent("current").path, withDestinationPath: "v1")
        try fm.createSymbolicLink(atPath: b.appendingPathComponent("current").path, withDestinationPath: "v2")
        try fm.createSymbolicLink(atPath: a.appendingPathComponent("link.txt").path, withDestinationPath: "one.txt")
        try fm.createSymbolicLink(atPath: b.appendingPathComponent("link.txt").path, withDestinationPath: "two.txt")
        try fm.createSymbolicLink(atPath: a.appendingPathComponent("broken.png").path, withDestinationPath: "gone-1.png")
        try fm.createSymbolicLink(atPath: b.appendingPathComponent("broken.png").path, withDestinationPath: "gone-2.png")

        let result = FolderScanner.scanDetailed(a: a, b: b, options: .unfiltered)
        let expected = ["current": ("v1", "v2"), "link.txt": ("one.txt", "two.txt"),
                        "broken.png": ("gone-1.png", "gone-2.png")]
        for (path, destinations) in expected {
            let entry = try #require(result.entries.first { $0.relativePath == path },
                                     "\(path) not listed: \(result.entries.map(\.relativePath)) \(result.issues)")
            #expect(entry.status == .modified)
            #expect(entry.aIsSymlink && entry.bIsSymlink && entry.opensLinkPath)
            let comparison = entry.comparison(aRoot: a, bRoot: b)
            #expect(comparison.mode == .text)
            #expect(!comparison.a.isDirectory && !comparison.b.isDirectory)
            #expect(try comparison.a.loadText() == destinations.0)
            #expect(try comparison.b.loadText() == destinations.1)
        }

        let link = try #require(result.entries.first { $0.relativePath == "link.txt" })
        let properties = FilePropertiesBuilder.properties(for: link.comparison(aRoot: a, bRoot: b).b)
        #expect(properties["Type"] == "Symbolic link")
        #expect(properties["Points To"] == "two.txt")
        #expect(properties["Dimensions"] == nil)
    }

    @Test("a link to a file facing a regular file compares contents, as git difftool --dir-diff needs")
    func symlinkToFileFacingRegularFileIsFollowed() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        let worktree = root.appendingPathComponent("worktree")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        try write("old\n", to: "file.txt", in: a)
        try write("new\n", to: "file.txt", in: worktree)
        try write("added\n", to: "added.txt", in: worktree)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: b.appendingPathComponent("file.txt"),
                                  withDestinationURL: worktree.appendingPathComponent("file.txt"))
        try fm.createSymbolicLink(at: b.appendingPathComponent("added.txt"),
                                  withDestinationURL: worktree.appendingPathComponent("added.txt"))

        let result = FolderScanner.scanDetailed(a: a, b: b, options: .unfiltered)
        let changed = try #require(result.entries.first { $0.relativePath == "file.txt" })
        #expect(!changed.aIsSymlink && changed.bIsSymlink && !changed.opensLinkPath)
        let comparison = changed.comparison(aRoot: a, bRoot: b)
        #expect(try comparison.a.loadText() == "old\n")
        #expect(try comparison.b.loadText() == "new\n")

        let added = try #require(result.entries.first { $0.relativePath == "added.txt" })
        #expect(added.status == .added)
        #expect(try added.comparison(aRoot: a, bRoot: b).b.loadText() == "added\n")
    }

    @Test("NFC and NFD spellings of the same filename pair deterministically")
    func unicodeNormalizationMatchesAcrossSides() throws {
        let root = makeRoot()
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }

        try write("left", to: "caf\u{00E9}.txt", in: a)
        try write("right", to: "cafe\u{0301}.txt", in: b)

        let result = FolderScanner.scanDetailed(a: a, b: b)
        #expect(result.issues.isEmpty)
        #expect(result.entries.count == 1)
        #expect(result.entries[0].relativePath.unicodeScalars.elementsEqual("caf\u{00E9}.txt".unicodeScalars))
        #expect(result.entries[0].status == .modified)
        #expect(result.entries[0].aURL != nil)
        #expect(result.entries[0].bURL != nil)
    }

    @Test("entry identity remains stable across refreshes")
    func stableIdentity() {
        let first = FolderEntry(relativePath: "Sources/App.swift", status: .modified, isImage: false)
        let second = FolderEntry(relativePath: "Sources/App.swift", status: .modified, isImage: false)
        #expect(first.id == second.id)
    }
}

@Suite("Folder sorting")
struct FolderSortTests {
    private let day: TimeInterval = 86_400
    private var entries: [FolderEntry] {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        return [
            FolderEntry(relativePath: "b/file10.txt", status: .identical, isImage: false,
                        size: 10, modified: base),
            FolderEntry(relativePath: "a/zeta.txt", status: .added, isImage: false,
                        size: 300, modified: base.addingTimeInterval(3 * day)),
            FolderEntry(relativePath: "b/file2.txt", status: .modified, isImage: false,
                        size: 300, modified: base.addingTimeInterval(day)),
            FolderEntry(relativePath: "c/Alpha.txt", status: .removed, isImage: false,
                        size: nil, modified: nil),
        ]
    }

    private func order(_ key: FolderSortKey, ascending: Bool) -> [String] {
        FolderEntry.sorted(entries, by: key, ascending: ascending).map(\.relativePath)
    }

    @Test("path keeps folders together; name sorts numerically, like Finder")
    func pathAndName() {
        #expect(order(.path, ascending: true) == ["a/zeta.txt", "b/file10.txt", "b/file2.txt", "c/Alpha.txt"])
        #expect(order(.path, ascending: false) == ["c/Alpha.txt", "b/file2.txt", "b/file10.txt", "a/zeta.txt"])
        #expect(order(.name, ascending: true) == ["c/Alpha.txt", "b/file2.txt", "b/file10.txt", "a/zeta.txt"])
    }

    @Test("status puts modified, added, removed, then identical")
    func status() {
        #expect(order(.status, ascending: true) == ["b/file2.txt", "a/zeta.txt", "c/Alpha.txt", "b/file10.txt"])
        #expect(order(.status, ascending: false) == ["b/file10.txt", "c/Alpha.txt", "a/zeta.txt", "b/file2.txt"])
    }

    @Test("size and date break ties by path and keep missing values last")
    func sizeAndDate() {
        #expect(order(.size, ascending: false) == ["a/zeta.txt", "b/file2.txt", "b/file10.txt", "c/Alpha.txt"])
        #expect(order(.size, ascending: true) == ["b/file10.txt", "a/zeta.txt", "b/file2.txt", "c/Alpha.txt"])
        #expect(order(.modified, ascending: false) == ["a/zeta.txt", "b/file2.txt", "b/file10.txt", "c/Alpha.txt"])
        #expect(order(.modified, ascending: true) == ["b/file10.txt", "b/file2.txt", "a/zeta.txt", "c/Alpha.txt"])
    }

    @Test("size and date default to largest and newest first")
    func defaults() {
        #expect(FolderSortKey.size.defaultAscending == false)
        #expect(FolderSortKey.modified.defaultAscending == false)
        #expect(FolderSortKey.name.defaultAscending)
    }
}

@Suite("Folder list placeholder")
struct FolderListPlaceholderTests {
    private let matching = [
        FolderEntry(relativePath: "a.txt", status: .identical, isImage: false),
        FolderEntry(relativePath: "b/c.txt", status: .identical, isImage: false),
    ]

    @Test("identical folders get a dedicated state, not a search placeholder")
    func identical() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: nil, issueCount: 0)
                == .identical(fileCount: 2))
        // Whitespace-only queries don't filter, so they don't count as a search.
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "  ", statusFilter: nil, issueCount: 0)
                == .identical(fileCount: 2))
    }

    @Test("an active query or status filter keeps the no-results state")
    func activeFilters() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "zzz", statusFilter: nil, issueCount: 0)
                == .noMatches)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: .added, issueCount: 0)
                == .noMatches)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: false, query: "zzz", statusFilter: nil, issueCount: 0)
                == .noMatches)
    }

    @Test("a search that only matches unchanged files points at All mode")
    func hiddenByChangesMode() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "c.TXT", statusFilter: nil, issueCount: 0)
                == .hiddenByChangesMode(matchCount: 1))
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: .identical, issueCount: 0)
                == .hiddenByChangesMode(matchCount: 2))
    }

    @Test("no placeholder while anything is listed")
    func nothingWhenListed() {
        let mixed = matching + [FolderEntry(relativePath: "new.txt", status: .added, isImage: false)]
        #expect(FolderListPlaceholder.resolve(entries: mixed, changesOnly: true, query: "", statusFilter: nil, issueCount: 0) == nil)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: false, query: "", statusFilter: nil, issueCount: 0) == nil)
    }

    @Test("scan issues prevent claiming the folders are identical")
    func issuesBlockIdentical() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: nil, issueCount: 3)
                == .noDifferencesFound(issueCount: 3))
    }

    @Test("two empty folders are reported as empty")
    func empty() {
        #expect(FolderListPlaceholder.resolve(entries: [], changesOnly: true, query: "", statusFilter: nil, issueCount: 0) == .empty)
    }
}

@Suite("Folder list")
struct FolderListTests {
    private let entries = [
        FolderEntry(relativePath: "same.txt", status: .identical, isImage: false),
        FolderEntry(relativePath: "src/new.txt", status: .added, isImage: false),
        FolderEntry(relativePath: "src/newer.txt", status: .added, isImage: false),
        FolderEntry(relativePath: "gone.txt", status: .removed, isImage: false),
        FolderEntry(relativePath: "src/edited.swift", status: .modified, isImage: false),
        FolderEntry(relativePath: "locked/file.txt", status: .unknown, isImage: false),
    ]

    @Test("stats and counts follow the entries, not the filter")
    func stats() {
        var list = FolderList()
        #expect(list.placeholder == .empty)
        list.replace(entries: entries, issueCount: 1)
        let expected = FolderList.Stats(added: 2, removed: 1, modified: 1)
        #expect(list.stats == expected)
        #expect(list.modeEntryCount == 5)   // Unknown counts as a change, without a chip of its own.
        list.filter.query = "edited"
        #expect(list.stats == expected)
        #expect(list.modeEntryCount == 5)
        list.filter.changesOnly = false
        #expect(list.modeEntryCount == 6)

        list.replace(entries: [], issueCount: 0)
        #expect(list.stats == FolderList.Stats())
        #expect(list.modeEntryCount == 0)
        #expect(list.visible.isEmpty)
    }

    @Test("the stored list matches filtering from scratch after every change")
    func matchesFreshFilter() {
        var list = FolderList()
        let statuses: [FolderStatus?] = [nil] + FolderStatus.allCases
        for current in [entries, Array(entries.reversed()), Array(entries.prefix(1)), []] {
            for issueCount in [0, 2] {
                list.replace(entries: current, issueCount: issueCount)
                for changesOnly in [true, false] {
                    list.filter.changesOnly = changesOnly
                    for query in ["", "  ", "SRC/", "zzz"] {
                        list.filter.query = query
                        for status in statuses {
                            list.filter.status = status
                            let visible = FolderListPlaceholder.filter(
                                current, changesOnly: changesOnly, query: query, statusFilter: status)
                            let placeholder = FolderListPlaceholder.resolve(
                                entries: current, changesOnly: changesOnly, query: query,
                                statusFilter: status, issueCount: issueCount)
                            #expect(list.visible == visible)
                            #expect(list.placeholder == placeholder)
                        }
                    }
                }
            }
        }
    }

    @Test("new entries keep the filter")
    func replaceKeepsFilter() {
        var list = FolderList()
        list.replace(entries: entries, issueCount: 0)
        list.filter.query = "new"
        #expect(list.visible.map(\.relativePath) == ["src/new.txt", "src/newer.txt"])
        list.replace(entries: Array(entries.reversed()), issueCount: 0)
        #expect(list.visible.map(\.relativePath) == ["src/newer.txt", "src/new.txt"])
    }

    @Test("picking Identical leaves Changes, and clearing keeps the mode")
    func filterActions() {
        var filter = FolderList.Filter()
        #expect(!filter.isActive)
        filter.select(.added)
        #expect(filter == FolderList.Filter(changesOnly: true, query: "", status: .added))
        filter.query = "x"
        filter.select(.identical)
        #expect(filter == FolderList.Filter(changesOnly: false, query: "x", status: .identical))
        #expect(filter.isActive)
        filter.clear()
        #expect(filter == FolderList.Filter(changesOnly: false, query: "", status: nil))
        #expect(!filter.isActive)
    }
}

@Suite("Folder reviewed marks")
@MainActor
struct FolderReviewTests {
    @Test("a row stays reviewed until either side's content changes")
    func contentKeyed() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisReview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        for folder in [a, b] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "same".write(to: folder.appendingPathComponent("same.txt"), atomically: true, encoding: .utf8)
            try folder.lastPathComponent.write(to: folder.appendingPathComponent("changed.txt"), atomically: true,
                                               encoding: .utf8)
        }
        try "new".write(to: b.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: b.appendingPathComponent("link").path,
                                                   withDestinationPath: "nowhere")

        let reader = FolderReviewReader(aRoot: a, bRoot: b)
        let marks = ReviewMarks(), list = ReviewList()
        func load() -> [String: ReviewItem] {
            var items: [String: ReviewItem] = [:]
            for entry in FolderScanner.scan(a: a, b: b) { items[entry.relativePath] = entry.reviewItem }
            list.adopt(ReviewSnapshot.take(Array(items.values), reader: reader,
                                           marked: marks.markedPaths(in: reader.reviewScope), reusing: list.snapshot))
            return items
        }
        func isReviewed(_ item: ReviewItem?) -> Bool {
            item.map { list.isReviewed($0, scope: reader.reviewScope, marks: marks) } ?? false
        }
        var items = load()
        // An identical file has nothing to review.
        #expect(Set(items.keys) == ["changed.txt", "added.txt", "link"])
        for item in items.values {
            #expect(await list.setReviewed(true, item, reader: reader, marks: marks) == .done)
        }
        items = load()
        #expect(items.values.allSatisfy { isReviewed($0) })

        // The same bytes again keep the mark; side A changing clears it.
        try "new".write(to: b.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
        try "edited".write(to: a.appendingPathComponent("changed.txt"), atomically: true, encoding: .utf8)
        items = load()
        #expect(isReviewed(items["added.txt"]))
        #expect(isReviewed(items["link"]))
        #expect(!isReviewed(items["changed.txt"]))
    }

    @Test("Tests First puts tests on top, by path, and last when reversed")
    func testsFirst() {
        let entries = ["src/b.swift", "Tests/z.swift", "src/a_test.go", "a.txt"].map {
            FolderEntry(relativePath: $0, status: .modified, isImage: false)
        }
        #expect(FolderEntry.sorted(entries, by: .tests, ascending: true).map(\.relativePath)
                == ["Tests/z.swift", "src/a_test.go", "a.txt", "src/b.swift"])
        #expect(FolderEntry.sorted(entries, by: .tests, ascending: false).map(\.relativePath)
                == ["a.txt", "src/b.swift", "Tests/z.swift", "src/a_test.go"])
    }
}

@Suite("Changeset filtering")
struct GitFileFilterTests {
    private let files = [
        GitChangedFile(path: "Sources/App.swift", oldPath: nil, status: .modified),
        GitChangedFile(path: "Resources/Icon.png", oldPath: nil, status: .added),
        GitChangedFile(path: "README", oldPath: nil, status: .deleted),
    ]

    @Test("filters compose across path, type, and status")
    func combinedFilters() {
        var filter = GitFileFilter(query: "sources", status: .modified, fileExtension: "swift")
        #expect(filter.apply(to: files).map(\.path) == ["Sources/App.swift"])

        filter.query = ""
        filter.status = nil
        filter.fileExtension = ""
        #expect(filter.apply(to: files).map(\.path) == ["README"])
    }

    @Test("reset restores the complete list")
    func reset() {
        var filter = GitFileFilter(query: "icon", status: .added, fileExtension: "png")
        filter.reset()
        #expect(!filter.isActive)
        #expect(filter.apply(to: files) == files)
    }
}

@Suite("File properties")
struct FilePropertiesTests {
    @Test("zero-byte files still report their size")
    func emptyFileSize() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisEmpty-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)

        let properties = FilePropertiesBuilder.properties(for: .file(url))
        #expect(properties["Size"]?.contains("0 bytes") == true)
    }

    @Test("an absent comparison side is not reported as a zero-byte file")
    func absentSideHasNoSize() {
        let properties = FilePropertiesBuilder.properties(for: .empty(name: "missing.txt"))
        #expect(properties["Size"] == nil)
    }
}

@Suite("Content kind sniffing")
struct ContentKindSniffTests {
    /// Writes `data` to a temp file with no extension, so `kind` has to sniff the bytes.
    private func kind(of data: Data) throws -> ComparisonSource.ContentKind {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisSniff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return ComparisonSource.file(url).kind
    }

    @Test("a multi-byte character straddling the sniff limit is still text")
    func multiByteAcrossBoundary() throws {
        // 4095 ASCII bytes then a 3-byte character: the 4096-byte prefix ends after its lead byte.
        let cut1 = Data(String(repeating: "a", count: 4095).utf8) + Data("日本語のテキスト\n".utf8)
        #expect(try kind(of: cut1) == .text)
        // 4094 ASCII bytes: the prefix ends after the lead byte and one continuation byte.
        let cut2 = Data(String(repeating: "a", count: 4094).utf8) + Data("日本語のテキスト\n".utf8)
        #expect(try kind(of: cut2) == .text)
        // A 4-byte emoji cut after three of its bytes.
        let cut3 = Data(String(repeating: "a", count: 4093).utf8) + Data("🙂 done\n".utf8)
        #expect(try kind(of: cut3) == .text)
        // Japanese-only text well over the limit (4096 = 3 × 1365 + 1, so the cut lands mid-character).
        let japanese = Data(String(repeating: "こんにちは世界。", count: 300).utf8)
        #expect(try kind(of: japanese) == .text)
    }

    @Test("UTF-16 with a BOM is text despite its NUL bytes")
    func utf16WithBOM() throws {
        let text = String(repeating: "hello world\n", count: 50)
        let le = Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
        let be = Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!
        #expect(try kind(of: le) == .text)
        #expect(try kind(of: be) == .text)
    }

    @Test("Latin-1 text without NULs is text")
    func latin1() throws {
        let latin1 = "Café crème, naïve façade, señor.\n".data(using: .isoLatin1)!
        #expect(String(data: latin1, encoding: .utf8) == nil)
        #expect(try kind(of: latin1) == .text)
    }

    @Test("real binary data is still binary")
    func binary() throws {
        var withNUL = Data("PK".utf8)
        withNUL.append(contentsOf: [0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00])
        withNUL.append(contentsOf: (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        #expect(try kind(of: withNUL) == .binary)
        // No NULs, not UTF-8, and full of control bytes.
        let packed = Data((0..<4096).map { UInt8(1 + ($0 &* 37) % 255) })
        #expect(try kind(of: packed) == .binary)
    }

    @Test("the truncated-tail trim, not the 8-bit fallback, is what keeps a cut UTF-8 prefix as text")
    func trimDecidesTruncatedPrefix() {
        // Control-heavy UTF-8 (well over the 1% fallback threshold) whose last character is cut off.
        var bytes = [UInt8]()
        for _ in 0..<100 { bytes += Array("ab\u{07}\u{08}cd".utf8) }
        bytes += Array(Array("日".utf8).dropLast())
        let sample = Data(bytes)
        #expect(String(data: sample, encoding: .utf8) == nil)
        #expect(ComparisonSource.classifySniffedPrefix(sample, truncated: true) == .text)
        #expect(ComparisonSource.classifySniffedPrefix(sample, truncated: false) == .binary)
    }

    @Test("only an incomplete final sequence is trimmed")
    func trimOnlyIncompleteTail() {
        func trim(_ bytes: [UInt8]) -> [UInt8] { [UInt8](ComparisonSource.trimmingIncompleteUTF8Tail(Data(bytes))) }
        let ab: [UInt8] = [0x61, 0x62]
        let ri = Array("日".utf8)        // 3-byte character
        let smile = Array("🙂".utf8)     // 4-byte character

        #expect(trim([]) == [])
        #expect(trim(Array("plain".utf8)) == Array("plain".utf8))
        // Complete sequences are kept.
        #expect(trim(ab + ri) == ab + ri)
        #expect(trim(ab + smile) == ab + smile)
        // Cut-off 3- and 4-byte sequences are dropped.
        #expect(trim(ab + Array(ri.prefix(1))) == ab)
        #expect(trim(ab + Array(ri.prefix(2))) == ab)
        #expect(trim(ab + Array(smile.prefix(1))) == ab)
        #expect(trim(ab + Array(smile.prefix(2))) == ab)
        #expect(trim(ab + Array(smile.prefix(3))) == ab)
        // Invalid tails that aren't a cut-off character are left for the decoder to reject.
        #expect(trim([0x61, 0x80]) == [0x61, 0x80])                               // lone continuation
        #expect(trim(Array("é".utf8) + [0x80]) == Array("é".utf8) + [0x80])       // extra continuation
        #expect(trim([0x61, 0xC0]) == [0x61, 0xC0])                               // invalid lead
        #expect(trim([0x61, 0xF5, 0x80]) == [0x61, 0xF5, 0x80])                   // invalid lead
        #expect(trim([0x80, 0x80, 0x80, 0x80]) == [0x80, 0x80, 0x80, 0x80])       // continuations only
    }

    @Test("git blobs with known binary extensions classify as binary while TypeScript and Makefiles stay text")
    func gitBlobAndFastPathClassification() {
        let repo = URL(fileURLWithPath: "/nonexistent/repo")
        func blob(_ path: String) -> ComparisonSource.ContentKind {
            ComparisonSource.gitBlob(repo: repo, ref: "HEAD", path: path, label: "HEAD").kind
        }
        #expect(blob("archive.zip") == .binary)
        #expect(blob("manual.pdf") == .binary)
        #expect(blob("font.woff2") == .binary)
        #expect(blob("libfoo.dylib") == .binary)
        #expect(blob("data.sqlite") == .binary)
        // TypeScript (.ts) must stay text even though macOS registers .ts as MPEG-2 video.
        #expect(blob("src/app.ts") == .text)
        #expect(blob("src/App.tsx") == .text)
        #expect(blob("Makefile") == .text)
        #expect(blob("Dockerfile") == .text)
        #expect(blob(".gitignore") == .text)
        #expect(blob("certs/server.key") == .text)
    }

    @Test("ambiguous extensions on disk are sniffed: TypeScript vs MPEG-TS video, PEM keys")
    func ambiguousExtensionsSniffOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambiguous-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String, _ data: Data) throws -> ComparisonSource.ContentKind {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            return ComparisonSource.file(url).kind
        }
        #expect(try file("app.ts", Data("export const x: number = 1;\n".utf8)) == .text)
        // MPEG transport stream: 188-byte packets starting with the 0x47 sync byte, NUL padded.
        var packet = [UInt8](repeating: 0, count: 188)
        packet[0] = 0x47; packet[1] = 0x40; packet[3] = 0x10
        #expect(try file("clip.mts", Data(Array(repeating: packet, count: 4).flatMap { $0 })) == .binary)
        #expect(try file("segment.ts", Data(Array(repeating: packet, count: 4).flatMap { $0 })) == .binary)
        #expect(try file("server.key", Data("-----BEGIN PRIVATE KEY-----\nMIIE\n".utf8)) == .text)
    }

    @Test("UTF-32 BOMs and BOM-less UTF-16 BE decode cleanly")
    func unicodeEndingsDecode() {
        let sample = "Hello, world!\n"
        let utf32LE = Data([0xFF, 0xFE, 0x00, 0x00]) + sample.data(using: .utf32LittleEndian)!
        let utf32BE = Data([0x00, 0x00, 0xFE, 0xFF]) + sample.data(using: .utf32BigEndian)!
        #expect(ComparisonSource.classifySniffedPrefix(utf32LE, truncated: false) == .text)
        #expect(ComparisonSource.classifySniffedPrefix(utf32BE, truncated: false) == .text)
        #expect(ComparisonSource.decodeText(utf32LE) == sample)
        #expect(ComparisonSource.decodeText(utf32BE) == sample)

        let bomlessBE = sample.data(using: .utf16BigEndian)!
        let bomlessLE = sample.data(using: .utf16LittleEndian)!
        #expect(ComparisonSource.decodeText(bomlessBE) == sample)
        #expect(ComparisonSource.decodeText(bomlessLE) == sample)
    }

    @Test("binary comparison distinguishes absent sides from zero-byte files")
    func binaryComparisonVerdicts() {
        let emptyHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let zeroByte = BinarySideState.present(size: 0, sha: emptyHash)
        #expect(BinaryComparisonResult(a: .absent, b: zeroByte).verdict == .added)
        #expect(BinaryComparisonResult(a: zeroByte, b: .absent).verdict == .removed)
        #expect(BinaryComparisonResult(a: .absent, b: .absent).verdict == .absent)
        #expect(BinaryComparisonResult(a: zeroByte, b: zeroByte).verdict == .identical)
        #expect(BinaryComparisonResult(a: zeroByte, b: .present(size: 1, sha: "abc")).verdict == .different)
        #expect(BinaryComparisonResult(a: .unreadable, b: .absent).verdict == .unavailable)
    }
}
