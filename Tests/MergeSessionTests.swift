import Testing
import Foundation
@testable import Differentialis

@Suite("Merge session")
@MainActor
struct MergeSessionTests {
    private func loadedSession(base: String = "value = 1\nshared",
                               left: String = "value = 2\nshared",
                               right: String = "value = 3\nshared",
                               againstBase: Bool = false) async -> MergeSession {
        let session = MergeSession(base: .text(content: base, name: "base"),
                                   left: .text(content: left, name: "left"),
                                   right: .text(content: right, name: "right"))
        // Not the app's Show Base setting, so tests don't depend on the machine's defaults.
        await session.load(againstBase: againstBase)
        return session
    }

    private func firstConflict(_ session: MergeSession) -> MergeHunk? {
        session.hunks.first { $0.isConflict }
    }

    @Test("a fresh load needs no saving and is not reloaded by a returning view")
    func freshLoad() async {
        let session = await loadedSession()
        #expect(session.loaded)
        #expect(!session.needsLoad)
        #expect(!session.hasUnsavedChanges)
        #expect(session.unresolvedConflicts == 1)
        #expect(session.resultText.contains("<<<<<<< left"))
    }

    @Test("Review's code colors come from the output's name when no source has one, and reset on reload")
    func syntaxTokens() async throws {
        let session = MergeSession(base: .text(content: "let a = 1", name: "base"),
                                   left: .text(content: "let a = 2", name: "left"),
                                   right: .text(content: "let a = 3", name: "right"),
                                   output: URL(fileURLWithPath: "/nonexistent/a.swift"))
        await session.loadSyntax()
        #expect(session.syntax == nil)
        await session.load(againstBase: false)
        #expect(session.syntax == nil)
        #expect(session.resultLanguage == .swift)
        await session.loadSyntax()
        let conflict = try #require(firstConflict(session))
        #expect(session.syntax?.tokens(for: conflict, part: .right, line: 0).map(\.kind) == [.keyword, .number])
        await session.load(againstBase: false)
        #expect(session.syntax == nil)

        let plain = await loadedSession()
        await plain.loadSyntax()
        #expect(plain.syntax == nil)
    }

