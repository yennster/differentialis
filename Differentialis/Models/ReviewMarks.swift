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
        /// Read only for files with a mark.
        var entry: GitEntry?
    }

    var files: [String: File] = [:]

    /// Fingerprints every file on disk among `items` and reads those on `marked` paths, except where
    /// `previous` already read the same unchanged file.
    static func take(_ items: [ReviewItem], reader: some ReviewContentReader, marked: Set<String>,
                     reusing previous: ReviewSnapshot = ReviewSnapshot()) -> ReviewSnapshot {
        var snapshot = ReviewSnapshot()
        var unread: [String] = []
        for item in items {
            if Task.isCancelled { return snapshot }   // The caller drops a cancelled load.
            for path in item.diskPaths where snapshot.files[path] == nil {
                let fingerprint = FileFingerprint(of: URL(fileURLWithPath: path))
                // A folder (a submodule) says nothing about its contents.
                let isFolder = ComparisonSource.itemType(atPath: path) == .typeDirectory
                let known = isFolder ? nil : previous.files[path].flatMap { $0.fingerprint == fingerprint ? $0.entry : nil }
                snapshot.files[path] = File(fingerprint: fingerprint, entry: known)
                if known == nil, marked.contains(item.path) { unread.append(path) }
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

    /// Takes the snapshot of a list that just loaded, keeping what was read since that load began.
    func adopt(_ new: ReviewSnapshot) {
        var new = new
        for (path, file) in snapshot.files where file.entry != nil {
            if let loaded = new.files[path], loaded.entry == nil, loaded.fingerprint == file.fingerprint {
                new.files[path]?.entry = file.entry
            }
        }
        snapshot = new
    }

    func isReviewed(_ item: ReviewItem, scope: String, marks: ReviewMarks) -> Bool {
        change(for: item, scope: scope).map(marks.contains) ?? false
    }

    /// Marks or unmarks a row. Returns false, marking nothing, when a file on disk isn't what the
    /// list was loaded with: the person hasn't seen its content yet, so the list needs a refresh.
    func setReviewed(_ reviewed: Bool, _ item: ReviewItem, reader: some ReviewContentReader,
                     marks: ReviewMarks) async -> Bool {
        let scope = reader.reviewScope
        if !reviewed {
            if let change = change(for: item, scope: scope) { marks.set(change, reviewed: false) }
            return true
        }
        let paths = item.diskPaths
        if !paths.isEmpty {
            let loaded = snapshot
            let now = await Task.detached(priority: .userInitiated) {
                ReviewSnapshot.take([item], reader: reader, marked: [item.path], reusing: loaded)
            }.value
            for path in paths {
                guard let file = now.files[path], file.entry != nil,
                      // Compared with the list on screen now, which may have reloaded meanwhile.
                      snapshot.files[path]?.fingerprint == file.fingerprint else { return false }
            }
            for path in paths { snapshot.files[path]?.entry = now.files[path]?.entry }
        }
        guard let change = change(for: item, scope: scope) else { return false }
        marks.set(change, reviewed: true)
        return true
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
