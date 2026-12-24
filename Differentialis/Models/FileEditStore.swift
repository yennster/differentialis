import Foundation
import Observation

/// A file as it was read from disk for a text comparison: where an edit to it is written, how its
/// text was encoded, the exact bytes, and the fingerprint a save checks against.
struct EditableFile: Sendable, Equatable {
    /// The file a save writes: a picked symbolic link is resolved to its target.
    var url: URL
    var encoding: TextFileEncoding
    var data: Data
    var text: String
    var fingerprint: FileFingerprint
}

/// Whether one side of a text comparison can take edits (Copy Change, then Save).
enum SideEditing: Sendable, Equatable {
    case editable(EditableFile)
    /// Why not, as a sentence for help text: a git snapshot, an absent side, a link, permissions.
    case readOnly(String)

    var file: EditableFile? {
        if case .editable(let file) = self { return file }
        return nil
    }

    var readOnlyReason: String? {
        if case .readOnly(let reason) = self { return reason }
        return nil
    }
}

/// One side of a text comparison as loaded: its bytes, its text, and whether it can be edited.
struct LoadedTextSide: Sendable {
    var data: Data
    var text: String
    /// Nil for in-memory text (Paste Text's Diff), which never offers file editing.
    var editing: SideEditing?
    /// The encoding was a guess that may be wrong (`TextFileEncoding.isUncertain`), so its text
    /// isn't copied into another file either.
    var textIsUncertain = false
    /// The text is a buffer's unsaved edits, not the file's.
    var isUnsaved = false
    /// What the side was read from, so a later load can tell it needn't read it again. Nil when
    /// that can't be told cheaply.
    var stamp: SideStamp?
}

/// What one side of a comparison was read from, cheap enough to compare instead of reading it
/// again: a file by its fingerprint. Git snapshots and in-memory text go by the source alone, so
/// a ref or the index moving isn't noticed until a refresh (or the other side's file changing).
struct SideStamp: Sendable, Equatable {
    private struct File: Sendable, Equatable {
        /// With links resolved, so a link pointed elsewhere doesn't match.
        var url: URL
        var fingerprint: FileFingerprint
        /// Whether a save could replace it, which decides whether the side can be edited.
        var isWritable: Bool
    }

    private let source: ComparisonSource
    private let file: File?

    /// Nil for a submodule's folder, whose text comes from git rather than from a file.
    init?(of source: ComparisonSource) {
        let url: URL
        switch source {
        case .text, .gitBlob, .empty:
            self.source = source
            file = nil
            return
        case .symlink(let link):
            url = link
        case .file, .workingCopy:
            if let target = FileEditStore.editTarget(for: source) {
                url = target
            } else if case .workingCopy(let repo, let path) = source {
                let fullPath = ComparisonSource.workingCopyPath(repo: repo, path: path)
                guard ComparisonSource.itemType(atPath: fullPath) == .typeSymbolicLink else { return nil }
                url = URL(fileURLWithPath: fullPath, isDirectory: false)
            } else {
                return nil
            }
        }
        self.source = source
        file = File(url: url, fingerprint: FileFingerprint(of: url), isWritable: FileEditStore.canReplace(url))
    }
}

/// A file with unsaved edits that changed on disk: what it looked like when read (or last saved
/// here), and what it looks like now.
struct ChangedUnderEdits: Sendable, Equatable {
    var url: URL
    var read: FileFingerprint
    var onDisk: FileFingerprint
}

/// A file's unsaved text, kept while the comparison showing it is torn down and rebuilt.
@MainActor
@Observable
final class FileEditBuffer {
    /// The file as last read or saved.
    private(set) var file: EditableFile
    private(set) var text: String
    /// The text differs from the file's, by bytes (an NFC-to-NFD change is still a change).
    /// Kept up to date by edits and saves, so views can read it without comparing whole files.
    private(set) var isDirty = false
    /// What the file looked like on disk when Keep Edits dismissed the "changed on disk" banner,
    /// so only a newer change brings it back, wherever the file is shown.
    fileprivate(set) var keptOnDisk: FileFingerprint?

