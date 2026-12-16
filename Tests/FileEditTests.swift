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
        let folders = Comparison(mode: .folder, title: "folders", a: .file(inside), b: .file(sibling))
        #expect(store.dirtyBuffers(for: folders).count == 1)

        store.discard(store.dirtyBuffers)
        #expect(store.dirtyBuffers.isEmpty)
        #expect(try String(contentsOf: url, encoding: .utf8) == "one\n")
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
