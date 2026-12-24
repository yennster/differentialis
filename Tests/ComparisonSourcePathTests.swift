import Testing
import Foundation
@testable import Differentialis

/// What the path bar shows, copies, and reveals for each kind of side.
@Suite("Path bar paths")
struct ComparisonSourcePathTests {
    private let repo = URL(fileURLWithPath: "/work/repo", isDirectory: true)

    @Test("files and links on disk give their absolute path")
    func onDisk() {
        let url = URL(fileURLWithPath: "/work/some folder/notes.txt")
        for source in [ComparisonSource.file(url), .symlink(url)] {
            #expect(source.name == "notes.txt")
            #expect(source.snapshotLabel == nil)
            #expect(source.displayName == "notes.txt")
            #expect(source.diskPath == "/work/some folder/notes.txt")
            #expect(source.repositoryPath == nil)
            #expect(source.pathTooltip == "/work/some folder/notes.txt")
        }
        let folder = ComparisonSource.file(URL(fileURLWithPath: "/work/folder/", isDirectory: true))
        #expect(folder.diskPath == "/work/folder")
    }

    @Test("a working copy is on disk, with its label apart from the name")
    func workingCopy() {
        let source = ComparisonSource.workingCopy(repo: repo, path: "src/main.swift")
        #expect(source.name == "main.swift")
        #expect(source.snapshotLabel == "Working Copy")
        #expect(source.displayName == "main.swift — Working Copy")
        #expect(source.diskPath == "/work/repo/src/main.swift")
        #expect(source.repositoryPath == nil)
        #expect(source.pathTooltip == "main.swift — Working Copy\n/work/repo/src/main.swift")
    }

    @Test("a git snapshot has a repository path and nothing to reveal")
    func snapshots() {
        let blob = ComparisonSource.gitBlob(repo: repo, ref: "abc123", path: "src/main.swift", label: "main")
        #expect(blob.name == "main.swift")
        #expect(blob.snapshotLabel == "main")
        #expect(blob.displayName == "main.swift — main")
        #expect(blob.diskPath == nil)
        #expect(blob.repositoryPath == "src/main.swift")
        #expect(blob.pathTooltip == "main.swift — main\nabc123:src/main.swift\nRepository: /work/repo")

        // The index's private reference never reaches the screen.
        let index = ComparisonSource.gitIndex(repo: repo, path: "src/main.swift")
        #expect(index.snapshotLabel == "Index")
        #expect(index.diskPath == nil)
        #expect(index.pathTooltip == "main.swift — Index\nIndex · src/main.swift\nRepository: /work/repo")
    }

    @Test("pasted text and an absent side have no path")
    func withoutFile() {
        for source in [ComparisonSource.text(content: "x", name: "Original"), .empty(name: "Original")] {
            #expect(source.displayName == "Original")
            #expect(source.diskPath == nil)
            #expect(source.repositoryPath == nil)
            #expect(source.pathTooltip == "Original")
        }
    }

    #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
    @Test("revealing a deleted file falls back to its closest folder; a broken link is itself")
    func nearestExisting() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("differentialis-reveal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("file.txt").path
        try "x".write(toFile: file, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("broken").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "nowhere")

        #expect(FinderReveal.nearestExisting(to: file) == file)
        #expect(FinderReveal.nearestExisting(to: link) == link)
        #expect(FinderReveal.nearestExisting(to: dir.path + "/gone/deeper/file.txt") == dir.path)
        #expect(FinderReveal.nearestExisting(to: "/differentialis-no-such-folder/file.txt") == "/")
    }
    #endif
}