    init(file: EditableFile) {
        self.file = file
        self.text = file.text
    }

    var url: URL { file.url }

    /// The bytes a save would write. Edits are checked as they're made, so this only fails for a
    /// buffer whose encoding stopped round-tripping, which can't happen through `FileEditStore`.
    var encodedText: Data? { file.encoding.encode(text) }

    fileprivate func setText(_ text: String) {
        self.text = text
        isDirty = !text.hasSameBytes(as: file.text)
    }

    fileprivate func markSaved(data: Data, fingerprint: FileFingerprint) {
        file.data = data
        file.text = text
        file.fingerprint = fingerprint
        keptOnDisk = nil
        isDirty = false
    }
}

/// Unsaved edits to files shown in text comparisons, keyed by the file they'll be written to.
/// Owned by `AppModel`, so an edit survives switching to another sidebar item or another file in a
/// changeset, and the same file shows the same edits wherever it is compared. Not persisted:
/// closing what shows it, refreshing it, and quitting ask before dropping unsaved edits.
@MainActor
@Observable
final class FileEditStore {
    private(set) var buffers: [URL: FileEditBuffer] = [:]
    /// Bumped by every edit, undo, save, and discard, so open comparisons reload what they show.
    private(set) var revision = 0
    /// The `revision` the latest `type(_:into:)` made (typing, or Copy Change in the editors), so
    /// an editor's reload waits out a burst of keystrokes but not a save or discard.
    private(set) var typingRevision: Int?

    struct CannotEncode: LocalizedError {
        let name: String
        let encoding: TextFileEncoding
        var errorDescription: String? {
            "“\(name)” is saved as \(encoding.name), which can’t hold some of the copied characters. The file was left unchanged."
        }
    }

    // MARK: - Which file a source edits

    /// The file an edit to `source` would be written to, from its path alone (one `lstat` for a
    /// working copy, plus resolving a picked link). Nil for anything that isn't a file on disk.
    nonisolated static func editTarget(for source: ComparisonSource) -> URL? {
        switch source {
        case .file(let url):
            return url.resolvingSymlinksInPath().standardizedFileURL
        case .workingCopy(let repo, let path):
            let fullPath = ComparisonSource.workingCopyPath(repo: repo, path: path)
            // A working-copy link or submodule reads as text describing it, not as its bytes.
            guard ComparisonSource.itemType(atPath: fullPath) == .typeRegular else { return nil }
            return URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().standardizedFileURL
        case .symlink, .text, .gitBlob, .empty:
            return nil
        }
    }

