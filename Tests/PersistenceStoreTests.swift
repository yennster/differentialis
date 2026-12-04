import Foundation
import Testing
@testable import Differentialis

@Suite("OpenChangesetStore persistence")
struct PersistenceStoreTests {
    private func temporaryStoreURL() throws -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("open-changesets.json"))
    }

    @Test("open changesets persist, drop option-like refs, and merge preserved offline entries")
    func openChangesetStoreRoundTripAndOfflineMerge() throws {
        let (dir, file) = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let online = PersistedChangeset(
            title: "main ↔ Working Copy", subtitle: "repo",
            repoPath: "/tmp/online-repo", a: .reference("main"), b: .workingCopy(.all))
        let offline = PersistedChangeset(
            title: "v1 ↔ v2", subtitle: "external",
            repoPath: "/Volumes/Offline/repo", a: .reference("v1"), b: .reference("v2"))
        let bogus = PersistedChangeset(
            title: "bad", subtitle: "repo",
            repoPath: "/tmp/online-repo", a: .commit("--exec=evil"), b: .workingCopy(.all))

        let writer = OpenChangesetStore(fileURL: file)
        writer.replace(with: [online, offline, bogus])

        let reader = OpenChangesetStore(fileURL: file)
        #expect(reader.items == [online, offline])

        // Opening or closing active changesets merges preserved offline entries without duplicating.
        let added = PersistedChangeset(
            title: "dev ↔ main", subtitle: "repo",
            repoPath: "/tmp/online-repo", a: .reference("dev"), b: .reference("main"))
        let merged = OpenChangesetStore.merged(active: [online, added], preserved: [offline, online])
        #expect(merged == [online, added, offline])
    }

    @Test("wholly corrupt open-changesets.json is quarantined to .corrupt")
    func corruptStoreIsQuarantined() throws {
        let (dir, file) = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("not valid json".utf8).write(to: file)
        let store = OpenChangesetStore(fileURL: file)
        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: file.appendingPathExtension("corrupt").path))
    }
}
