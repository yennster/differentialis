import Foundation
import Observation

/// The persistable definition of an open changeset: enough to re-resolve the file list
/// against its repository on the next launch.
struct PersistedChangeset: Codable, Hashable {
    var title: String
    var subtitle: String
    var repoPath: String
    var a: CustomSide
    var b: CustomSide
    var sinceMergeBase: Bool = false

    init(title: String, subtitle: String, repoPath: String, a: CustomSide, b: CustomSide,
         sinceMergeBase: Bool = false) {
        self.title = title
        self.subtitle = subtitle
        self.repoPath = repoPath
        self.a = a
        self.b = b
        self.sinceMergeBase = sinceMergeBase
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, repoPath, a, b, sinceMergeBase
    }

    // Entries persisted before `sinceMergeBase` existed decode as two-dot comparisons.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decode(String.self, forKey: .subtitle)
        repoPath = try container.decode(String.self, forKey: .repoPath)
        a = try container.decode(CustomSide.self, forKey: .a)
        b = try container.decode(CustomSide.self, forKey: .b)
        sinceMergeBase = try container.decodeIfPresent(Bool.self, forKey: .sinceMergeBase) ?? false
    }
}

/// Persists the currently open changesets to Application Support so they survive a
/// relaunch; `AppModel.restoreOpenChangesets()` re-resolves them at startup.
@Observable
final class OpenChangesetStore {
    private(set) var items: [PersistedChangeset] = []
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } else {
            let support = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let dir = support.appendingPathComponent("Differentialis", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("open-changesets.json")
        }
        load()
    }

    func replace(with items: [PersistedChangeset]) {
        self.items = items
        persist()
    }

    /// Combines currently open changesets with any offline/unmounted entries that were skipped at
    /// startup, deduplicating in order so opening or closing another changeset never wipes them.
    static func merged(active: [PersistedChangeset],
                       preserved: [PersistedChangeset]) -> [PersistedChangeset] {
        var seen: Set<PersistedChangeset> = []
        var result: [PersistedChangeset] = []
        for item in active + preserved where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        // Element-tolerant like the other stores: one malformed entry becomes nil instead of
        // throwing away the whole list; a wholly-corrupt file is quarantined, not overwritten.
        if let decoded = try? JSONDecoder().decode([LenientDecodable<PersistedChangeset>].self, from: data) {
            // A ref git would parse as an option can never run; drop it rather than replay it.
            items = decoded.compactMap(\.value).filter { !$0.a.hasOptionLikeRef && !$0.b.hasOptionLikeRef }
        } else {
            let backup = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
