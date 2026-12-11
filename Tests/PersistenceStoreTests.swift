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

    @Test("files written before Since Common Ancestor existed decode as two-dot comparisons")
    func legacyEntriesDefaultToTwoDot() throws {
        let legacySaved = Data("""
        [{"id":"8E1D4C1F-36E4-4E2B-9C0B-4C1A3F6B2D11","name":"Release","repoPath":"/tmp/repo",
          "a":{"reference":{"_0":"main"}},"b":{"reference":{"_0":"feature"}},
          "createdAt":"2026-01-02T03:04:05Z"}]
        """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode([LenientDecodable<SavedComparison>].self, from: legacySaved)
        let entry = try #require(saved.first?.value)
        #expect(entry.name == "Release")
        #expect(entry.a == .reference("main"))
        #expect(entry.b == .reference("feature"))
        #expect(!entry.sinceMergeBase)
        #expect(entry.sidesLabel == "main ↔ feature")

        var threeDot = entry
        threeDot.sinceMergeBase = true
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try decoder.decode(SavedComparison.self, from: encoder.encode(threeDot))
        #expect(roundTripped == threeDot)
        #expect(roundTripped.sidesLabel == "main … feature")

        let (dir, file) = try temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("""
        [{"title":"main ↔ Working Copy","subtitle":"repo","repoPath":"/tmp/repo",
          "a":{"reference":{"_0":"main"}},"b":{"workingCopy":{"_0":"all"}}}]
        """.utf8).write(to: file)
        let legacyStore = OpenChangesetStore(fileURL: file)
        #expect(legacyStore.items == [PersistedChangeset(
            title: "main ↔ Working Copy", subtitle: "repo", repoPath: "/tmp/repo",
            a: .reference("main"), b: .workingCopy(.all))])

        let threeDotItem = PersistedChangeset(
            title: "main … feature", subtitle: "repo", repoPath: "/tmp/repo",
            a: .reference("refs/heads/main"), b: .reference("refs/heads/feature"), sinceMergeBase: true)
        legacyStore.replace(with: [threeDotItem])
        #expect(OpenChangesetStore(fileURL: file).items == [threeDotItem])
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
