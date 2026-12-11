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
    @ObservationIgnored private var loadToken: UUID?
    /// `output` as it was when the merge first loaded or the Result was last saved there, so a save
    /// can tell that something else (an editor, `git checkout`, a finished merge) has since written
    /// the file. A reload doesn't retake it: it reads the sources, not `output`, so it says nothing
    /// about whether the file's current contents are safe to replace.
    @ObservationIgnored private var outputFingerprint: FileFingerprint?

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
        if outputFingerprint == nil { outputFingerprint = output.map(FileFingerprint.init(of:)) }
        // Read all three files and run the diff3 merge off the main actor — for large files this
        // is heavy and would otherwise freeze the UI.
        let outcome: (([MergeHunk], MergeLineStyleDecision)?, String?) = await offMain {
            do {
                let baseText = try base.loadText()
                let leftText = try left.loadText()
                let rightText = try right.loadText()
                let hunks = ThreeWayMerge.merge(base: baseText, left: leftText, right: rightText)
                let style = ThreeWayMerge.lineStyleDecision(base: baseText,
                                                            left: leftText,
                                                            right: rightText)
                return ((hunks, style), nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }
        // A newer Refresh supersedes this load. The result is applied even if the view that
        // started it has gone away: it belongs to the session, not the view.
        guard token == loadToken else { return }
        loadToken = nil
        if let result = outcome.0 {
            install(hunks: result.0, style: result.1)
        } else {
            loadError = outcome.1
        }
    }

    func install(hunks: [MergeHunk], style: MergeLineStyleDecision) {
        self.hunks = hunks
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

    func resolve(hunk id: MergeHunk.ID, as source: MergeResolution) {
        guard let index = hunks.firstIndex(where: { $0.id == id }),
              source != .unchanged, source != .conflict else { return }
        hunks[index].choose(source)
        hasUnsavedChanges = true
        if !resultDirty { synchronizeResult() }
    }

    func resolveLineStyle(_ style: TextLineStyle) {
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

    func resetResultFromReview() {
        guard resultDirty else { return }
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
            outputFingerprint = FileFingerprint(of: url)
        }
    }

    private func synchronizeResult() {
        resultText = ThreeWayMerge.mergedText(hunks, lineEnding: lineEnding,
                                               finalNewline: finalNewline)
    }
}

extension MergeSession {
    /// True when `output` has been modified, created, or removed since the merge was loaded (or
    /// last saved there). A stat, cheap enough for the main actor.
    var outputChangedOnDisk: Bool {
        guard let output, let outputFingerprint else { return false }
        return FileFingerprint(of: output) != outputFingerprint
    }
}

/// What a save checks to notice that a file changed underneath it: existence, file number (an
/// atomic rewrite replaces it), size, and modification date.
struct FileFingerprint: Equatable {
    var exists: Bool
    var fileNumber: UInt64?
    var size: UInt64?
    var modified: Date?

    init(of url: URL) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        exists = attributes != nil
        fileNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        size = (attributes?[.size] as? NSNumber)?.uint64Value
        modified = attributes?[.modificationDate] as? Date
    }
}

extension MergeSession: Hashable {
    static func == (lhs: MergeSession, rhs: MergeSession) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
