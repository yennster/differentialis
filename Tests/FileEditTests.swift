import Testing
import Foundation
@testable import Differentialis

@Suite("Text file encodings")
struct TextFileEncodingTests {
    private let sample = "Grüße, 世界 👋\r\nnext line\n"

    @Test("every detected encoding writes the original bytes back", arguments: [
        TextFileEncoding.utf8,
        TextFileEncoding(kind: .utf8, hasBOM: true),
        TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true),
        TextFileEncoding(kind: .utf16BigEndian, hasBOM: true),
        TextFileEncoding(kind: .utf16LittleEndian, hasBOM: false),
        TextFileEncoding(kind: .utf16BigEndian, hasBOM: false),
        TextFileEncoding(kind: .utf32LittleEndian, hasBOM: true),
        TextFileEncoding(kind: .utf32BigEndian, hasBOM: true),
    ])
    func roundTrip(_ encoding: TextFileEncoding) throws {
        let data = try #require(encoding.encode(sample))
        let decoded = try #require(TextFileEncoding.roundTripping(data))
        #expect(decoded.encoding == encoding)
        #expect(decoded.text.hasSameBytes(as: sample))
        #expect(ComparisonSource.decodeText(data).hasSameBytes(as: sample))
    }

    @Test("a BOM is written once, ahead of the text")
    func bomPrefix() throws {
        let utf16 = try #require(TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true).encode("A"))
        #expect([UInt8](utf16) == [0xFF, 0xFE, 0x41, 0x00])
        let utf8 = try #require(TextFileEncoding(kind: .utf8, hasBOM: true).encode("A"))
        #expect([UInt8](utf8) == [0xEF, 0xBB, 0xBF, 0x41])
    }

    @Test("Latin-1 text round-trips, and characters it can't hold are refused rather than replaced")
    func latin1() throws {
        let data = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])   // "café\n" in Latin-1, not valid UTF-8
        let decoded = try #require(TextFileEncoding.roundTripping(data))
        #expect(decoded.encoding == TextFileEncoding(kind: .latin1, hasBOM: false))
        #expect(decoded.text == "café\n")
        #expect(decoded.encoding.encode("café 👋\n") == nil)
    }

    @Test("bytes that decode lossily can't be written back, so the file stays read-only")
    func lossy() {
        // A UTF-8 BOM followed by an invalid UTF-8 byte: decoding replaces it with U+FFFD.
        #expect(TextFileEncoding.roundTripping(Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF, 0x62])) == nil)
    }

    @Test("a decode that was only a guess is flagged, so its text isn't moved between files")
    func uncertainDecodes() {
        func uncertain(_ bytes: [UInt8]) -> Bool {
            let data = Data(bytes)
            let decoded = TextFileEncoding.decode(data)
            return TextFileEncoding.isUncertain(data, decodedAs: decoded.encoding, text: decoded.text)
        }
        #expect(!uncertain(Array("plain\n".utf8)))
        #expect(!uncertain(Array("café\n".utf8)))
        // Latin-1 is the fallback for any bytes, so even real Latin-1 is only a guess.
        #expect(uncertain([0x63, 0x61, 0x66, 0xE9, 0x0A]))
        #expect(uncertain([0x93, 0x68, 0x69, 0x94, 0x0A]))             // Windows-1252 smart quotes
        #expect(uncertain([0xFF, 0xFE, 0x41]))                         // UTF-16 BOM, odd length
        let utf32 = "AB\n".unicodeScalars.flatMap { scalar -> [UInt8] in
            let value = scalar.value
            return [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), 0, 0]
        }
        #expect(uncertain(utf32))                                      // BOM-less UTF-32 LE
    }

    @Test("a UTF-16 text that starts with U+FEFF keeps it")
    func leadingFEFF() throws {
        let encoding = TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true)
        let data = try #require(encoding.encode("\u{FEFF}x"))
        #expect([UInt8](data) == [0xFF, 0xFE, 0xFF, 0xFE, 0x78, 0x00])
    }

    @Test("NFC and NFD spellings keep their own bytes")
    func normalization() throws {
        let nfd = "e\u{301}\n"
        let data = try #require(TextFileEncoding.utf8.encode(nfd))
        #expect(data == Data(nfd.utf8))
        #expect(data != Data("é\n".utf8))
    }
}

