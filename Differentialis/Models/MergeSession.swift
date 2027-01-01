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
    /// What the Result's conflict markers call Left and Right (`<<<<<<< Ours` … `>>>>>>> Theirs`).
    let markerLabels: (left: String, right: String)
    /// The `--wait` launcher this merge answers; once it has gone, Save stops writing to `output`.
    var waitToken: String?

    private(set) var hunks: [MergeHunk] = []
    private(set) var loadError: String?
    private(set) var loaded = false
    private(set) var lineEnding = "\n"
    private(set) var finalNewline = false
    /// What a save writes the Result in: the sources' own encoding and byte-order mark when they
    /// share them, else UTF-8 (`TextFileEncoding.shared`).
    private(set) var encoding = TextFileEncoding.utf8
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
    /// `conflictHighlights` include each side against Base (Show Base). Computed at load only while
    /// Show Base is on, else by `loadBaseHighlights()` when it's turned on.
    private(set) var baseHighlightsReady = false
    /// The hunks that were conflicts when the merge loaded, resolved since or not.
    private(set) var conflictIDs: Set<UUID> = []
    /// Review's code colors, made by `loadSyntax()` while syntax highlighting is on; nil until then
    /// and for files with no known language.
    private(set) var syntax: MergeSyntax?
    @ObservationIgnored private var syntaxLanguages: MergeSyntax.Languages?
    /// The language the Result editor is colored in: Left's, as Review colors a word-level merge.
    var resultLanguage: SyntaxLanguage? { syntaxLanguages?.left }
    /// Bumped by every install, so highlights computed for an earlier merge are dropped.
    @ObservationIgnored private var installGeneration = 0
    /// Mergiraf, when it's installed and knows this file's language (`findSyntaxMerger`).
    private(set) var syntaxMerger: SyntaxMerger?
    /// Where Review hunk choices and line-ending choices register their undo (Edit ▸ Undo, ⌘Z).
    /// `MergeView` sets the window's undo manager here while the merge is on screen (Review or
    /// Result). The Result editor keeps its own undo stack for typing. Nil means choices aren't
    /// undoable.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Identifies the Review state: every choice or Result edit gets a new one, and undo puts the
    /// old one back, so undoing to what was last saved or loaded clears `hasUnsavedChanges`.
    @ObservationIgnored private var stateID = 0
    @ObservationIgnored private var nextStateID = 1
    @ObservationIgnored private var savedStateID = 0
    /// What each hunk took when the merge loaded, to tell whether choices were made since.
    @ObservationIgnored private var loadedResolutions: [MergeResolution] = []
    @ObservationIgnored private var loadToken: UUID?
    /// `output` as it was when the merge first loaded or the Result was last saved there, so a save
    /// can tell that something else (an editor, `git checkout`, a finished merge) has since written
    /// the file. A reload doesn't retake it: it reads the sources, not `output`, so it says nothing
    /// about whether the file's current contents are safe to replace.
    @ObservationIgnored private var outputFingerprint: FileFingerprint?
    /// Each file-backed source as the last load read it, by real path, so a change made on disk
    /// since then can be noticed (`sourcesChangedOnDisk`). A save over a source retakes that one:
    /// the merge wrote it.
    @ObservationIgnored private var sourceFingerprints: [String: FileFingerprint] = [:]

    init(base: ComparisonSource, left: ComparisonSource, right: ComparisonSource, output: URL? = nil) {
        self.base = base
        self.left = left
        self.right = right
        self.output = output
        markerLabels = ThreeWayMerge.conflictMarkerLabels(left: left.conflictMarkerName,
                                                          right: right.conflictMarkerName)
    }

    var unresolvedConflicts: Int {
        hunks.filter { $0.isConflict && !$0.resolved }.count + (lineStyleConflict ? 1 : 0)
    }

    /// Places where Left and Right edited neighboring lines and both edits were merged, not yet
    /// answered with a choice. They don't block saving or count as conflicts.
    var nearbyEdits: Int { Set(hunks.compactMap(\.nearbyPlace)).count }

    /// Unresolved conflicts whose sides change different parts of the same lines, which Resolve
    /// Simple Conflicts can settle with their word-level merge.
    var simpleConflicts: Int {
        hunks.filter { $0.isConflict && !$0.resolved && $0.autoMerged != nil }.count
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

    /// Reads the three sources and runs the merge, replacing every choice and edit. `againstBase`
    /// computes the Show Base highlights too; nil reads the setting (`MergeNavigation.showBaseKey`).
    @MainActor
    func load(againstBase: Bool? = nil) async {
        let token = UUID()
        loadToken = token
        // Undo steps describe the merge being replaced. Drop them now, not only on success: a
        // failed or still-running reload must not be changed behind its error or spinner.
        undoManager?.removeAllActions(withTarget: self)
        loaded = false
        loadError = nil
        // The caller has already agreed to discard any work, so a failed reload must not leave
        // the session claiming unsaved changes it can no longer show or save.
        hasUnsavedChanges = false
        let base = base, left = left, right = right
        let againstBase = againstBase ?? UserDefaults.standard.bool(forKey: MergeNavigation.showBaseKey)
        if outputFingerprint == nil { outputFingerprint = output.map(FileFingerprint.init(of:)) }
        // Read all three files and run the diff3 merge off the main actor — for large files this
        // is heavy and would otherwise freeze the UI.
        let outputLanguage = output.flatMap { SyntaxLanguage(fileName: $0.lastPathComponent) }
        let outcome: (([MergeHunk], MergeLineStyleDecision, [UUID: MergeConflictHighlights], TextFileEncoding,
                       MergeSyntax.Languages?)?, String?, [String: FileFingerprint])
            = await offMain {
            // Before reading, so a write that lands during the read still counts as a change.
            let fingerprints = MergeSession.fingerprints(of: [base, left, right])
            do {
                let files = [try base.loadData(), try left.loadData(), try right.loadData()]
                let baseText = ComparisonSource.decodeText(files[0])
                let leftText = ComparisonSource.decodeText(files[1])
                let rightText = ComparisonSource.decodeText(files[2])
                let hunks = ThreeWayMerge.merge(base: baseText, left: leftText, right: rightText)
                let style = ThreeWayMerge.lineStyleDecision(base: baseText,
                                                            left: leftText,
                                                            right: rightText)
                let highlights = ThreeWayMerge.conflictHighlights(for: hunks, againstBase: againstBase)
                let languages = MergeSyntax.Languages(left: left.syntaxLanguage(text: leftText),
                                                      base: base.syntaxLanguage(text: baseText),
                                                      right: right.syntaxLanguage(text: rightText),
                                                      fallback: outputLanguage)
                return ((hunks, style, highlights, TextFileEncoding.shared(by: files), languages), nil, fingerprints)
            } catch {
                return (nil, error.localizedDescription, fingerprints)
            }
        }
        // A newer Refresh supersedes this load. The result is applied even if the view that
        // started it has gone away: it belongs to the session, not the view.
        guard token == loadToken else { return }
        loadToken = nil
        sourceFingerprints = outcome.2
        if let result = outcome.0 {
            encoding = result.3
            syntaxLanguages = result.4
            install(hunks: result.0, style: result.1, highlights: result.2, highlightsAgainstBase: againstBase)
        } else {
            loadError = outcome.1
        }
    }

    /// Replaces the merge with freshly computed hunks. `highlights` defaults to computing them here;
    /// `load()` passes the ones it computed off the main actor. `highlightsAgainstBase` says whether
    /// they include each side against Base.
    @MainActor
    func install(hunks: [MergeHunk], style: MergeLineStyleDecision,
                 highlights: [UUID: MergeConflictHighlights]? = nil, highlightsAgainstBase: Bool = false) {
        // Undo steps describe the merge being replaced; they must not apply to the new one.
        undoManager?.removeAllActions(withTarget: self)
        self.hunks = hunks
        conflictHighlights = highlights
            ?? ThreeWayMerge.conflictHighlights(for: hunks, againstBase: highlightsAgainstBase)
        baseHighlightsReady = highlightsAgainstBase
        conflictIDs = Set(hunks.filter(\.isConflict).map(\.id))
        installGeneration &+= 1
        syntax = nil
        lineEnding = style.selected.ending
        finalNewline = style.selected.finalNewline
        baseLineStyle = style.base
        leftLineStyle = style.left
        rightLineStyle = style.right
        lineStyleConflict = style.hasConflict
        resultDirty = false
        synchronizeResult()
        hasUnsavedChanges = false
        stateID = nextStateID; nextStateID += 1
        savedStateID = stateID
        loadedResolutions = hunks.map(\.resolution)
        loaded = true
    }

    /// Adds each side against Base to the conflict highlights, off the main actor, for Show Base
    /// turned on after the merge loaded. Does nothing once they're there; a reload meanwhile wins.
    @MainActor
    func loadBaseHighlights() async {
        guard loaded, !baseHighlightsReady, loadToken == nil else { return }
        let generation = installGeneration
        let conflicts = hunks.filter { conflictIDs.contains($0.id) }
        let highlights = await offMain {
            ThreeWayMerge.conflictHighlights(forConflicts: conflicts, againstBase: true)
        }
        guard generation == installGeneration, loaded, loadToken == nil, !baseHighlightsReady else { return }
        conflictHighlights = highlights
        baseHighlightsReady = true
    }

    /// Tokenizes the merge for Review, off the main actor. Does nothing once it's done or when the
    /// language is unknown; a reload meanwhile wins.
    @MainActor
    func loadSyntax() async {
        guard loaded, syntax == nil, let languages = syntaxLanguages else { return }
        let generation = installGeneration
        let hunks = hunks
        let made = await offMain { MergeSyntax(hunks: hunks, languages: languages) }
        guard generation == installGeneration, loaded else { return }
        syntax = made
    }

    @MainActor
    func resolve(hunk id: MergeHunk.ID, as source: MergeResolution) {
        // Context has no sources to choose between.
        guard let index = hunks.firstIndex(where: { $0.id == id }), hunks[index].isChange,
              source != .unchanged, source != .conflict else { return }
        // Only a simple conflict has a word-level merge to take.
        guard source != .autoMerged || hunks[index].autoMerged != nil else { return }
        // Choosing what's already chosen changes nothing, so it leaves no empty undo step.
        let place = hunks[index].nearbyPlace
        guard hunks[index].resolution != source || !hunks[index].resolved else {
            // Except in a place both sides edited: the choice confirms it. The text stays the same,
            // so there's nothing new to save.
            if place != nil {
                registerUndo(of: reviewState, named: "Take \(source.label)")
                clearNearbyPlace(place)
            }
            return
        }
        registerUndo(of: reviewState, named: source == .autoMerged ? "Auto-Merge" : "Take \(source.label)")
        clearNearbyPlace(place)
        hunks[index].choose(source)
        changed()
        if !resultDirty { synchronizeResult() }
    }

    /// A choice on one hunk of a place both sides edited answers for all of it; undo brings it back.
    private func clearNearbyPlace(_ place: Int?) {
        guard let place else { return }
        for index in hunks.indices where hunks[index].nearbyPlace == place { hunks[index].nearbyPlace = nil }
    }

    @MainActor
    func resolveLineStyle(_ style: TextLineStyle) {
        guard lineStyleConflict || style.ending != lineEnding || style.finalNewline != finalNewline
        else { return }
        registerUndo(of: reviewState, named: "Choose Line Ending")
        lineEnding = style.ending
        finalNewline = style.finalNewline
        lineStyleConflict = false
        changed()
        if !resultDirty { synchronizeResult() }
    }

    /// The source line style a Left, Right, or Base choice stands for, for the line-ending
    /// conflict; nil for choices that aren't one source (either Both).
    func lineStyle(for source: MergeResolution) -> TextLineStyle? {
        switch source {
        case .takeLeft: return leftLineStyle
        case .takeRight: return rightLineStyle
        case .takeBase: return baseLineStyle
        case .takeBoth, .takeBothRightFirst, .autoMerged, .unchanged, .conflict: return nil
        }
    }

    /// Resolves every conflict still waiting for a choice as `source`, in one undo step. Left,
    /// Right, and Base also settle an open line-ending conflict with that source's style; either
    /// Both leaves it, since it names no single style. Conflicts already resolved keep their choice.
    @MainActor
    func resolveAllRemaining(as source: MergeResolution) {
        // Not every conflict has an auto-merge; `resolveSimpleConflicts()` takes the ones that do.
        guard source != .unchanged, source != .conflict, source != .autoMerged else { return }
        let targets = hunks.indices.filter { hunks[$0].isConflict && !hunks[$0].resolved }
        let style = lineStyleConflict ? lineStyle(for: source) : nil
        guard !targets.isEmpty || style != nil else { return }
        registerUndo(of: reviewState, named: "Take \(source.choiceTitle) for All Remaining")
        for index in targets { hunks[index].choose(source) }
        if let style {
            lineEnding = style.ending
            finalNewline = style.finalNewline
            lineStyleConflict = false
        }
        changed()
        if !resultDirty { synchronizeResult() }
    }

    /// Takes the word-level merge for every unresolved simple conflict (`simpleConflicts`), in one
    /// undo step. Never done on load: the person opts in. Each hunk stays changeable afterwards,
    /// and other conflicts and the line-ending choice are left as they are.
    @MainActor
    func resolveSimpleConflicts() {
        let targets = hunks.indices.filter {
            hunks[$0].isConflict && !hunks[$0].resolved && hunks[$0].autoMerged != nil
        }
        guard !targets.isEmpty else { return }
        registerUndo(of: reviewState, named: "Resolve Simple Conflicts")
        for index in targets { hunks[index].choose(.autoMerged) }
        changed()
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
        changed()
    }

    @MainActor
    func resetResultFromReview() {
        guard resultDirty else { return }
        // Not on the Review undo stack: the button is in Result, whose editor answers ⌘Z with its
        // own history, and restoring old hand edits could overwrite ones typed since.
        resultDirty = false
        synchronizeResult()
        changed()
    }

    /// Try Syntax-Aware Merge is on offer: conflicts are open, and the Result has no hand edits that
    /// accepting a proposal would replace.
    var canTrySyntaxMerge: Bool {
        syntaxMerger != nil && loaded && !resultDirty && hunks.contains { $0.isConflict && !$0.resolved }
    }

    /// Looks for Mergiraf, off the main actor, when the merge has conflicts it might help with.
    @MainActor
    func findSyntaxMerger(_ find: @Sendable @escaping () -> SyntaxMerger? = { .installed() }) async {
        guard loaded, !conflictIDs.isEmpty else { return }
        let name = defaultSaveName
        syntaxMerger = await offMain {
            guard let merger = find(), merger.supports(fileName: name) else { return nil }
            return merger
        }
    }

    /// Runs Mergiraf on the three sources as loaded and returns its merge as a proposal, changing
    /// nothing here. Choices made in Review aren't part of it. Throws when it fails, leaves no fewer
    /// conflicts than are open now, or the merge changed meanwhile (`SyntaxMerger.Failure`).
    @MainActor
    func trySyntaxMerge() async throws -> SyntaxMergeProposal {
        guard canTrySyntaxMerge, let syntaxMerger else { throw SyntaxMerger.Failure.outdated }
        let state = stateID
        let hunks = hunks, name = defaultSaveName, labels = resultLabels
        let ending = lineEnding, finalNewline = finalNewline, current = resultText
        let newlines = (base: baseLineStyle.finalNewline, left: leftLineStyle.finalNewline,
                        right: rightLineStyle.finalNewline)
        let conflicts = hunks.filter { $0.isConflict && !$0.resolved }.count
        let replacesChoices = hunks.map(\.resolution) != loadedResolutions
        let outcome: Result<SyntaxMergeProposal, Error> = await offMain {
            Result {
                func text(_ lines: (MergeHunk) -> [String], _ newline: Bool) -> String {
                    let all = hunks.flatMap(lines)
                    return all.joined(separator: "\n") + (newline && !all.isEmpty ? "\n" : "")
                }
                let merged = try syntaxMerger.merge(base: text(\.baseLines, newlines.base),
                                                    left: text(\.leftLines, newlines.left),
                                                    right: text(\.rightLines, newlines.right),
                                                    fileName: name, labels: labels)
                let remaining = SyntaxMerger.conflictCount(in: merged)
                guard remaining < conflicts else { throw SyntaxMerger.Failure.noFewerConflicts }
                var proposed = ThreeWayMerge.normalizingLineEndings(merged, to: ending, finalNewline: finalNewline)
                // Mergiraf ends the file with a newline even when the merge's style is to have none.
                if !finalNewline, proposed.unicodeScalars.suffix(ending.unicodeScalars.count).elementsEqual(ending.unicodeScalars) {
                    proposed.unicodeScalars.removeLast(ending.unicodeScalars.count)
                }
                return SyntaxMergeProposal(text: proposed, remainingConflicts: remaining,
                                           changes: LineDiff.document(current, proposed),
                                           replacesChoices: replacesChoices, stateID: state)
            }
        }
        guard state == stateID, loaded, !resultDirty else { throw SyntaxMerger.Failure.outdated }
        return try outcome.get()
    }

    /// Makes a proposal the Result, as a hand edit would: Reset from Review goes back to the choices.
    /// False when the merge has changed since, and the proposal no longer applies.
    func accept(_ proposal: SyntaxMergeProposal) -> Bool {
        guard proposal.stateID == stateID, loaded, !resultDirty else { return false }
        editResult(proposal.text)
        presentation = .result
        return true
    }

    /// The current Result has been written to disk.
    func markSaved() {
        hasUnsavedChanges = false
        savedStateID = stateID
    }

    /// Writes the Result with every line in the merge's chosen line ending: Return in the editor
    /// always types LF, and pasted text keeps its own terminators, so it would otherwise be a mix.
    /// Text that `encoding` can't hold is written as UTF-8 (the save flow asks first).
    func write(to url: URL) throws {
        let text = ThreeWayMerge.normalizingLineEndings(resultText, to: lineEnding,
                                                         finalNewline: finalNewline)
        // An empty result is an empty file, not a lone byte-order mark.
        let data = text.isEmpty ? Data() : encoding.encode(text) ?? Data(text.utf8)
        let target = Self.linkTarget(of: url)
        if FileManager.default.fileExists(atPath: target.path) {
            // Keeps the file's permissions (a script stays executable), and a link stays a link.
            try FileEditStore.replaceContents(of: target, with: data)
        } else {
            try data.write(to: target, options: .atomic)
        }
        markSaved()
        // Saved over one of the sources: that change is the merge's own, not one to reload for.
        let written = FilePaths.key(FilePaths.canonical(url.path, followingFinalLink: true))
        for path in sourceFingerprints.keys where FilePaths.key(path) == written {
            sourceFingerprints[path] = FileFingerprint(of: URL(fileURLWithPath: path))
        }
        if url.standardizedFileURL == output?.standardizedFileURL {
            outputResolved = !containsConflictMarkers(text)
            outputFingerprint = FileFingerprint(of: url)
        }
    }

    /// The file a write to `url` belongs in: where a symbolic link points, even when nothing is
    /// there yet (`resolvingSymlinksInPath` gives up on such a link).
    static func linkTarget(of url: URL) -> URL {
        var target = url
        for _ in 0..<32 {
            guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) else { break }
            target = URL(fileURLWithPath: path, relativeTo: target.deletingLastPathComponent()).absoluteURL
        }
        return target.resolvingSymlinksInPath()
    }

    /// The Result has a character that `encoding` can't store, such as an emoji typed into a
    /// Latin-1 merge, so it can only be saved as UTF-8. Only Latin-1 has characters it can't store,
    /// and Latin-1 is a guess: the files may be in another older encoding.
    var needsUTF8: Bool { encoding.encode(resultText) == nil }

    // MARK: - Undo

    /// A change was made: it is unsaved work and a new Review state.
    private func changed() {
        stateID = nextStateID; nextStateID += 1
        hasUnsavedChanges = true
    }

    /// The Review decisions one undo step restores. Hand edits to the Result are never part of it:
    /// undoing a choice leaves an edited Result as it is.
    struct ReviewState {
        var hunks: [MergeHunk]
        var lineEnding: String
        var finalNewline: Bool
        var lineStyleConflict: Bool
        /// The state's id, only when the Result was generated from it. With hand edits the saved
        /// file may be those edits, so a restore can never be matched against it.
        var id: Int?

        @MainActor
        init(of session: MergeSession) {
            hunks = session.hunks
            lineEnding = session.lineEnding
            finalNewline = session.finalNewline
            lineStyleConflict = session.lineStyleConflict
            id = session.resultDirty ? nil : session.stateID
        }
    }

    @MainActor private var reviewState: ReviewState { ReviewState(of: self) }

    /// Records `state` (taken just before a change) as the step that undoes it.
    @MainActor
    private func registerUndo(of state: ReviewState, named name: String) {
        guard let undoManager else { return }
        // A window's undo manager groups by event; one used directly (tests, scripts) needs a group.
        // Undo and redo open their own group for the inverse step.
        let ownGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0
            && !undoManager.isUndoing && !undoManager.isRedoing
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
        registerUndo(of: reviewState, named: name)
        hunks = state.hunks
        lineEnding = state.lineEnding
        finalNewline = state.finalNewline
        lineStyleConflict = state.lineStyleConflict
        if !resultDirty { synchronizeResult() }
        if !resultDirty, let id = state.id {
            stateID = id
            hasUnsavedChanges = stateID != savedStateID
        } else {
            // A hand-edited Result stays as it is, or the recorded state had one: either way this
            // isn't known to be what was saved or loaded.
            changed()
        }
    }

    /// `markerLabels`, unless `encoding` can't store them: a file name in a conflict marker mustn't
    /// be what forces the merge into UTF-8.
    private var resultLabels: (left: String, right: String) {
        encoding.encode(markerLabels.left + markerLabels.right) == nil ? ("left", "right") : markerLabels
    }

    private func synchronizeResult() {
        resultText = ThreeWayMerge.mergedText(hunks, lineEnding: lineEnding,
                                               finalNewline: finalNewline, labels: resultLabels)
    }
}

