import Testing
import Foundation
@testable import Differentialis

@Suite("Merge session")
@MainActor
struct MergeSessionTests {
    private func loadedSession(base: String = "value = 1\nshared",
                               left: String = "value = 2\nshared",
                               right: String = "value = 3\nshared") async -> MergeSession {
        let session = MergeSession(base: .text(content: base, name: "base"),
                                   left: .text(content: left, name: "left"),
                                   right: .text(content: right, name: "right"))
        await session.load()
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
}
