import Foundation
import Observation

/// The working state of a 3-way merge: the three sources, the hunk and line-style choices, and
/// the Result text. A reference type retained by `Comparison` (like `PastedTextDocument`), so the
/// user's work survives the detail view being torn down when they switch to another sidebar item
/// and back. It is not persisted across launches.
@Observable
final class MergeSession {
    enum Presentation: Hashable { case review, result }

    let base: ComparisonSource
    let left: ComparisonSource
    let right: ComparisonSource
    /// Set when `git mergetool` opened the merge: Save writes here without asking where.
    let output: URL?
    /// The `--wait` launcher this merge answers; once it has gone, Save stops writing to `output`.
    var waitToken: String?

    private(set) var hunks: [MergeHunk] = []
    private(set) var loadError: String?
    private(set) var loaded = false
    private(set) var lineEnding = "\n"
    private(set) var finalNewline = false
    var presentation = Presentation.review
    private(set) var resultText = ""
    private(set) var resultDirty = false
    private(set) var baseLineStyle = TextLineStyle(ending: "\n", finalNewline: false)
    private(set) var leftLineStyle = TextLineStyle(ending: "\n", finalNewline: false)
    private(set) var rightLineStyle = TextLineStyle(ending: "\n", finalNewline: false)
    private(set) var lineStyleConflict = false
    /// A hunk choice, line-style choice, or Result edit made since the last load or save.
    private(set) var hasUnsavedChanges = false
    /// The last save to `output` left no conflict markers: what git mergetool's exit status reports.
    private(set) var outputResolved = false
    /// What differs between Left and Right in each conflict card, by hunk id. Computed once per
    /// load, so it still applies when undo brings a resolved conflict back.
    private(set) var conflictHighlights: [UUID: MergeConflictHighlights] = [:]
    /// Where Review hunk choices and line-ending choices register their undo (Edit ▸ Undo, ⌘Z).
    /// `MergeView` sets the window's undo manager here while Review is on screen. The Result
    /// editor keeps its own undo stack for typing. Nil means choices aren't undoable.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var loadToken: UUID?

    init(base: ComparisonSource, left: ComparisonSource, right: ComparisonSource, output: URL? = nil) {
        self.base = base
        self.left = left
        self.right = right
        self.output = output
    }

    var unresolvedConflicts: Int {
        hunks.filter { $0.isConflict && !$0.resolved }.count + (lineStyleConflict ? 1 : 0)
    }

    /// True until the first load has finished (or after a failed one), unless a load is running.
    /// A view appearing again for an already-loaded session must not reload and wipe the work.
    var needsLoad: Bool { !loaded && loadToken == nil }

    /// Save writes straight to `output`: git mergetool named it and is still waiting on the answer.
    /// If the launcher was interrupted, git may have moved on, so Save asks where instead.
    var savesToOutput: Bool {
        guard output != nil else { return false }
        return waitToken.map { CommandLineWait.isWaiting(token: $0) } ?? true
    }

    var defaultSaveName: String {
        if let output { return output.lastPathComponent }
        if case .file(let url) = left { return url.lastPathComponent }
        if case .file(let url) = base { return url.lastPathComponent }
        return "merged.txt"
    }