    /// A save replaces the file, which takes write access to its folder as well.
    nonisolated static func canReplace(_ url: URL) -> Bool {
        let manager = FileManager.default
        return manager.isWritableFile(atPath: url.path)
            && manager.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    /// Whether `side`, an earlier load of `source`, is what `load` would return now, as far as can
    /// be told without reading the file or running git. Blocking (a few file-system calls).
    nonisolated static func isCurrent(_ side: LoadedTextSide, for source: ComparisonSource,
                                      unsaved: (file: EditableFile, text: String)? = nil) -> Bool {
        if let unsaved {
            // The file changing under the edits doesn't change this side, but the other may have
            // changed with it (a checkout).
            return side.isUnsaved && side.text.hasSameBytes(as: unsaved.text)
                && FileFingerprint(of: unsaved.file.url) == unsaved.file.fingerprint
        }
        guard let stamp = side.stamp else { return false }
        return stamp == SideStamp(of: source)
    }

    /// Reads one side of a comparison, or takes `unsaved` text in place of the file's. Blocking
    /// file and git I/O: call it off the main actor.
    nonisolated static func load(_ source: ComparisonSource,
                                 unsaved: (file: EditableFile, text: String)? = nil) throws -> LoadedTextSide {
        if let unsaved {
            let data = unsaved.file.encoding.encode(unsaved.text) ?? Data(unsaved.text.utf8)
            return LoadedTextSide(data: data, text: unsaved.text, editing: .editable(unsaved.file), isUnsaved: true)
        }
        // Before reading, so a write landing mid-read still counts as a change since the load.
        let stamp = SideStamp(of: source)
        if source.isAbsent {
            return LoadedTextSide(data: Data(), text: "",
                                  editing: .readOnly("This side is absent: the file doesn’t exist there."),
                                  stamp: stamp)
        }
        let target = editTarget(for: source)
        let fingerprint = target.map(FileFingerprint.init(of:))
        let data = try source.loadData()
        let decoded = TextFileEncoding.decode(data)
        return LoadedTextSide(data: data, text: decoded.text,
                              editing: editing(for: source, data: data, target: target, fingerprint: fingerprint),
                              textIsUncertain: TextFileEncoding.isUncertain(data, decodedAs: decoded.encoding,
                                                                           text: decoded.text),
                              stamp: stamp)
    }

    nonisolated static func editing(for source: ComparisonSource, data: Data, target: URL?,
                                    fingerprint: FileFingerprint?) -> SideEditing? {
        switch source {
        case .text:
            return nil
        case .empty:
            return .readOnly("This side is absent: the file doesn’t exist there.")
        case .gitBlob where source.checkpointFile != nil:
            return .readOnly("This side is from the checkpoint and can’t be edited.")
        case .gitBlob(_, let ref, _, let label):
            let name = ComparisonSource.isIndexReference(ref) ? "the index" : "“\(label)”"
            return .readOnly("This side is a git snapshot from \(name) and can’t be edited.")
        case .symlink:
            return .readOnly("This side is a symbolic link, compared by the path it points to.")
        case .file, .workingCopy:
            guard let target, let fingerprint else {
                return .readOnly("This side is a symbolic link or submodule, compared by what it points to.")
            }
            guard ComparisonSource.itemType(atPath: target.path) == .typeRegular else {
                return .readOnly("This side isn’t a regular file.")
            }
            guard canReplace(target) else {
                return .readOnly("You don’t have permission to change this file.")
            }
            guard let decoded = TextFileEncoding.roundTripping(data) else {
                return .readOnly("This file’s text encoding can’t be written back without changing bytes nobody edited.")
            }
            guard !TextFileEncoding.isUncertain(data, decodedAs: decoded.encoding, text: decoded.text) else {
                return .readOnly("This file’s text encoding is a guess (not UTF-8, UTF-16, or UTF-32), so copying into it could mix encodings.")
            }
            return .editable(EditableFile(url: target, encoding: decoded.encoding, data: data,
                                          text: decoded.text, fingerprint: fingerprint))
        }
    }

    // MARK: - Reading

    func buffer(for url: URL) -> FileEditBuffer? { buffers[url] }

    /// The unsaved edits for `source`'s file, if it has any.
    func dirtyBuffer(for source: ComparisonSource) -> FileEditBuffer? {
        guard !buffers.isEmpty else { return nil }
        guard let url = Self.editTarget(for: source), let buffer = buffers[url], buffer.isDirty else { return nil }
        return buffer
    }

    /// The buffers, unsaved or clean, for the files `sources` edit, each once.
    func buffers(for sources: [ComparisonSource]) -> [FileEditBuffer] {
        guard !buffers.isEmpty else { return [] }
        var seen = Set<URL>()
        return sources.compactMap { Self.editTarget(for: $0) }
            .filter { seen.insert($0).inserted }
            .compactMap { buffers[$0] }
    }

    /// The unsaved buffers for the files `sources` edit and the files at `shown` (what a comparison
    /// has loaded, which still names a file since deleted), each once.
    func dirtyBuffers(for sources: [ComparisonSource], shown: [URL]) -> [FileEditBuffer] {
        guard !buffers.isEmpty else { return [] }
        var seen = Set<URL>()
        return (shown.compactMap { buffers[$0] } + buffers(for: sources))
            .filter { $0.isDirty && seen.insert($0.url).inserted }
    }

    var dirtyBuffers: [FileEditBuffer] {
        buffers.values.filter { $0.isDirty }.sorted { $0.url.path < $1.url.path }
    }

    /// Unsaved files inside any of `folders` (a folder comparison's sides, a repository).
    func dirtyBuffers(under folders: [URL]) -> [FileEditBuffer] {
        guard !buffers.isEmpty else { return [] }
        let roots = folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return dirtyBuffers.filter { buffer in
            roots.contains { root in buffer.url.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
        }
    }

    /// Unsaved files a comparison shows: its two sides, or for a folder comparison anything under
    /// either folder.
    func dirtyBuffers(for comparison: Comparison) -> [FileEditBuffer] {
        switch comparison.mode {
        // View As ▸ Text can edit a file detected as an image or binary.
        case .text, .markdown, .image, .binary:
            var seen = Set<URL>()
            return [comparison.a, comparison.b].compactMap { dirtyBuffer(for: $0) }
                .filter { seen.insert($0.url).inserted }
        case .folder:
            let folders = [comparison.a, comparison.b].compactMap { source -> URL? in
                if case .file(let url) = source { return url }
                return nil
            }
            return dirtyBuffers(under: folders)
        case .merge, .pasted:
            return []
        }
    }

    /// Those of `buffers` that neither `comparisons` nor anything under `folders` shows.
    func buffers(_ buffers: [FileEditBuffer], notShownIn comparisons: [Comparison],
                 orUnder folders: [URL]) -> [FileEditBuffer] {
        var shown = Set(dirtyBuffers(under: folders).map(\.url))
        for comparison in comparisons { shown.formUnion(dirtyBuffers(for: comparison).map(\.url)) }
        return buffers.filter { !shown.contains($0.url) }
    }

    // MARK: - Editing

    /// Replaces `file`'s text with `text`, as one undoable step named `actionName`. `file` is the
    /// side as the comparison loaded it; an unsaved buffer for it already holds that text. Throws
    /// `CannotEncode` (changing nothing) when the file's encoding can't store the new text.
    func edit(_ file: EditableFile, to text: String, undoManager: UndoManager?, actionName: String) throws {
        guard file.encoding.encode(text) != nil else {
            throw CannotEncode(name: file.url.lastPathComponent, encoding: file.encoding)
        }
        let buffer: FileEditBuffer
        if let existing = buffers[file.url], existing.isDirty {
            buffer = existing
        } else {
            // Nothing unsaved: start from the file as just read, which may be newer than a clean
            // buffer left from earlier. That buffer's undo steps no longer apply, so drop them.
            if buffers[file.url] != nil { undoManager?.removeAllActions(withTarget: self) }
            buffer = FileEditBuffer(file: file)
            buffers[file.url] = buffer
        }
        setText(text, of: file.url, undoManager: undoManager, actionName: actionName)
    }

    /// The buffer holding the text a comparison that read `file` shows and types into: one with
    /// unsaved edits, one made from that same read, or one saved here since (still the file on
    /// disk). Nil when there's none, or only a clean one from a read older than `file`.
    func buffer(showing file: EditableFile) -> FileEditBuffer? {
        guard let buffer = buffers[file.url] else { return nil }
        if buffer.isDirty || buffer.file.fingerprint == file.fingerprint { return buffer }
        // A stat, reached only in the moment between a save and the comparison's reload.
        return FileFingerprint(of: file.url) == buffer.file.fingerprint ? buffer : nil
    }

    /// The text of `file` as typed in a file diff's Edit presentation. Registers no undo step: the
    /// editor keeps its own typing undo. Continues `buffer(showing:)`'s buffer, so typing straight
    /// after a save neither starts over from the pre-save read nor calls the file changed on disk.
    /// Throws `CannotEncode` (changing nothing) when the file's encoding can't store the text.
    func type(_ text: String, into file: EditableFile) throws {
        let before = revision
        if let buffer = buffer(showing: file) {
            guard buffer.file.encoding.encode(text) != nil else {
                throw CannotEncode(name: file.url.lastPathComponent, encoding: buffer.file.encoding)
            }
            setText(text, of: file.url, undoManager: nil, actionName: "Typing")
        } else {
            try edit(file, to: text, undoManager: nil, actionName: "Typing")
        }
        if revision != before { typingRevision = revision }
    }

    private func setText(_ text: String, of url: URL, undoManager: UndoManager?, actionName: String) {
        guard let buffer = buffers[url], !text.hasSameBytes(as: buffer.text) else { return }
        let previous = buffer.text
        if let undoManager {
            // A window's undo manager groups by event; one used directly (tests) needs a group.
            let ownGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0
                && !undoManager.isUndoing && !undoManager.isRedoing
            if ownGroup { undoManager.beginUndoGrouping() }
            // The store lives as long as the app; the comparison clears these steps when it goes.
            // A step belongs to the buffer it was made on: once that buffer is discarded or
            // replaced by a fresh read of the file, its text no longer applies and it does nothing.
            undoManager.registerUndo(withTarget: self) { [weak undoManager, weak buffer] store in
                guard let buffer, store.buffers[url] === buffer else { return }
                store.setText(previous, of: url, undoManager: undoManager, actionName: actionName)
            }
            undoManager.setActionName(actionName)
            if ownGroup { undoManager.endUndoGrouping() }
        }
        buffer.setText(text)
        revision &+= 1
    }

    // MARK: - Saving and discarding

    /// The file was modified, replaced, or removed since it was read (or last saved here).
    func changedOnDisk(_ buffer: FileEditBuffer) -> Bool {
        FileFingerprint(of: buffer.url) != buffer.file.fingerprint
    }

    /// Which of `files`, read for buffers with unsaved edits, have changed on disk since.
    /// Blocking (a stat each).
    nonisolated static func changedOnDisk(_ files: [EditableFile]) -> [ChangedUnderEdits] {
        files.compactMap { file in
            let onDisk = FileFingerprint(of: file.url)
            guard onDisk != file.fingerprint else { return nil }
            return ChangedUnderEdits(url: file.url, read: file.fingerprint, onDisk: onDisk)
        }
    }

    /// The changes still to tell the user about: the file still has the unsaved edits, not saved
    /// over the change since, and Keep Edits hasn't been pressed for this change.
    func needingNotice(_ changes: [ChangedUnderEdits]) -> [ChangedUnderEdits] {
        changes.filter { change in
            guard let buffer = buffers[change.url], buffer.isDirty,
                  buffer.file.fingerprint == change.read else { return false }
            return buffer.keptOnDisk != change.onDisk
        }
    }

    /// Keep Edits: says nothing more about `changes` until the files change again.
    func keepEdits(_ changes: [ChangedUnderEdits]) {
        for change in changes { buffers[change.url]?.keptOnDisk = change.onDisk }
    }

    /// Writes the buffer's text in the file's own encoding, BOM, and line endings (the text keeps
    /// every terminator it had; copied lines take the file's). Prompts live in the view layer.
    func save(_ buffer: FileEditBuffer) throws {
        guard let data = buffer.encodedText else {
            throw CannotEncode(name: buffer.url.lastPathComponent, encoding: buffer.file.encoding)
        }
        try Self.replaceContents(of: buffer.url, with: data)
        buffer.markSaved(data: data, fingerprint: FileFingerprint(of: buffer.url))
        revision &+= 1
    }

    /// Drops unsaved edits; the comparisons showing them go back to the files on disk.
    func discard(_ discarded: [FileEditBuffer]) {
        guard !discarded.isEmpty else { return }
        for buffer in discarded where buffers[buffer.url] === buffer {
            buffers[buffer.url] = nil
        }
        revision &+= 1
    }

    /// Drops buffers with nothing unsaved (left by saving, or by undoing back to the file).
    func discardClean(_ urls: [URL]) {
        for url in urls where buffers[url]?.isDirty == false {
            buffers[url] = nil
        }
    }

    /// Replaces a file's bytes safely: the new bytes are written beside it and swapped in, so a
    /// failure leaves the old file whole, and the file keeps its permissions and other metadata.
    nonisolated static func replaceContents(of url: URL, with data: Data) throws {
        let manager = FileManager.default
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: url, create: true)
        defer { try? manager.removeItem(at: folder) }
        let staged = folder.appendingPathComponent(url.lastPathComponent)
        try data.write(to: staged)
        _ = try manager.replaceItemAt(url, withItemAt: staged)
    }
}