    @Test("resolving a conflict marks unsaved work and regenerates the Result")
    func resolveConflict() async throws {
        let session = await loadedSession()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeRight)
        #expect(session.hasUnsavedChanges)
        #expect(session.unresolvedConflicts == 0)
        #expect(session.resultText == "value = 3\nshared")
    }

    @Test("choosing Base keeps the hunk re-choosable and still clears the conflict")
    func resolveToBase() async throws {
        let session = await loadedSession()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeBase)
        #expect(session.hasUnsavedChanges)
        #expect(session.unresolvedConflicts == 0)
        #expect(session.resultText == "value = 1\nshared")
        #expect(session.hunks.first { $0.id == conflict.id }?.resolution == .takeBase)

        session.resolve(hunk: conflict.id, as: .takeLeft)
        #expect(session.resultText == "value = 2\nshared")
    }

    @Test("a manual Result edit is kept when hunk choices change, until Reset from Review")
    func manualEditIsAuthoritative() async throws {
        let session = await loadedSession()
        session.editResult("hand written")
        #expect(session.resultDirty)
        #expect(session.hasUnsavedChanges)

        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        #expect(session.resultText == "hand written")

        session.resetResultFromReview()
        #expect(!session.resultDirty)
        #expect(session.resultText == "value = 2\nshared")
    }

    @Test("re-setting the same Result text is not an edit")
    func unchangedEditIsIgnored() async {
        let session = await loadedSession()
        session.editResult(session.resultText)
        #expect(!session.resultDirty)
        #expect(!session.hasUnsavedChanges)
    }

    @Test("a canonically equivalent but different Result is still an edit")
    func equivalentTextIsAnEdit() async {
        let session = await loadedSession(base: "caf\u{E9}", left: "caf\u{E9}", right: "caf\u{E9}")
        session.editResult("cafe\u{301}")
        #expect(session.resultDirty)
        #expect(Array(session.resultText.unicodeScalars) == Array("cafe\u{301}".unicodeScalars))
    }

    @Test("Reset from Review counts as work, and does nothing on an unedited Result")
    func resetCountsAsWork() async {
        let session = await loadedSession()
        session.resetResultFromReview()
        #expect(!session.hasUnsavedChanges)
        session.editResult("hand written")
        session.markSaved()
        session.resetResultFromReview()
        #expect(session.hasUnsavedChanges)
    }

    @Test("a running load is not restarted by a returning view")
    func inFlightLoad() async {
        let session = MergeSession(base: .text(content: "a", name: "base"),
                                   left: .text(content: "b", name: "left"),
                                   right: .text(content: "c", name: "right"))
        #expect(session.needsLoad)
        let load = Task { await session.load() }
        await Task.yield()
        #expect(!session.loaded)
        #expect(!session.needsLoad)
        await load.value
        #expect(session.loaded)
        #expect(!session.needsLoad)
    }

    @Test("a failed reload reports the error, clears unsaved work, and is retried when the view returns")
    func failedLoad() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("differentialis-merge-\(UUID().uuidString).txt")
        try "value = 2\nshared".write(to: url, atomically: true, encoding: .utf8)
        let session = MergeSession(base: .text(content: "value = 1\nshared", name: "base"),
                                   left: .file(url),
                                   right: .text(content: "value = 3\nshared", name: "right"))
        await session.load()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        #expect(session.hasUnsavedChanges)

        try FileManager.default.removeItem(at: url)
        await session.load()
        #expect(session.loadError != nil)
        #expect(!session.loaded)
        #expect(session.needsLoad)
        #expect(!session.hasUnsavedChanges)
    }

    @Test("choosing a line style resolves the format conflict and counts as work")
    func lineStyleChoice() async {
        let session = await loadedSession(base: "a\nb\n", left: "a\r\nb\r\n", right: "a\nb")
        #expect(session.lineStyleConflict)
        session.resolveLineStyle(session.leftLineStyle)
        #expect(!session.lineStyleConflict)
        #expect(session.hasUnsavedChanges)
        #expect(session.resultText == "a\r\nb\r\n")
    }

    @Test("saving clears unsaved work; a later change sets it again")
    func markSaved() async throws {
        let session = await loadedSession()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.markSaved()
        #expect(!session.hasUnsavedChanges)
        session.editResult("more")
        #expect(session.hasUnsavedChanges)
    }

    @Test("reloading discards choices, edits, and the unsaved flag")
    func reloadResets() async throws {
        let session = await loadedSession()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.editResult("hand written")
        session.presentation = .result

        await session.load()
        #expect(!session.hasUnsavedChanges)
        #expect(!session.resultDirty)
        #expect(session.unresolvedConflicts == 1)
        #expect(session.resultText.contains("<<<<<<< left"))
        #expect(session.presentation == .result)
    }

    @Test("a merge comparison keeps one session for its lifetime")
    func comparisonOwnsSession() async throws {
        let comparison = Comparison.merge(base: .text(content: "x", name: "base"),
                                          left: .text(content: "y", name: "left"),
                                          right: .text(content: "z", name: "right"))
        let session = try #require(comparison.mergeSession)
        await session.load()
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeRight)

        // A view rebuilt from the same comparison sees the same, already-resolved session.
        let copy = comparison
        #expect(copy.mergeSession === session)
        #expect(copy.mergeSession?.needsLoad == false)
        #expect(copy.mergeSession?.resultText == "z")
        #expect(Comparison.make(a: .empty(name: "a"), b: .empty(name: "b")).mergeSession == nil)
    }

    @Test("a save notices when the output file changed after the merge loaded")
    func outputChangedOnDisk() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisMergeOutput-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("merged.txt")
        try Data("<<<<<<< ours\n".utf8).write(to: output)

        let session = MergeSession(base: .text(content: "a\n", name: "base"),
                                   left: .text(content: "b\n", name: "left"),
                                   right: .text(content: "c\n", name: "right"),
                                   output: output)
        await session.load()
        #expect(!session.outputChangedOnDisk)

        try Data("resolved by hand, a little longer\n".utf8).write(to: output)
        #expect(session.outputChangedOnDisk)

        // Saving there makes the written file the new reference point.
        try session.write(to: output)
        #expect(!session.outputChangedOnDisk)

        try FileManager.default.removeItem(at: output)
        #expect(session.outputChangedOnDisk)
    }

    @Test("saving over a script through a link keeps it executable and the link a link")
    func saveKeepsPermissionsAndLinks() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("merge-save-\(UUID().uuidString)",
                                                                          isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let script = directory.appendingPathComponent("run.sh")
        try "old\n".write(to: script, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = directory.appendingPathComponent("link.sh")
        try manager.createSymbolicLink(at: link, withDestinationURL: script)

        let session = await loadedSession()
        session.resolveAllRemaining(as: .takeLeft)
        try session.write(to: link)
        #expect(try String(contentsOf: script, encoding: .utf8) == "value = 2\nshared")
        #expect(ComparisonSource.itemType(atPath: link.path) == .typeSymbolicLink)
        let permissions = try manager.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o755)

        // So does a link to a file that isn't there (yet): the file is made, not a copy at the link.
        let missing = directory.appendingPathComponent("missing.txt")
        let dangling = directory.appendingPathComponent("dangling.txt")
        try manager.createSymbolicLink(atPath: dangling.path, withDestinationPath: "missing.txt")
        try session.write(to: dangling)
        #expect(try String(contentsOf: missing, encoding: .utf8) == "value = 2\nshared")
        #expect(ComparisonSource.itemType(atPath: dangling.path) == .typeSymbolicLink)

        // A file that doesn't exist yet is created.
        let new = directory.appendingPathComponent("new.txt")
        try session.write(to: new)
        #expect(try String(contentsOf: new, encoding: .utf8) == "value = 2\nshared")
    }

    @Test("a merge of files in one encoding is saved in it, byte-order mark included")
    func savesInSharedEncoding() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-encoding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func merged(_ encodings: [TextFileEncoding], typing edit: String? = nil) async throws -> MergeSession {
            let texts = ["one\r\ncafé\r\nthree\r\n", "ONE\r\ncafé\r\nthree\r\n", "one\r\ncafé\r\nTHREE\r\n"]
            var urls: [URL] = []
            for (index, text) in texts.enumerated() {
                let url = directory.appendingPathComponent("\(index).txt")
                try #require(encodings[index].encode(text)).write(to: url)
                urls.append(url)
            }
            let session = MergeSession(base: .file(urls[0]), left: .file(urls[1]), right: .file(urls[2]))
            await session.load(againstBase: false)
            if let edit { session.editResult(session.resultText + edit) }
            return session
        }
        let result = "ONE\r\ncafé\r\nTHREE\r\n"
        let output = directory.appendingPathComponent("out.txt")
        let utf16 = TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true)
        let utf8BOM = TextFileEncoding(kind: .utf8, hasBOM: true)
        let latin1 = TextFileEncoding(kind: .latin1, hasBOM: false)
        // The first save makes the file; the rest replace it.
        for encoding in [utf16, utf8BOM, latin1, .utf8] {
            let session = try await merged([encoding, encoding, encoding])
            #expect(session.encoding == encoding)
            #expect(!session.needsUTF8)
            try session.write(to: output)
            #expect(try Data(contentsOf: output) == encoding.encode(result))
        }

        let mixed = try await merged([utf16, utf16, .utf8])
        try mixed.write(to: output)
        #expect(try Data(contentsOf: output) == Data(result.utf8))

        // Latin-1 can't hold an emoji, so nothing is dropped: the file becomes UTF-8.
        let typed = try await merged([latin1, latin1, latin1], typing: "🎉\r\n")
        #expect(typed.needsUTF8)
        try typed.write(to: output)
        #expect(try Data(contentsOf: output) == Data((result + "🎉\r\n").utf8))
    }

    @Test("nearby edits don't block saving, and a choice there answers for the place until undone")
    func nearbyEdits() async throws {
        let session = await loadedSession(base: "timeout = 30\nretries = 3", left: "timeout = 60\nretries = 3",
                                          right: "timeout = 30\nretries = 5")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session.undoManager = undoManager
        #expect(session.nearbyEdits == 1)
        #expect(session.unresolvedConflicts == 0)
        #expect(!session.hasUnsavedChanges)
        #expect(session.resultText == "timeout = 60\nretries = 5")

        session.resolve(hunk: try #require(session.hunks.last?.id), as: .takeBase)
        #expect(session.nearbyEdits == 0)
        undoManager.undo()
        #expect(session.nearbyEdits == 1)
        #expect(!session.hasUnsavedChanges)
        undoManager.redo()
        #expect(session.nearbyEdits == 0)
        undoManager.undo()

        // Keeping what was taken is an answer too, with nothing new to save.
        let first = try #require(session.hunks.first)
        session.resolve(hunk: first.id, as: first.resolution)
        #expect(session.nearbyEdits == 0)
        #expect(!session.hasUnsavedChanges)
        undoManager.undo()
        #expect(session.nearbyEdits == 1)
        #expect(!session.hasUnsavedChanges)
    }

    @Test("a choice answers for its own place only, whichever of the place's edits it's on")
    func nearbyPlacesStayApart() async throws {
        // Left, shared, Right: one place, answered on the shared edit in the middle.
        let linked = await loadedSession(base: "a\nb\nc", left: "A\nB\nc", right: "a\nB\nC")
        #expect(linked.nearbyEdits == 1)
        linked.resolve(hunk: linked.hunks[1].id, as: .takeBase)
        #expect(linked.nearbyEdits == 0)

        // Both on the unmarked edit between two places joins nothing.
        let two = await loadedSession(base: "a\nb\nc\nd\ne", left: "A\nb\nc\nd\nE", right: "a\nB\nC\nD\ne")
        two.resolve(hunk: two.hunks[2].id, as: .takeBoth)
        #expect(two.nearbyEdits == 2)
        two.resolve(hunk: two.hunks[0].id, as: .takeBase)
        #expect(two.nearbyEdits == 1)
    }

    /// A loaded merge of three files with these bytes, in `directory`.
    private func session(of files: [Data], named names: [String] = ["base", "left", "right"],
                         in directory: URL) async throws -> MergeSession {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = names.map { directory.appendingPathComponent($0) }
        for (url, data) in zip(urls, files) { try data.write(to: url) }
        let session = MergeSession(base: .file(urls[0]), left: .file(urls[1]), right: .file(urls[2]))
        await session.load(againstBase: false)
        return session
    }

    @Test("bytes in an older encoding nobody edited survive a merge, and a reload finds a new encoding")
    func legacyBytesAndReload() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Windows-1252 curly quotes, which read as Latin-1 control characters.
        let quoted: [UInt8] = [0x93, 0x61, 0x94, 0x0A]
        func file(_ first: String, _ last: String) -> Data {
            Data(first.utf8) + Data(quoted) + Data(last.utf8)
        }
        let merge = try await session(of: [file("1\n", "2\n"), file("one\n", "2\n"), file("1\n", "two\n")],
                                      in: directory)
        let output = directory.appendingPathComponent("out")
        try merge.write(to: output)
        #expect(try Data(contentsOf: output) == file("one\n", "two\n"))

        for name in ["base", "left", "right"] {
            try Data("“a”\n".utf8).write(to: directory.appendingPathComponent(name))
        }
        await merge.load(againstBase: false)
        #expect(merge.encoding == .utf8)
    }

    @Test("an empty result has no byte-order mark, and marker labels don't force UTF-8")
    func emptyResultAndMarkerLabels() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("merge-labels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marked = TextFileEncoding(kind: .utf8, hasBOM: true)
        let emptied = try await session(of: [try #require(marked.encode("a\n")), Data(),
                                             try #require(marked.encode("b\n"))], in: directory)
        emptied.resolveAllRemaining(as: .takeLeft)
        let output = directory.appendingPathComponent("out")
        try emptied.write(to: output)
        #expect(try Data(contentsOf: output).isEmpty)

        let latin1 = TextFileEncoding(kind: .latin1, hasBOM: false)
        let texts = try ["é", "éa", "éb"].map { try #require(latin1.encode($0)) }
        let conflict = try await session(of: texts, named: ["base", "l — x", "right"], in: directory)
        #expect(conflict.unresolvedConflicts == 1)
        #expect(conflict.resultText.hasPrefix("<<<<<<< left"))
        #expect(!conflict.needsUTF8)
    }

    @Test("a source changed on disk is noticed, but not the merge's own save over it")
    func sourcesChangedOnDisk() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisMergeSources-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = directory.appendingPathComponent("base.txt")
        let left = directory.appendingPathComponent("left.txt")
        let right = directory.appendingPathComponent("right.txt")
        try Data("value = 1\nshared\n".utf8).write(to: base)
        try Data("value = 2\nshared\n".utf8).write(to: left)
        try Data("value = 3\nshared\n".utf8).write(to: right)

        let session = MergeSession(base: .file(base), left: .file(left), right: .file(right))
        #expect(!session.sourcesChangedOnDisk)
        await session.load()
        #expect(!session.sourcesChangedOnDisk)

        try Data("value = 4\nshared, edited elsewhere\n".utf8).write(to: right)
        #expect(session.sourcesChangedOnDisk)
        await session.load()
        #expect(!session.sourcesChangedOnDisk)
        #expect(session.resultText.contains("value = 4"))

        // Saving the merge over Left is the merge's own write.
        try session.write(to: left)
        #expect(!session.sourcesChangedOnDisk)
        try FileManager.default.removeItem(at: base)
        #expect(session.sourcesChangedOnDisk)
        // Ignore on the banner: keep this merge, and stop counting that change.
        session.acknowledgeSourceChanges()
        #expect(!session.sourcesChangedOnDisk)

        // Pasted text and git blobs have no file to watch.
        let pasted = MergeSession(base: .text(content: "a", name: "base"), left: .text(content: "b", name: "left"),
                                  right: .text(content: "c", name: "right"))
        await pasted.load()
        #expect(!pasted.sourcesChangedOnDisk)
    }

    // MARK: - Undo and redo of Review choices

    /// An undo manager used directly, as MergeView's window manager would be: each change is its
    /// own step.
    private func undoable(_ session: MergeSession) -> UndoManager {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        session.undoManager = undoManager
        return undoManager
    }

    @Test("undo and redo step through hunk choices and regenerate the Result")
    func undoRedoHunkChoices() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        #expect(!undoManager.canUndo)

        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.resolve(hunk: conflict.id, as: .takeRight)
        #expect(session.resultText == "value = 3\nshared")
        #expect(undoManager.undoActionName == "Take Right")

        undoManager.undo()
        #expect(session.resultText == "value = 2\nshared")
        #expect(session.hunks.first { $0.id == conflict.id }?.resolution == .takeLeft)
        #expect(undoManager.undoActionName == "Take Left")

        undoManager.undo()
        #expect(session.unresolvedConflicts == 1)
        #expect(session.resultText.contains("<<<<<<<"))
        #expect(!undoManager.canUndo)
        #expect(undoManager.redoActionName == "Take Left")

        undoManager.redo()
        #expect(session.resultText == "value = 2\nshared")
        undoManager.redo()
        #expect(session.resultText == "value = 3\nshared")
        #expect(!undoManager.canRedo)
        #expect(session.hasUnsavedChanges)
    }

    @Test("Resolve All Remaining takes one source for every open conflict, as one undo step")
    func resolveAllRemaining() async throws {
        let session = await loadedSession(base: "a = 1\nshared\nb = 1\nmore\nc = 1",
                                          left: "a = 2\nshared\nb = 2\nmore\nc = 2",
                                          right: "a = 3\nshared\nb = 3\nmore\nc = 3")
        let undoManager = undoable(session)
        let conflicts = session.hunks.filter(\.isConflict).map(\.id)
        #expect(conflicts.count == 3)
        session.resolve(hunk: conflicts[1], as: .takeLeft)

        session.resolveAllRemaining(as: .takeRight)
        #expect(session.unresolvedConflicts == 0)
        // The conflict already chosen keeps its choice.
        #expect(session.resultText == "a = 3\nshared\nb = 2\nmore\nc = 3")
        #expect(undoManager.undoActionName == "Take Right for All Remaining")

        undoManager.undo()
        #expect(session.unresolvedConflicts == 2)
        #expect(session.hunks.first { $0.id == conflicts[1] }?.resolution == .takeLeft)
        undoManager.undo()
        #expect(session.unresolvedConflicts == 3)
        #expect(!session.hasUnsavedChanges)

        undoManager.redo()
        undoManager.redo()
        #expect(session.resultText == "a = 3\nshared\nb = 2\nmore\nc = 3")

        // Nothing left to resolve: no empty undo step.
        session.resolveAllRemaining(as: .takeBase)
        #expect(undoManager.undoActionName == "Take Right for All Remaining")
    }

    @Test("Resolve All Remaining with one source settles the line ending too; Both leaves it")
    func resolveAllRemainingLineStyle() async throws {
        let base = "value = 1\nshared\n", left = "value = 2\r\nshared\r\n", right = "value = 3\nshared"
        let both = await loadedSession(base: base, left: left, right: right)
        #expect(both.unresolvedConflicts == 2)
        both.resolveAllRemaining(as: .takeBothRightFirst)
        #expect(both.lineStyleConflict)
        #expect(both.unresolvedConflicts == 1)
        #expect(both.hunks.first { $0.resolution == .takeBothRightFirst }?.chosen
                == ["value = 3", "value = 2"])
        both.resolveAllRemaining(as: .takeBoth)  // only the line ending is left, and Both can't settle it
        #expect(both.lineStyleConflict)

        let session = await loadedSession(base: base, left: left, right: right)
        session.resolveAllRemaining(as: .takeLeft)
        #expect(session.unresolvedConflicts == 0)
        #expect(session.resultText == "value = 2\r\nshared\r\n")
    }

    @Test("Left, Right, and Base name the sources' line styles; either Both names none")
    func lineStyleForChoice() async {
        let session = await loadedSession(base: "a\nb\n", left: "a\r\nb\r\n", right: "a\nb")
        #expect(session.lineStyle(for: .takeLeft) == session.leftLineStyle)
        #expect(session.lineStyle(for: .takeRight) == session.rightLineStyle)
        #expect(session.lineStyle(for: .takeBase) == session.baseLineStyle)
        #expect(session.lineStyle(for: .takeBoth) == nil)
        #expect(session.lineStyle(for: .takeBothRightFirst) == nil)
        #expect(session.leftLineStyle.label == "CRLF · final newline")
    }

    @Test("the line ending can be changed after it was chosen, or when there was no conflict")
    func changeLineStyleLater() async {
        let session = await loadedSession(base: "a\nb\n", left: "a\nc\n", right: "a\nb\n")
        #expect(!session.lineStyleConflict)
        #expect(session.resultText == "a\nc\n")
        let undoManager = undoable(session)
        session.resolveLineStyle(TextLineStyle(ending: "\r\n", finalNewline: false))
        #expect(session.resultText == "a\r\nc")
        #expect(session.hasUnsavedChanges)
        undoManager.undo()
        #expect(session.resultText == "a\nc\n")
        #expect(!session.hasUnsavedChanges)
    }

    @Test("a choice on unchanged context is ignored")
    func contextIsNotAChoice() async throws {
        let session = await loadedSession()
        let context = try #require(session.hunks.first { !$0.isChange })
        session.resolve(hunk: context.id, as: .takeLeft)
        #expect(session.hunks.first { $0.id == context.id }?.resolution == .unchanged)
        #expect(!session.hasUnsavedChanges)
    }

    @Test("conflict markers name the sides: git's Ours and Theirs, or the file names")
    func markerLabels() async {
        let session = await loadedSession()
        #expect(session.resultText.hasPrefix("<<<<<<< left\n"))

        let repo = URL(fileURLWithPath: "/tmp/repo")
        let git = MergeSession(base: .gitBlob(repo: repo, ref: ":1", path: "a.txt", label: "Base"),
                               left: .gitBlob(repo: repo, ref: ":2", path: "a.txt", label: "Ours"),
                               right: .gitBlob(repo: repo, ref: ":3", path: "a.txt", label: "Theirs"))
        #expect(git.markerLabels.left == "Ours")
        #expect(git.markerLabels.right == "Theirs")

        let files = MergeSession(base: .file(URL(fileURLWithPath: "/tmp/base.txt")),
                                 left: .file(URL(fileURLWithPath: "/tmp/mine.txt")),
                                 right: .text(content: "", name: "Pasted\nText"))
        #expect(files.markerLabels.left == "mine.txt")
        #expect(files.markerLabels.right == "Pasted Text")
    }

    @Test("undoing a line-ending choice brings the format conflict back")
    func undoLineStyle() async {
        let session = await loadedSession(base: "a\nb\n", left: "a\r\nb\r\n", right: "a\nb")
        let undoManager = undoable(session)
        session.resolveLineStyle(session.leftLineStyle)
        #expect(session.resultText == "a\r\nb\r\n")

        undoManager.undo()
        #expect(session.lineStyleConflict)
        #expect(session.unresolvedConflicts == 1)
        undoManager.redo()
        #expect(!session.lineStyleConflict)
        #expect(session.resultText == "a\r\nb\r\n")
    }

    @Test("undoing a hunk choice leaves hand edits to the Result alone")
    func undoKeepsManualEdits() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.editResult("hand written")

        undoManager.undo()
        #expect(session.resultText == "hand written")
        #expect(session.resultDirty)
        #expect(session.unresolvedConflicts == 1)
    }

    @Test("undoing back to the loaded or saved state clears unsaved work")
    func undoToSavedState() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        undoManager.undo()
        #expect(!session.hasUnsavedChanges)
        undoManager.redo()
        #expect(session.hasUnsavedChanges)

        session.markSaved()
        session.resolve(hunk: conflict.id, as: .takeRight)
        #expect(session.hasUnsavedChanges)
        undoManager.undo()
        #expect(!session.hasUnsavedChanges)
        undoManager.undo()
        #expect(session.hasUnsavedChanges)  // back before the save
    }

    @Test("an undone choice under a hand-edited Result is still unsaved work")
    func undoUnderManualEditStaysUnsaved() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.editResult("hand written")
        undoManager.undo()
        #expect(session.hasUnsavedChanges)
    }

    @Test("undo never claims a saved hand-edited Result after Reset from Review regenerated it")
    func undoAfterSavedManualEdit() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.editResult("hand")
        session.markSaved()
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.resetResultFromReview()
        undoManager.undo()
        #expect(session.resultText.contains("<<<<<<<"))
        #expect(session.hasUnsavedChanges)
        undoManager.redo()
        #expect(session.hasUnsavedChanges)
    }

    @Test("choosing what is already chosen leaves no undo step")
    func repeatChoiceIsNotUndoable() async throws {
        let styled = await loadedSession(base: "a\nb\n", left: "a\r\nb\r\n", right: "a\nb")
        let styleUndo = undoable(styled)
        styled.resolveLineStyle(styled.leftLineStyle)
        styled.resolveLineStyle(styled.leftLineStyle)
        styleUndo.undo()
        #expect(!styleUndo.canUndo)

        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        session.resolve(hunk: conflict.id, as: .takeLeft)
        undoManager.undo()
        #expect(!undoManager.canUndo)
    }

    @Test("Reset from Review is not a Review undo step")
    func resetIsNotUndoable() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        session.editResult("hand written")
        session.resetResultFromReview()
        #expect(!undoManager.canUndo)
    }

    @Test("a failed reload drops the undo history")
    func failedReloadClearsUndo() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("differentialis-merge-undo-\(UUID().uuidString).txt")
        try "value = 2\nshared".write(to: url, atomically: true, encoding: .utf8)
        let session = MergeSession(base: .text(content: "value = 1\nshared", name: "base"),
                                   left: .file(url),
                                   right: .text(content: "value = 3\nshared", name: "right"))
        await session.load()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        try FileManager.default.removeItem(at: url)
        await session.load()
        #expect(session.loadError != nil)
        #expect(!undoManager.canUndo)
        #expect(!session.hasUnsavedChanges)
    }

    @Test("reloading clears the undo history; choices without an undo manager still work")
    func reloadClearsUndo() async throws {
        let session = await loadedSession()
        let undoManager = undoable(session)
        let conflict = try #require(firstConflict(session))
        session.resolve(hunk: conflict.id, as: .takeLeft)
        #expect(undoManager.canUndo)

        await session.load()
        #expect(!undoManager.canUndo)

        session.undoManager = nil
        let reloaded = try #require(firstConflict(session))
        session.resolve(hunk: reloaded.id, as: .takeRight)
        #expect(session.resultText == "value = 3\nshared")
    }

    @Test("conflict highlights are kept per hunk for the whole load")
    func conflictHighlightsSurviveResolve() async throws {
        let session = await loadedSession()
        let conflict = try #require(firstConflict(session))
        #expect(session.conflictHighlights[conflict.id]?.left[0] == [8..<9])
        session.resolve(hunk: conflict.id, as: .takeLeft)
        #expect(session.conflictHighlights[conflict.id] != nil)
    }

    @Test("Show Base turned on after a load adds each side against Base, resolved conflicts included")
    func baseHighlightsAfterLoad() async throws {
        let session = await loadedSession(base: "value = 1\nshared\nx = 1",
                                          left: "value = 2\nshared\nx = 2",
                                          right: "value = 3\nshared\nx = 3")
        let conflicts = session.hunks.filter(\.isConflict)
        #expect(conflicts.count == 2)
        #expect(session.conflictIDs == Set(conflicts.map(\.id)))
        // Off, a load runs no diffs against Base.
        #expect(!session.baseHighlightsReady)
        #expect(conflicts.allSatisfy { session.conflictHighlights[$0.id]?.leftFromBase.isEmpty == true })
        // A card resolved before Show Base is turned on can come back with undo, so it gets them too.
        session.resolve(hunk: conflicts[0].id, as: .takeLeft)
        await session.loadBaseHighlights()
        #expect(session.baseHighlightsReady)
        for (conflict, changed) in zip(conflicts, [8..<9, 4..<5]) {
            #expect(session.conflictHighlights[conflict.id]?.leftFromBase[0] == [changed])
            #expect(session.conflictHighlights[conflict.id]?.base[0] == [changed])
            #expect(session.conflictHighlights[conflict.id]?.left[0] == [changed])
        }
        // Resolving the last conflict keeps the toggle's reason to show (undo can bring it back).
        session.resolve(hunk: conflicts[1].id, as: .takeRight)
        #expect(!session.conflictIDs.isEmpty)

        // A reload starts over, with new IDs.
        await session.load(againstBase: false)
        #expect(session.conflictIDs.isDisjoint(with: conflicts.map(\.id)))
        #expect(!session.baseHighlightsReady)
    }

    @Test("with Show Base on, a load computes each side against Base itself")
    func baseHighlightsAtLoad() async throws {
        let session = await loadedSession(againstBase: true)
        let conflict = try #require(firstConflict(session))
        #expect(session.baseHighlightsReady)
        #expect(session.conflictHighlights[conflict.id]?.rightFromBase[0] == [8..<9])
    }

    @Test("Resolve Simple Conflicts takes every simple conflict's auto-merge, as one undo step")
    func resolveSimpleConflicts() async throws {
        let session = await loadedSession(base: "let a = b + c\nshared\nx = 1",
                                          left: "var a = b + c\nshared\nx = 2",
                                          right: "let a = b + d\nshared\nx = 3")
        let undoManager = undoable(session)
        // Never applied on load.
        #expect(session.unresolvedConflicts == 2)
        #expect(session.simpleConflicts == 1)
        #expect(!session.hasUnsavedChanges)

        session.resolveSimpleConflicts()
        #expect(session.unresolvedConflicts == 1)
        #expect(session.simpleConflicts == 0)
        #expect(session.hasUnsavedChanges)
        #expect(session.resultText.hasPrefix("var a = b + d\nshared\n<<<<<<< left"))
        #expect(undoManager.undoActionName == "Resolve Simple Conflicts")
        let simple = try #require(session.hunks.first { $0.resolution == .autoMerged })

        // The choice stays changeable, and the auto-merge can be taken back.
        session.resolve(hunk: simple.id, as: .takeLeft)
        #expect(session.resultText.hasPrefix("var a = b + c\n"))
        #expect(undoManager.undoActionName == "Take Left")
        session.resolve(hunk: simple.id, as: .autoMerged)
        #expect(session.resultText.hasPrefix("var a = b + d\n"))
        #expect(undoManager.undoActionName == "Auto-Merge")

        undoManager.undo()
        undoManager.undo()
        undoManager.undo()
        #expect(session.simpleConflicts == 1)
        #expect(!session.hasUnsavedChanges)

        // Nothing simple left: no empty undo step. Resolve All doesn't take auto-merges.
        session.resolveSimpleConflicts()
        session.resolveSimpleConflicts()
        #expect(undoManager.undoActionName == "Resolve Simple Conflicts")
        let other = try #require(session.hunks.first { $0.isConflict && !$0.resolved })
        session.resolve(hunk: other.id, as: .autoMerged)
        session.resolveAllRemaining(as: .autoMerged)
        #expect(session.unresolvedConflicts == 1)
        #expect(undoManager.undoActionName == "Resolve Simple Conflicts")
    }
}