extension MergeSession {
    /// True when `output` has been modified, created, or removed since the merge was loaded (or
    /// last saved there). A stat, cheap enough for the main actor.
    var outputChangedOnDisk: Bool {
        guard let output, let outputFingerprint else { return false }
        return FileFingerprint(of: output) != outputFingerprint
    }

    /// True when a file-backed source has been modified, replaced, or removed since the last load
    /// read it (saving the merge over a source doesn't count). Stats at most three files.
    var sourcesChangedOnDisk: Bool {
        sourceFingerprints.contains { path, fingerprint in
            FileFingerprint(of: URL(fileURLWithPath: path)) != fingerprint
        }
    }

    /// Keeps working on the merge as loaded although its sources changed (the banner's Ignore):
    /// those changes no longer count, so neither a later event nor coming back reloads for them.
    func acknowledgeSourceChanges() {
        for path in sourceFingerprints.keys {
            sourceFingerprints[path] = FileFingerprint(of: URL(fileURLWithPath: path))
        }
    }

    /// The fingerprint of each source that reads a file, by its real path.
    static func fingerprints(of sources: [ComparisonSource]) -> [String: FileFingerprint] {
        var result: [String: FileFingerprint] = [:]
        for path in sources.compactMap({ $0.watchedPath }) where result[path] == nil {
            result[path] = FileFingerprint(of: URL(fileURLWithPath: path))
        }
        return result
    }
}

extension MergeSession: Hashable {
    static func == (lhs: MergeSession, rhs: MergeSession) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