@Suite("File edits")
@MainActor
struct FileEditStoreTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileEditTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ data: Data, _ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func editableFile(_ source: ComparisonSource) throws -> EditableFile {
        try #require(try FileEditStore.load(source).editing?.file)
    }

    @Test("an earlier load is current until the file's contents or permissions change")
    func earlierLoadIsCurrent() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "a.txt", in: directory)

        for source in [ComparisonSource.file(url), .workingCopy(repo: directory, path: "a.txt")] {
            let earlier = try FileEditStore.load(source)
            #expect(FileEditStore.isCurrent(earlier, for: source))
            // Same size, but a new modification date.
            try Data("two\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)],
                                                  ofItemAtPath: url.path)
            #expect(!FileEditStore.isCurrent(earlier, for: source))
        }

        // Losing write permission changes whether the side can be edited.
        let writable = try FileEditStore.load(.file(url))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        #expect(!FileEditStore.isCurrent(writable, for: .file(url)))

        let gone = try FileEditStore.load(.file(url))
        #expect(FileEditStore.isCurrent(gone, for: .file(url)))
        try FileManager.default.removeItem(at: url)
        #expect(!FileEditStore.isCurrent(gone, for: .file(url)))
    }

    @Test("an earlier load isn't current for another source, or once unsaved edits come or go")
    func earlierLoadAndUnsavedEdits() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = ComparisonSource.file(try write(Data("one\n".utf8), "a.txt", in: directory))
        let other = ComparisonSource.file(try write(Data("one\n".utf8), "b.txt", in: directory))
        let read = try FileEditStore.load(source)
        #expect(!FileEditStore.isCurrent(read, for: other))

        let file = try editableFile(source)
        let unsaved = try FileEditStore.load(source, unsaved: (file, "typed\n"))
        #expect(FileEditStore.isCurrent(unsaved, for: source, unsaved: (file, "typed\n")))
        #expect(!FileEditStore.isCurrent(unsaved, for: source, unsaved: (file, "typed more\n")))
        #expect(!FileEditStore.isCurrent(unsaved, for: source))
        #expect(!FileEditStore.isCurrent(read, for: source, unsaved: (file, "typed\n")))
        // Changed on disk under the edits: a checkout may have changed the other side too.
        try Data("changed on disk\n".utf8).write(to: file.url)
        #expect(!FileEditStore.isCurrent(unsaved, for: source, unsaved: (file, "typed\n")))
    }

    @Test("an earlier load through a link isn't current once the link points elsewhere")
    func earlierLoadThroughLink() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FileManager.default
        let one = try write(Data("one\n".utf8), "one.txt", in: directory)
        let two = try write(Data("two\n".utf8), "two.txt", in: directory)
        let link = directory.appendingPathComponent("link.txt")
        try manager.createSymbolicLink(at: link, withDestinationURL: one)
        let sources: [ComparisonSource] = [.file(link), .symlink(link), .workingCopy(repo: directory, path: "link.txt")]
        let earlier = try sources.map { try FileEditStore.load($0) }
        for (source, side) in zip(sources, earlier) {
            #expect(FileEditStore.isCurrent(side, for: source))
        }

        try manager.removeItem(at: link)
        try manager.createSymbolicLink(at: link, withDestinationURL: two)
        for (source, side) in zip(sources, earlier) {
            #expect(!FileEditStore.isCurrent(side, for: source))
        }
    }

    /// Undo steps registered directly need their own groups, as a window's undo manager makes.
    private func undoManager() -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }

    @Test("a file on disk is editable; snapshots, absent sides, and links are read-only; pasted text has no editing")
    func editability() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try write(Data("one\n".utf8), "file.txt", in: directory)

        let loaded = try FileEditStore.load(.file(file))
        #expect(loaded.text == "one\n")
        #expect(loaded.editing?.file?.url == file.resolvingSymlinksInPath().standardizedFileURL)
        #expect(loaded.editing?.file?.encoding == .utf8)

        let blob = FileEditStore.editing(for: .gitBlob(repo: directory, ref: "HEAD", path: "file.txt", label: "HEAD"),
                                         data: Data("one\n".utf8), target: nil, fingerprint: nil)
        #expect(blob?.readOnlyReason != nil)
        let index = FileEditStore.editing(for: .gitIndex(repo: directory, path: "file.txt"),
                                          data: Data(), target: nil, fingerprint: nil)
        #expect(index?.readOnlyReason?.contains("index") == true)
        #expect(try FileEditStore.load(.empty(name: "gone")).editing?.readOnlyReason != nil)
        #expect(try FileEditStore.load(.text(content: "pasted", name: "A")).editing == nil)

        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try FileEditStore.load(.symlink(link)).editing?.readOnlyReason != nil)
        // A working copy reads a link as its destination path, so it can't be edited as the file.
        #expect(try FileEditStore.load(.workingCopy(repo: directory, path: "link.txt")).editing?.readOnlyReason != nil)
        #expect(try FileEditStore.load(.workingCopy(repo: directory, path: "file.txt")).editing?.file != nil)
    }

    @Test("a picked symbolic link edits its target, and the link stays a link after saving")
    func pickedLinkSavesTarget() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = try write(Data("old\n".utf8), "target.txt", in: directory)
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let store = FileEditStore()
        let file = try editableFile(.file(link))
        #expect(file.url == target.resolvingSymlinksInPath().standardizedFileURL)
        try store.edit(file, to: "new\n", undoManager: nil, actionName: "Edit")
        try store.save(try #require(store.buffer(for: file.url)))

        #expect(try String(contentsOf: target, encoding: .utf8) == "new\n")
        #expect(ComparisonSource.itemType(atPath: link.path) == .typeSymbolicLink)
    }

    @Test("copying a change into a UTF-16 CRLF file saves it in UTF-16 with its BOM and CRLF endings")
    func savePreservesEncodingAndEndings() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoding = TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true)
        let aURL = try write(Data("alpha\nbeta\ngamma\n".utf8), "a.txt", in: directory)
        let bURL = try write(try #require(encoding.encode("alpha\r\nBETA\r\ngamma\r\n")), "b.txt", in: directory)

        let a = try FileEditStore.load(.file(aURL))
        let b = try FileEditStore.load(.file(bURL))
        let file = try #require(b.editing?.file)
        #expect(file.encoding == encoding)

        let rows = LineDiff.rows(a.text, b.text)
        let hunks = TwoWayMerge.hunks(in: rows)
        #expect(hunks.count == 1)
        let merged = TwoWayMerge.apply(hunks[0], .aToB, a: a.text, b: b.text)
        #expect(merged.b == "alpha\r\nbeta\r\ngamma\r\n")

        let store = FileEditStore()
        try store.edit(file, to: merged.b, undoManager: nil, actionName: "Copy Change to B")
        let buffer = try #require(store.buffer(for: file.url))
        #expect(buffer.isDirty)
        #expect(store.dirtyBuffer(for: .file(bURL)) === buffer)
        // Unsaved, the comparison reads the edit instead of the file.
        let reloaded = try FileEditStore.load(.file(bURL), unsaved: (buffer.file, buffer.text))
        #expect(reloaded.text == merged.b)

        try store.save(buffer)
        #expect(!buffer.isDirty)
        #expect(try Data(contentsOf: bURL) == encoding.encode("alpha\r\nbeta\r\ngamma\r\n"))
        #expect(store.dirtyBuffer(for: .file(bURL)) == nil)
    }

    @Test("saving keeps the file's permissions")
    func savePreservesPermissions() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("#!/bin/sh\necho old\n".utf8), "run.sh", in: directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)

        let store = FileEditStore()
        let file = try editableFile(.file(url))
        try store.edit(file, to: "#!/bin/sh\necho new\n", undoManager: nil, actionName: "Edit")
        try store.save(try #require(store.buffer(for: file.url)))

        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o755)
        #expect(try String(contentsOf: url, encoding: .utf8) == "#!/bin/sh\necho new\n")
    }

    @Test("undo and redo step the edit, and undoing back to the file leaves nothing unsaved")
    func undoRedo() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        let undo = undoManager()
        let file = try editableFile(.file(url))

        try store.edit(file, to: "two\n", undoManager: undo, actionName: "Copy Change to B")
        let buffer = try #require(store.buffer(for: file.url))
        #expect(buffer.isDirty)
        #expect(undo.undoActionName == "Copy Change to B")
        let revision = store.revision

        undo.undo()
        #expect(buffer.text == "one\n")
        #expect(!buffer.isDirty)
        #expect(store.revision != revision)
        #expect(store.dirtyBuffers.isEmpty)

        undo.redo()
        #expect(buffer.text == "two\n")
        #expect(store.dirtyBuffers.map { $0.url } == [file.url])
    }

    @Test("undo steps for discarded edits do nothing, even after the file is edited afresh")
    func undoAfterDiscard() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        let undo = undoManager()

        try store.edit(try editableFile(.file(url)), to: "two\n", undoManager: undo, actionName: "Edit")
        store.discard(store.dirtyBuffers)
        // The file changed on disk meanwhile; a fresh copy starts from it.
        try Data("disk\n".utf8).write(to: url)
        try store.edit(try editableFile(.file(url)), to: "three\n", undoManager: undo, actionName: "Edit")
        let buffer = try #require(store.buffer(for: url.resolvingSymlinksInPath().standardizedFileURL))

        undo.undo()   // the fresh edit: back to what's on disk
        #expect(buffer.text == "disk\n")
        undo.undo()   // the discarded edit: must not bring back its old text
        #expect(buffer.text == "disk\n")
        #expect(!buffer.isDirty)
    }

    @Test("a file in a folder that can't be written is read-only")
    func unwritableFolder() throws {
        let directory = try temporaryDirectory()
        let folder = directory.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try write(Data("one\n".utf8), "file.txt", in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: directory)
        }
        #expect(try FileEditStore.load(.file(url)).editing?.readOnlyReason != nil)
    }

    @Test("an edit that changes nothing leaves no undo step and nothing unsaved")
    func noOpEdit() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("same\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        let undo = undoManager()
        let revision = store.revision
        try store.edit(try editableFile(.file(url)), to: "same\n", undoManager: undo, actionName: "Edit")
        #expect(!undo.canUndo)
        #expect(store.revision == revision)
        #expect(store.dirtyBuffers.isEmpty)
    }

    @Test("text the file's encoding can't hold is refused and changes nothing")
    func cannotEncode() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])
        let url = try write(bytes, "latin.txt", in: directory)
        // A Latin-1 decode is only a guess, so the app leaves such files read-only.
        #expect(try FileEditStore.load(.file(url)).editing?.readOnlyReason != nil)
        // The store still refuses what an encoding can't hold.
        let store = FileEditStore()
        let file = EditableFile(url: url.resolvingSymlinksInPath().standardizedFileURL,
                                encoding: TextFileEncoding(kind: .latin1, hasBOM: false),
                                data: bytes, text: "café\n", fingerprint: FileFingerprint(of: url))
        #expect(throws: FileEditStore.CannotEncode.self) {
            try store.edit(file, to: "café 👋\n", undoManager: nil, actionName: "Edit")
        }
        #expect(store.dirtyBuffers.isEmpty)
        // Latin-1 it can hold is saved as Latin-1.
        try store.edit(file, to: "naïve\n", undoManager: nil, actionName: "Edit")
        try store.save(try #require(store.buffer(for: file.url)))
        #expect(try Data(contentsOf: url) == Data([0x6E, 0x61, 0xEF, 0x76, 0x65, 0x0A]))
    }

    @Test("a save notices the file changed on disk since it was read")
    func changedOnDisk() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        try store.edit(try editableFile(.file(url)), to: "two\n", undoManager: nil, actionName: "Edit")
        let buffer = try #require(store.dirtyBuffers.first)
        #expect(!store.changedOnDisk(buffer))
        try Data("someone else's edit, longer\n".utf8).write(to: url)
        #expect(store.changedOnDisk(buffer))
        try store.save(buffer)
        #expect(!store.changedOnDisk(buffer))
    }

    @Test("a comparison's buffers are found from its sources alone, unsaved or clean, each once")
    func buffersForSources() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let other = try write(Data("other\n".utf8), "other.txt", in: directory)
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let working = ComparisonSource.workingCopy(repo: directory, path: "file.txt")
        let store = FileEditStore()
        #expect(store.buffers(for: [.file(url)]).isEmpty)

        try store.edit(try editableFile(.file(url)), to: "two\n", undoManager: nil, actionName: "Edit")
        let buffer = try #require(store.dirtyBuffers.first)
        // Changed underneath: still found, which is what lets a load raise the banner.
        try Data("someone else's edit, longer\n".utf8).write(to: url)
        let comparisons: [[ComparisonSource]] = [
            [.file(url), .file(other)],
            [.file(other), working],
            [.file(link), .file(url)],
        ]
        for sources in comparisons {
            let found = store.buffers(for: sources)
            #expect(found.count == 1)
            #expect(found.first === buffer)
            #expect(found.allSatisfy { $0.isDirty && store.changedOnDisk($0) })
        }
        // Another file's comparison doesn't pick it up.
        #expect(store.buffers(for: [.file(other), .empty(name: "None")]).isEmpty)

        try store.save(buffer)
        #expect(!buffer.isDirty)
        #expect(store.buffers(for: [.file(url)]).first === buffer)
    }

    @Test("a change under unsaved edits needs a notice until Keep Edits, a save, or a discard")
    func changedUnderEditsNotice() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        /// What a load of the file on both sides would find, from its sources alone.
        func notices() -> [ChangedUnderEdits] {
            let edited = store.buffers(for: [.file(url), .file(url)]).filter { $0.isDirty }.map { $0.file }
            return store.needingNotice(FileEditStore.changedOnDisk(edited))
        }
        try store.edit(try editableFile(.file(url)), to: "mine\n", undoManager: nil, actionName: "Edit")
        #expect(notices().isEmpty)

        try Data("someone else's\n".utf8).write(to: url)
        #expect(notices().count == 1)
        // Asking again (an option changed, the file was opened again) doesn't answer it.
        #expect(notices().count == 1)

        store.keepEdits(notices())
        #expect(notices().isEmpty)
        // More edits don't bring it back; a newer change on disk does.
        let file = try #require(store.dirtyBuffers.first).file
        try store.edit(file, to: "mine, again\n", undoManager: nil, actionName: "Edit")
        #expect(notices().isEmpty)
        try Data("someone else's, a second time\n".utf8).write(to: url)
        let newer = notices()
        #expect(newer.count == 1)

        // Saving over it settles it, also for a change found before the save.
        try store.save(try #require(store.dirtyBuffers.first))
        #expect(notices().isEmpty)
        #expect(store.needingNotice(newer).isEmpty)
        try store.type("typed after saving\n", into: file)
        #expect(!store.dirtyBuffers.isEmpty)
        #expect(store.needingNotice(newer).isEmpty)
        store.discard(store.dirtyBuffers)

        // Keep Edits goes with the edits it was pressed for.
        let read = try editableFile(.file(url))
        try store.edit(read, to: "mine\n", undoManager: nil, actionName: "Edit")
        try Data("someone else's, a third time, longer\n".utf8).write(to: url)
        let third = notices()
        #expect(third.count == 1)
        store.keepEdits(third)
        store.discard(store.dirtyBuffers)
        #expect(store.needingNotice(third).isEmpty)
        try store.edit(read, to: "new edits\n", undoManager: nil, actionName: "Edit")
        #expect(notices() == third)
        store.discard(store.dirtyBuffers)

        // Every deletion looks alike, so one dismissed before a save mustn't hide one after it.
        func deletionNotices() -> [ChangedUnderEdits] {
            store.needingNotice(FileEditStore.changedOnDisk(store.dirtyBuffers.map { $0.file }))
        }
        try store.edit(try editableFile(.file(url)), to: "mine\n", undoManager: nil, actionName: "Edit")
        let buffer = try #require(store.dirtyBuffers.first)
        try FileManager.default.removeItem(at: url)
        store.keepEdits(deletionNotices())
        #expect(deletionNotices().isEmpty)
        try Data("put back\n".utf8).write(to: url)
        try store.save(buffer)
        try store.type("more\n", into: buffer.file)
        #expect(store.dirtyBuffers.first === buffer)
        try FileManager.default.removeItem(at: url)
        #expect(deletionNotices().count == 1)
    }

    @Test("unsaved files are found by comparison and by folder, and discarding drops them")
    func dirtyLookup() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let inside = directory.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let url = try write(Data("one\n".utf8), "file.txt", in: inside)
        let sibling = directory.appendingPathComponent("repo-other", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let store = FileEditStore()
        try store.edit(try editableFile(.file(url)), to: "two\n", undoManager: nil, actionName: "Edit")

        #expect(store.dirtyBuffers(under: [inside]).count == 1)
        #expect(store.dirtyBuffers(under: [directory]).count == 1)
        // A folder whose name merely starts the same isn't a parent.
        #expect(store.dirtyBuffers(under: [sibling]).isEmpty)
        let comparison = Comparison.make(a: .empty(name: "old"), b: .file(url))
        #expect(store.dirtyBuffers(for: comparison).count == 1)
        // Edited through View As ▸ Text.
        for mode in [Comparison.Mode.image, .binary] {
            let viewedAsText = Comparison(mode: mode, title: "file", a: .empty(name: "old"), b: .file(url))
            #expect(store.dirtyBuffers(for: viewedAsText).count == 1)
        }
        let folders = Comparison(mode: .folder, title: "folders", a: .file(inside), b: .file(sibling))
        #expect(store.dirtyBuffers(for: folders).count == 1)

        store.discard(store.dirtyBuffers)
        #expect(store.dirtyBuffers.isEmpty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "one\n")
    }

    @Test("unsaved files are found by source before anything has loaded, each once")
    func dirtyBuffersBeforeLoad() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let clean = try write(Data("one\n".utf8), "clean.txt", in: directory)
        let store = FileEditStore()
        let file = try editableFile(.file(url))
        try store.edit(file, to: "two\n", undoManager: nil, actionName: "Edit")

        // While an option change loads, nothing is shown: Refresh must still find the edits.
        let sources: [ComparisonSource] = [.file(url), .file(clean)]
        #expect(store.dirtyBuffers(for: sources, shown: []).map(\.url) == [file.url])
        #expect(store.dirtyBuffers(for: sources, shown: [file.url]).map(\.url) == [file.url])
        // A deleted working copy is no longer its source's edit target, but is still shown.
        #expect(store.dirtyBuffers(for: [], shown: [file.url]).map(\.url) == [file.url])
        try store.save(try #require(store.buffer(for: file.url)))
        #expect(store.dirtyBuffers(for: sources, shown: [file.url]).isEmpty)
    }

    @Test("edits two tabs show are lost only once both are closing")
    func buffersLostByClosing() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        try store.edit(try editableFile(.file(url)), to: "two\n", undoManager: nil, actionName: "Edit")
        let first = Comparison.make(a: .empty(name: "old"), b: .file(url))
        let second = Comparison.make(a: .file(url), b: .empty(name: "new"))
        let edited = store.dirtyBuffers(for: second)
        #expect(edited.count == 1)

        #expect(store.buffers(edited, notShownIn: [first], orUnder: []).isEmpty)
        #expect(store.buffers(edited, notShownIn: [], orUnder: []).count == 1)
        #expect(store.buffers(edited, notShownIn: [], orUnder: [directory]).isEmpty)
    }

    @Test("typing keeps an unsaved buffer with no undo step, and the editor shows it")
    func typing() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        let file = try editableFile(.file(url))
        #expect(store.buffer(showing: file) == nil)

        let revision = store.revision
        try store.type("one\ntwo\n", into: file)
        #expect(store.typingRevision == store.revision)
        let buffer = try #require(store.buffer(showing: file))
        #expect(buffer.text == "one\ntwo\n")
        #expect(buffer.isDirty)
        #expect(store.revision != revision)
        // Typing back to the file's text leaves nothing unsaved, but the editor still shows it.
        try store.type("one\n", into: file)
        #expect(!buffer.isDirty)
        #expect(store.buffer(showing: file) === buffer)
        #expect(store.dirtyBuffers.isEmpty)
    }

    @Test("typing straight after a save carries on from the saved file, not the read before it")
    func typingAfterSave() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        // The side as the comparison read it, before the save; its reload hasn't landed yet.
        let file = try editableFile(.file(url))
        try store.type("two\n", into: file)
        let buffer = try #require(store.buffer(showing: file))
        try store.save(buffer)
        // A save isn't typing: the editors' reload doesn't wait for more keystrokes.
        #expect(store.typingRevision != store.revision)
        #expect(store.buffer(showing: file) === buffer)

        try store.type("two\nthree\n", into: file)
        let typed = try #require(store.dirtyBuffers.first)
        #expect(typed.file.text == "two\n")
        #expect(!store.changedOnDisk(typed))
        try store.save(typed)
        #expect(try String(contentsOf: url, encoding: .utf8) == "two\nthree\n")
    }

    @Test("a clean buffer from an older read of a file changed on disk isn't shown")
    func staleCleanBuffer() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("one\n".utf8), "file.txt", in: directory)
        let store = FileEditStore()
        let old = try editableFile(.file(url))
        try store.type("two\n", into: old)
        try store.save(try #require(store.buffer(showing: old)))
        // Someone else changes the file; a fresh read shows their text, not the old buffer's.
        try Data("someone else's, longer\n".utf8).write(to: url)
        let fresh = try editableFile(.file(url))
        #expect(store.buffer(showing: fresh) == nil)

        try store.type("mine\n", into: fresh)
        let buffer = try #require(store.buffer(showing: fresh))
        #expect(buffer.file.text == "someone else's, longer\n")
        #expect(!store.changedOnDisk(buffer))
    }

    @Test("typing what the file's encoding can't hold is refused and changes nothing")
    func typingCannotEncode() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])
        let url = try write(bytes, "latin.txt", in: directory)
        let store = FileEditStore()
        let file = EditableFile(url: url.resolvingSymlinksInPath().standardizedFileURL,
                                encoding: TextFileEncoding(kind: .latin1, hasBOM: false),
                                data: bytes, text: "café\n", fingerprint: FileFingerprint(of: url))
        try store.type("café!\n", into: file)
        let buffer = try #require(store.buffer(showing: file))
        #expect(throws: FileEditStore.CannotEncode.self) {
            try store.type("café 👋\n", into: file)
        }
        #expect(buffer.text == "café!\n")
    }

    @Test("a CRLF file's typed line ending is CRLF, and pasted lines are rewritten to it")
    func typedLineEnding() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try write(Data("a\r\nb\r\nc\n".utf8), "crlf.txt", in: directory)
        let file = try editableFile(.file(url))
        // The file's dominant ending, as the editors take it for typed and pasted lines.
        let ending = ThreeWayMerge.lineStyle(of: file.text).ending
        #expect(ending == "\r\n")
        #expect(ThreeWayMerge.normalizingLineEndings("x\ny\rz\r\n", to: ending, finalNewline: false)
                == "x\r\ny\r\nz\r\n")
        #expect(ThreeWayMerge.normalizingLineEndings("no newline", to: ending, finalNewline: false) == "no newline")
    }
}

