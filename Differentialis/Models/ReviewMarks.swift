import Foundation
import Observation

/// One side of a changed file, as a reviewed mark identifies its content.
enum ReviewSide: Hashable, Sendable {
    case absent
    /// Content that can't change: an object git stores.
    case stored(GitEntry)
    /// A file on disk, by absolute path: its content has to be read, and can change.
    case disk(path: String)
}

/// A row of a changed-file list that can be marked as reviewed.
struct ReviewItem: Hashable, Sendable {
    var path: String
    var oldPath: String? = nil
    var before: ReviewSide
    var after: ReviewSide

    var diskPaths: [String] {
        [before, after].compactMap { side in
            if case .disk(let path) = side { return path }
            return nil
        }
    }
}

/// What a mark remembers: this exact change to this file. The mark isn't cleared when the file
/// changes; the row just stops matching it. So a mark holds across staging and committing the same
/// content, and a file put back to what was reviewed counts as reviewed again.
struct ReviewedChange: Hashable, Sendable {
    /// The repository, or the pair of compared folders.
    var scope: String
    var path: String
    var oldPath: String?
    var before: GitEntry?
    var after: GitEntry?
}

/// The files marked as reviewed in this session, shared by every list that shows them.
@MainActor @Observable
final class ReviewMarks {
    private(set) var changes: Set<ReviewedChange> = []

    func contains(_ change: ReviewedChange) -> Bool { changes.contains(change) }

    func set(_ change: ReviewedChange, reviewed: Bool) {
        if reviewed { changes.insert(change) } else { changes.remove(change) }
    }

    /// The paths with any mark, the only ones whose files on disk need reading to tell whether the
    /// mark still applies.
    func markedPaths(in scope: String) -> Set<String> {
        Set(changes.lazy.filter { $0.scope == scope }.map(\.path))
    }
}

/// Reads what identifies files on disk. Called off the main actor.
protocol ReviewContentReader: Sendable {
    var reviewScope: String { get }
    /// The entries of the files at these absolute paths; an unreadable one is left out.
    func reviewEntries(atPaths paths: [String]) -> [String: GitEntry]
}

/// The state on disk of a list's files as of when the list was loaded.
struct ReviewSnapshot: Sendable {
    struct File: Sendable {
        var fingerprint: FileFingerprint
        /// Part of a git entry, but changing them leaves the fingerprint as it was.
        var permissions: Int?
        /// Read only for files with a mark, and for folders.
        var entry: GitEntry?

        /// Whether nothing shows that the content differs.
        func isSameState(as other: File) -> Bool {
            fingerprint == other.fingerprint && permissions == other.permissions
                && (entry == nil || other.entry == nil || entry == other.entry)
        }
    }

    var files: [String: File] = [:]

    /// Fingerprints every file on disk among `items` and reads those on `marked` paths, except where
    /// `previous` already read the same unchanged file. A folder (a submodule) is always read: its
    /// dates and size say nothing about the commit it's on.
    static func take(_ items: [ReviewItem], reader: some ReviewContentReader, marked: Set<String>,
                     reusing previous: ReviewSnapshot = ReviewSnapshot()) -> ReviewSnapshot {
        var snapshot = ReviewSnapshot()
        var unread: [String] = []
        for item in items {
            if Task.isCancelled { return snapshot }   // The caller drops a cancelled load.
            for path in item.diskPaths where snapshot.files[path] == nil {
                let fingerprint = FileFingerprint(of: URL(fileURLWithPath: path))
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                let isFolder = attributes?[.type] as? FileAttributeType == .typeDirectory
                var file = File(fingerprint: fingerprint,
                                permissions: (attributes?[.posixPermissions] as? NSNumber)?.intValue)
                if !isFolder, let old = previous.files[path], old.isSameState(as: file) { file.entry = old.entry }
                let known = file.entry
                snapshot.files[path] = file
                if known == nil, isFolder || marked.contains(item.path) { unread.append(path) }
            }
        }
        guard !unread.isEmpty else { return snapshot }
        for (path, entry) in reader.reviewEntries(atPaths: unread) {
            // A file written while it was being read has no content to speak of yet.
            guard let before = snapshot.files[path]?.fingerprint,
                  FileFingerprint(of: URL(fileURLWithPath: path)) == before else { continue }
            snapshot.files[path]?.entry = entry
        }
        return snapshot
    }
}

/// Which rows of one changed-file list are reviewed. The list hands over a snapshot with each load.
@MainActor @Observable
final class ReviewList {
    private(set) var snapshot = ReviewSnapshot()
    /// Counts loads, so a slower look at older files doesn't undo a newer one.
    @ObservationIgnored private var loads = 0

    /// Takes the snapshot of a list that just loaded, keeping what was read since that load began.
    func adopt(_ new: ReviewSnapshot) {
        loads += 1
        snapshot = keepingEntries(in: new)
    }