    /// Reads the three sources and runs the merge, replacing every choice and edit.
    @MainActor
    func load() async {
        let token = UUID()
        loadToken = token
        loaded = false
        loadError = nil
        // The caller has already agreed to discard any work, so a failed reload must not leave
        // the session claiming unsaved changes it can no longer show or save.
        hasUnsavedChanges = false
        let base = base, left = left, right = right
        // Read all three files and run the diff3 merge off the main actor — for large files this
        // is heavy and would otherwise freeze the UI.
        let outcome: (([MergeHunk], MergeLineStyleDecision, [UUID: MergeConflictHighlights])?, String?)
            = await offMain {
            do {
                let baseText = try base.loadText()
                let leftText = try left.loadText()
                let rightText = try right.loadText()
                let hunks = ThreeWayMerge.merge(base: baseText, left: leftText, right: rightText)
                let style = ThreeWayMerge.lineStyleDecision(base: baseText,
                                                            left: leftText,
                                                            right: rightText)
                let highlights = ThreeWayMerge.conflictHighlights(for: hunks)
                return ((hunks, style, highlights), nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }
        // A newer Refresh supersedes this load. The result is applied even if the view that
        // started it has gone away: it belongs to the session, not the view.
        guard token == loadToken else { return }
        loadToken = nil
        if let result = outcome.0 {
            install(hunks: result.0, style: result.1, highlights: result.2)
        } else {
            loadError = outcome.1
        }
    }

    /// Replaces the merge with freshly computed hunks. `highlights` defaults to computing them here;
    /// `load()` passes the ones it computed off the main actor.
    @MainActor
    func install(hunks: [MergeHunk], style: MergeLineStyleDecision,
                 highlights: [UUID: MergeConflictHighlights]? = nil) {
        // Undo steps describe the merge being replaced; they must not apply to the new one.
        undoManager?.removeAllActions(withTarget: self)
        self.hunks = hunks
        conflictHighlights = highlights ?? ThreeWayMerge.conflictHighlights(for: hunks)
        lineEnding = style.selected.ending
        finalNewline = style.selected.finalNewline
        baseLineStyle = style.base
        leftLineStyle = style.left
        rightLineStyle = style.right
        lineStyleConflict = style.hasConflict
        resultDirty = false
        synchronizeResult()
        hasUnsavedChanges = false
        loaded = true
    }

    @MainActor
    func resolve(hunk id: MergeHunk.ID, as source: MergeResolution) {
        guard let index = hunks.firstIndex(where: { $0.id == id }),
              source != .unchanged, source != .conflict else { return }
        registerUndo(of: reviewState, named: "Take \(source.label)")
        hunks[index].choose(source)
        hasUnsavedChanges = true
        if !resultDirty { synchronizeResult() }
    }

    @MainActor
    func resolveLineStyle(_ style: TextLineStyle) {
        registerUndo(of: reviewState, named: "Choose Line Ending")
        lineEnding = style.ending
        finalNewline = style.finalNewline
        lineStyleConflict = false
        hasUnsavedChanges = true
        if !resultDirty { synchronizeResult() }
    }

    /// A manual edit in the Result tab. From here on the text is authoritative: hunk and format
    /// choices no longer regenerate it until `resetResultFromReview()`.
    func editResult(_ text: String) {
        // Compare scalars, not `String` equality: canonically equivalent text (é vs e + U+0301)
        // is still a different file once saved.
        guard !text.unicodeScalars.elementsEqual(resultText.unicodeScalars) else { return }
        resultText = text
        resultDirty = true
        hasUnsavedChanges = true
    }

    @MainActor
    func resetResultFromReview() {
        guard resultDirty else { return }
        // Undoable: it throws away hand edits that may have taken a while.
        registerUndo(of: ReviewState(of: self, includingResult: true), named: "Reset from Review")
        resultDirty = false
        synchronizeResult()
        hasUnsavedChanges = true
    }

    /// The current Result has been written to disk.
    func markSaved() {
        hasUnsavedChanges = false
    }

    /// Writes the Result with every line in the merge's chosen line ending: Return in the editor
    /// always types LF, and pasted text keeps its own terminators, so it would otherwise be a mix.
    func write(to url: URL) throws {
        let text = ThreeWayMerge.normalizingLineEndings(resultText, to: lineEnding,
                                                         finalNewline: finalNewline)
        try text.write(to: url, atomically: true, encoding: .utf8)
        hasUnsavedChanges = false
        if url.standardizedFileURL == output?.standardizedFileURL {
            outputResolved = !containsConflictMarkers(text)
        }
    }

    // MARK: - Undo

    /// The Review decisions one undo step restores. Hunk and line-ending choices leave a hand-edited
    /// Result alone, so undoing them must too; only Reset from Review also captures the Result.
    struct ReviewState {
        var hunks: [MergeHunk]
        var lineEnding: String
        var finalNewline: Bool
        var lineStyleConflict: Bool
        var result: (text: String, dirty: Bool)?

        @MainActor
        init(of session: MergeSession, includingResult: Bool = false) {
            hunks = session.hunks
            lineEnding = session.lineEnding
            finalNewline = session.finalNewline
            lineStyleConflict = session.lineStyleConflict
            result = includingResult ? (session.resultText, session.resultDirty) : nil
        }
    }

    @MainActor private var reviewState: ReviewState { ReviewState(of: self) }

    /// Records `state` (taken just before a change) as the step that undoes it.
    @MainActor
    private func registerUndo(of state: ReviewState, named name: String) {
        guard let undoManager else { return }
        // A window's undo manager groups by event; one used directly (tests, scripts) needs a group.
        let ownGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0
        if ownGroup { undoManager.beginUndoGrouping() }
        // The undo manager holds `self` unowned; MergeView clears these steps when it goes away.
        undoManager.registerUndo(withTarget: self) { $0.restore(state, named: name) }
        undoManager.setActionName(name)
        if ownGroup { undoManager.endUndoGrouping() }
    }

    /// Puts back a recorded state, registering the current one so the step can be redone.
    @MainActor
    private func restore(_ state: ReviewState, named name: String) {
        // Called while the undo manager is undoing (or redoing), so this lands on the other stack.
        registerUndo(of: ReviewState(of: self, includingResult: state.result != nil), named: name)
        hunks = state.hunks
        lineEnding = state.lineEnding
        finalNewline = state.finalNewline
        lineStyleConflict = state.lineStyleConflict
        if let result = state.result {
            resultText = result.text
            resultDirty = result.dirty
        }
        hasUnsavedChanges = true
        if !resultDirty { synchronizeResult() }
    }

    private func synchronizeResult() {
        resultText = ThreeWayMerge.mergedText(hunks, lineEnding: lineEnding,
                                               finalNewline: finalNewline)
    }
}

extension MergeSession: Hashable {
    static func == (lhs: MergeSession, rhs: MergeSession) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