@Suite("Copy Change row lookup")
struct HunkIndexTests {
    @Test("a row finds the hunk holding its A or B line, and unchanged rows find none")
    func hunkIndex() {
        let rows = LineDiff.rows("a\nb\nc\nd\n", "a\nB\nc\nd\ne\n")
        let hunks = TwoWayMerge.hunks(in: rows)
        #expect(hunks.count == 2)
        #expect(TwoWayMerge.hunkIndex(in: hunks, leftLine: 2, rightLine: 2) == 0)
        #expect(TwoWayMerge.hunkIndex(in: hunks, leftLine: nil, rightLine: 5) == 1)
        #expect(TwoWayMerge.hunkIndex(in: hunks, leftLine: 1, rightLine: 1) == nil)
    }

    @Test("hunks line up one-to-one with the changes ⌘] steps through, whatever lines are ignored",
          arguments: [
            LineMatchOptions(),
            LineMatchOptions(whitespace: .ignoreAll),
            LineMatchOptions(ignoreCase: true),
            LineMatchOptions(ignoreBlankLines: true),
            LineMatchOptions(filters: TextFilterSet([TextFilter(name: "x", pattern: #"\s*x"#)])),
          ])
    func hunksMatchChangeStarts(_ options: LineMatchOptions) {
        let a = "one\n\ntwo  x\nThree\nfour\nfive\n"
        let b = "one\ntwo x\n\nthree\nFOUR!\nsix\nfive\n"
        let rows = LineDiff.rows(a, b, options: options)
        var starts = 0
        var previousChanged = false
        for row in rows {
            if row.kind.isChange && !previousChanged { starts += 1 }
            previousChanged = row.kind.isChange
        }
        let hunks = TwoWayMerge.hunks(in: rows)
        #expect(hunks.count == starts)
        // Every changed row finds its own hunk, and copying each one keeps the other lines.
        for row in rows where row.kind.isChange {
            #expect(TwoWayMerge.hunkIndex(in: hunks, leftLine: row.leftNumber, rightLine: row.rightNumber) != nil)
        }
    }
}