    /// Looks again at some rows' files without reloading the list: those marked, when files change
    /// on disk, or the one just opened, whose diff reads the file as it is now.
    func recheck(_ items: [ReviewItem], reader: some ReviewContentReader, marks: ReviewMarks) async {
        guard items.contains(where: { !$0.diskPaths.isEmpty }) else { return }
        let marked = marks.markedPaths(in: reader.reviewScope), previous = snapshot, load = loads
        let new = await Task.detached(priority: .userInitiated) {
            ReviewSnapshot.take(items, reader: reader, marked: marked, reusing: previous)
        }.value
        guard !Task.isCancelled, load == loads else { return }
        snapshot.files.merge(keepingEntries(in: new).files) { $1 }
    }

    private func keepingEntries(in new: ReviewSnapshot) -> ReviewSnapshot {
        var new = new
        for (path, file) in new.files where file.entry == nil {
            if let current = snapshot.files[path], current.isSameState(as: file) {
                new.files[path]?.entry = current.entry
            }
        }
        return new
    }

    func isReviewed(_ item: ReviewItem, scope: String, marks: ReviewMarks) -> Bool {
        change(for: item, scope: scope).map(marks.contains) ?? false
    }

    enum Outcome: Equatable {
        case done
        /// A file on disk isn't what the list was loaded with. Nothing was marked: the person hasn't
        /// seen its content yet, so the list needs a refresh.
        case changedOnDisk
        /// Nothing was marked: the list's first look at the files isn't done.
        case stillLoading
        /// Nothing was marked, and a refresh won't help.
        case unreadable
    }

    /// Marks or unmarks a row.
    func setReviewed(_ reviewed: Bool, _ item: ReviewItem, reader: some ReviewContentReader,
                     marks: ReviewMarks) async -> Outcome {
        let scope = reader.reviewScope
        if !reviewed {
            if let change = change(for: item, scope: scope) { marks.set(change, reviewed: false) }
            return .done
        }
        let paths = item.diskPaths
        if !paths.isEmpty {
            guard loads > 0 else { return .stillLoading }
            let loaded = snapshot
            let now = await Task.detached(priority: .userInitiated) {
                ReviewSnapshot.take([item], reader: reader, marked: [item.path], reusing: loaded)
            }.value
            for path in paths {
                // Compared with the list on screen now, which may have reloaded meanwhile.
                guard let file = now.files[path], let shown = snapshot.files[path],
                      shown.isSameState(as: file) else { return .changedOnDisk }
                guard file.entry != nil else { return .unreadable }
            }
            for path in paths { snapshot.files[path]?.entry = now.files[path]?.entry }
        }
        guard let change = change(for: item, scope: scope) else { return .unreadable }
        marks.set(change, reviewed: true)
        return .done
    }

    private func change(for item: ReviewItem, scope: String) -> ReviewedChange? {
        var change = ReviewedChange(scope: scope, path: item.path, oldPath: item.oldPath)
        func resolve(_ side: ReviewSide, _ entry: WritableKeyPath<ReviewedChange, GitEntry?>) -> Bool {
            switch side {
            case .absent: return true
            case .stored(let stored): change[keyPath: entry] = stored
            case .disk(let path):
                guard let read = snapshot.files[path]?.entry else { return false }
                change[keyPath: entry] = read
            }
            return true
        }
        return resolve(item.before, \.before) && resolve(item.after, \.after) ? change : nil
    }
}

extension ReviewList.Outcome {
    /// What to tell the person when the mark they asked for wasn't made.
    func message(for path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        switch self {
        case .done: return nil
        case .changedOnDisk:
            return "“\(name)” changed on disk after it was listed, so it wasn’t marked as reviewed. The list is refreshing; mark it once you’ve seen the new version."
        case .stillLoading: return "The list is still loading. Mark “\(name)” as reviewed in a moment."
        case .unreadable: return "“\(name)” couldn’t be read, so it can’t be marked as reviewed."
        }
    }
}

/// Moving through a list by what's left to review.
enum ReviewOrder {
    /// The first unreviewed row after `current` in list order, wrapping around; nil when no other
    /// row is left.
    static func nextUnreviewed<ID: Hashable>(after current: ID?, in rows: [ID],
                                             isReviewed: (ID) -> Bool) -> ID? {
        let start = current.flatMap { rows.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        return (rows[start...] + rows[..<start]).first { $0 != current && !isReviewed($0) }
    }
}

extension GitRepository: ReviewContentReader {
    var reviewScope: String { url.standardizedFileURL.path }

    func reviewEntries(atPaths paths: [String]) -> [String: GitEntry] {
        let prefix = url.path.hasSuffix("/") ? url.path : url.path + "/"
        let relative = paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        return Dictionary(uniqueKeysWithValues: workingEntries(paths: relative).map { (prefix + $0.key, $0.value) })
    }

    /// The row's sides for a reviewed mark, or nil when its listing didn't say what they are.
    func reviewItem(for file: GitChangedFile) -> ReviewItem? {
        guard let entries = file.entries else { return nil }
        func side(_ entry: GitEntry?) -> ReviewSide {
            guard let entry else { return .absent }
            return entry.isUnread ? .disk(path: ComparisonSource.workingCopyPath(repo: url, path: file.path))
                                  : .stored(entry)
        }
        return ReviewItem(path: file.path, oldPath: file.oldPath, before: side(entries.before), after: side(entries.after))
    }
}
