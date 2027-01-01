import SwiftUI

/// Says what `TextComparisonView` compares when its text was made from files that aren't text (a
/// binary property list as XML), so its header names those files rather than pasted text.
struct TextRendition {
    /// The files the text was made from.
    let a: ComparisonSource
    let b: ComparisonSource
    let language: SyntaxLanguage
    /// Shown when the text is the same on both sides, since the files may still differ.
    let matchMessage: String
    /// ⌘R: reads the files again and passes in new text.
    let refresh: () -> Void
}

struct TextComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource
    /// Set when `a` and `b` are text made from other files. Offers no patch: it couldn't be applied.
    var rendition: TextRendition? = nil
    /// Extra controls appended to the toolbar (the pasted-text comparison's Edit / Diff switch).
    var accessory: AnyView? = nil
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(\.fileModeStatus) private var fileModeStatus
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @State private var document: DiffDocument?
    @AppStorage("diffLayoutUnified") private var unified = false
    /// Where the split columns divide, as a fraction of the view width. Shared across
    /// comparisons and persisted; the PathBar headings track the same value.
    @AppStorage("diffSplitFraction") private var splitFraction = 0.5
    @AppStorage("textWhitespacePolicy") private var whitespacePolicy = WhitespacePolicy.significant
    @AppStorage("textIgnoreCase") private var ignoreCase = false
    @AppStorage("textIgnoreBlankLines") private var ignoreBlankLines = false
    @AppStorage(TextFilter.storageKey) private var textFilters = ""
    @AppStorage(MovedLines.storageKey) private var detectMoves = true
    @State private var expandedGaps: Set<String> = []
    @State private var changeIDs: [UUID] = []
    @State private var currentChange = -1
    @State private var currentChangeID: UUID?
    @State private var loadError: String?
    @State private var formatDifferences: [String] = []
    /// There's no patch to make: the sides are byte-for-byte the same, and not an added, deleted,
    /// or renamed file (whose patch is just its header).
    @State private var textsIdentical = false
    /// Both sides exist and hold the same bytes; unlike `textsIdentical`, also for a renamed file.
    @State private var bytesIdentical = false
    @State private var loadRequest: UUID?
    /// Per-line syntax tokens for both sides; nil for unrecognized languages, and until needed
    /// (`needsSyntax`) while syntax highlighting is off.
    @State private var syntax: SyntaxLines?
    /// Each side's line endings, indexed by line number − 1, for the Show Invisibles badges.
    @State private var lineEndings: (left: [LineEnding?], right: [LineEnding?]) = ([], [])
    /// The widest line number on either side, for sizing the gutters.
    @State private var maxLineNumber = 0
    /// Sideways scrolling for the rows while Wrap Lines is off.
    @State private var horizontalScroll = HorizontalScroll()
    /// Each side as loaded: its text (with any unsaved edits) and whether it can take edits.
    @State private var sides: (a: LoadedTextSide, b: LoadedTextSide)?
    /// The latest sides read, kept while an option change clears the diff, so diffing them again
    /// neither reads the files nor runs git.
    @State private var readSides: ReadSides?
    /// What the latest load was started for, whether or not it finished.
    @State private var requestedKey: LoadKey?
    /// The loaded diff's changes as line ranges, in the order of `changeIDs`, for Copy Change.
    @State private var hunks: [TextHunk] = []
    /// The first row of each change, which carries the copy arrows.
    @State private var changeStartIDs: Set<UUID> = []
    /// What the shown diff was loaded for, so an edit only reloads in place.
    @State private var loadedKey: LoadKey?
    /// A hash of both sides' bytes as shown, so reloading the same files (a refresh, a change on
    /// disk) to the same bytes keeps the view exactly as it is.
    @State private var loadedContent: Int?
    /// Files with unsaved edits that changed on disk since: their edits are still what's shown, and
    /// a banner offers to reload from disk instead, unless Keep Edits dismissed it
    /// (`FileEditStore.needingNotice`). Worked out by every load.
    @State private var changedUnderEdits: [ChangedUnderEdits] = []
    /// After a copy, the change to make current once the re-diff lands (the one taking its place).
    @State private var pendingChangeIndex: Int?
    /// The sources View File was pressed for, on the "No differences" / "formatting differs"
    /// summary. Kept through a refresh or an options change, dropped for other files.
    @State private var unchangedFileSources: [ComparisonSource]?

    /// Rows inside collapsed gaps, by the gap's section ID, so Find and Go to Line can open them.
    @State private var gapByRow: [UUID: String] = [:]

    // Find (⌘F) and Go to Line (⌘L).
    @State private var findVisible = false
    @State private var findQuery = ""
    @State private var findOptions = TextSearchOptions()
    @State private var findMatches: [DiffSearchMatch] = []
    @State private var findHasMore = false
    @State private var findHighlights: [UUID: RowFindHighlights] = [:]
    @State private var findIndex: Int?
    /// ⌘G / ⇧⌘G pressed while Find was closed: the direction to step once the search it started
    /// has matches.
    @State private var pendingFindStep: Int?
    @State private var findFocusRequest = 0
    @State private var goToLineVisible = false
    @State private var goToLineSide = DiffSide.left
    @State private var goToLineFocusRequest = 0
    /// The row Go to Line landed on, marked like the current change.
    @State private var lineTargetID: UUID?
    /// A row to scroll to; the token makes a repeat request for the same row scroll again.
    @State private var scrollTarget: ScrollTarget?
    @State private var scrollCounter = 0
    /// Display position of the current match's row, so a new search (or the same search after a
    /// reload or a layout switch) carries on from there.
    @State private var findAnchor: Int?
    /// The diff the last search ran on, to tell a reload from a new query.
    @State private var findDocument: UUID?
    @FocusState private var findFieldFocused: Bool
    @FocusState private var goToLineFieldFocused: Bool
    @FocusState private var diffFocused: Bool
    /// The change overview ruler's items, rebuilt when the diff, its open gaps, or the layout change.
    @State private var overview = OverviewRuler(items: [])
    /// The diff `overview` was built for.
    @State private var overviewDocument: UUID?
    /// Which part of the list is on screen, for the ruler's viewport box.
    @State private var overviewViewport = OverviewViewport()

    // Edit presentation: both files in editors you type into (`FileTextEditPane`).
    @State private var editing = false
    /// The live diff the editors paint, made by each load while editing.
    @State private var editAnalysis: PastedTextAnalysis?
    /// The `FileEditStore.revision` `editAnalysis` was made at: it describes the editors' text
    /// only while that's still the revision.
    @State private var editAnalysisRevision: Int?
    @State private var editController = PastedTextEditorController()
    /// The editors' current change, an index into `editAnalysis.hunks` (the same changes, in the
    /// same order, as `hunks`).
    @State private var editHunk: Int?
    @State private var editCaret: EditCaret?
    /// After Copy Change in the editors, scroll to the change taking its place once re-diffed.
    @State private var revealEditHunk = false
    /// Each editable file's own line ending (from its text on disk), for Return and pasted text.
    @State private var typedEndings: (a: String?, b: String?) = (nil, nil)

    private struct EditCaret: Equatable {
        var side: PastedTextSide
        var location: Int
    }

    private struct ScrollTarget: Equatable {
        let id: UUID
        let token: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: rendition?.a ?? a, b: rendition?.b ?? b, splitFraction: unified && !editing ? 0.5 : splitFraction) { toolbar }
            Divider().opacity(0.4)
            // Kept up through a reload, so the bars don't flicker or lose what's typed.
            if findVisible {
                FindBar(query: $findQuery, options: $findOptions,
                        matchCount: findMatches.count, hasMoreMatches: findHasMore, currentIndex: findIndex,
                        focusRequest: findFocusRequest, fieldFocused: $findFieldFocused,
                        next: { stepFind(1) }, previous: { stepFind(-1) },
                        close: { findVisible = false; pendingFindStep = nil; diffFocused = true })
                Divider().opacity(0.4)
            }
            if goToLineVisible {
                GoToLineBar(side: $goToLineSide, focusRequest: goToLineFocusRequest,
                            fieldFocused: $goToLineFieldFocused,
                            go: goToLine, close: { goToLineVisible = false; diffFocused = true })
                Divider().opacity(0.4)
            }
            let changed = model.fileEdits.needingNotice(changedUnderEdits)
            if !changed.isEmpty {
                changedUnderEditsBanner(changed)
            }
            content
                .codeFontZoomGesture()
                .task(id: syntaxKey) { await tokenizeIfNeeded() }
        }
        .task(id: taskKey) { await load() }
        // An edit saved in another app reloads the diff, as ⌘R would, but never over unsaved edits.
        .onSourceFilesChange([a, b]) { await reloadAfterDiskChange() }
        .task(id: findKey) { await search() }
        .focusedSceneValue(\.diffCommands, editing ? editCommands : DiffCommandActions(
            nextChange: changeIDs.isEmpty ? nil : { navigate(1) },
            prevChange: changeIDs.isEmpty ? nil : { navigate(-1) },
            toggleLayout: { unified.toggle() },
            expandAllGaps: canFoldGaps && !allGapsExpanded ? { expandAllGaps() } : nil,
            collapseAllGaps: canFoldGaps && !expandedGaps.isEmpty ? { collapseAllGaps() } : nil,
            refresh: { refresh() },
            copyChangeToA: canCopyCurrentChange(.bToA) ? { copyCurrentChange(.bToA) } : nil,
            copyChangeToB: canCopyCurrentChange(.aToB) ? { copyCurrentChange(.aToB) } : nil,
            find: canSearch ? { showFind() } : nil,
            findNext: canSearch ? { stepFind(1) } : nil,
            findPrevious: canSearch ? { stepFind(-1) } : nil,
            goToLine: canSearch ? { showGoToLine() } : nil,
            copyPatch: canPatch ? { copyPatch(currentChangeOnly: false) } : nil,
            copyChangeAsPatch: canPatch && currentChangeID != nil ? { copyPatch(currentChangeOnly: true) } : nil,
            exportPatch: canPatch ? { exportPatch() } : nil,
            save: editedBuffers.isEmpty ? nil : { save() }))
        // Another file in the same view (a folder or changeset list): start it in the diff.
        .onChange(of: [a, b]) { _, _ in
            guard editing else { return }
            editing = false
            editAnalysis = nil
            editHunk = nil
            editCaret = nil
        }
        // Undo steps for copied changes act on this comparison's files; they mustn't stay on the
        // window's undo manager, which every sidebar item shares, once it's gone.
        .onDisappear {
            undoManager?.removeAllActions(withTarget: model.fileEdits)
            model.fileEdits.discardClean(editableURLs)
        }
        .focusable()
        .focused($diffFocused)
        .focusEffectDisabled()
        // Not while typing in the Find or Go to Line field: it takes typed brackets.
        // Nor while editing, where brackets are text (⌘] / ⌘[ still step between changes).
        .onKeyPress("]") { guard !typingInBar, !editing else { return .ignored }; navigate(1); return .handled }
        .onKeyPress("[") { guard !typingInBar, !editing else { return .ignored }; navigate(-1); return .handled }
    }

    /// What a load depends on. The sources themselves, not their labels: two repositories with
    /// the same file at the same ref (or two pasted texts with as many lines) read the same.
    private struct LoadKey: Hashable {
        let a: ComparisonSource
        let b: ComparisonSource
        let options: LineMatchOptions
        /// Highlight Moved Lines.
        let detectMoves: Bool
        let revision: Int
        /// Unsaved file edits (`FileEditStore.revision`): a change here reloads in place.
        let edits: Int
        /// The Edit presentation, whose loads also make the editors' analysis.
        let editing: Bool
        /// The files `a` and `b` are text made from, if they are (`TextRendition`).
        let renditionOf: [ComparisonSource]?

        /// The same comparison, differing at most in its edits and presentation.
        func sameComparison(as other: LoadKey) -> Bool {
            sameFiles(as: other) && revision == other.revision
        }

        /// The same files and options, at most refreshed (`revision`) or edited.
        /// New text made from the same files is those files refreshed.
        func sameFiles(as other: LoadKey) -> Bool {
            renditionOf == other.renditionOf && (renditionOf != nil || (a == other.a && b == other.b)) && options == other.options && detectMoves == other.detectMoves
        }

        /// The same files, refreshed and edited no further: only options or the presentation
        /// differ, which don't change what the sides hold.
        func sameSides(as other: LoadKey) -> Bool {
            a == other.a && b == other.b && revision == other.revision && edits == other.edits
        }
    }

    /// Both sides as a load read them, and their syntax tokens if it made any.
    private struct ReadSides: Sendable {
        var key: LoadKey
        var a: LoadedTextSide
        var b: LoadedTextSide
        var syntax: SyntaxLines?
    }

    /// Syntax highlighting is on for a shown diff that was loaded without tokens.
    private var needsSyntax: Bool {
        Theme.syntaxHighlighting && document != nil && syntax == nil && loadedKey?.editing == false
            && sides.flatMap {
                Self.languages(rendition?.language, a, $0.a.text, b, $0.b.text)
            } != nil
    }

    /// The languages to color the sides in: a rendition's own, else by file name or `#!` line.
    nonisolated private static func languages(_ rendered: SyntaxLanguage?,
                                              _ a: ComparisonSource, _ aText: String,
                                              _ b: ComparisonSource, _ bText: String)
        -> (left: SyntaxLanguage, right: SyntaxLanguage)? {
        if let rendered { return (rendered, rendered) }
        return ComparisonSource.syntaxLanguages(a, text: aText, b, text: bText)
    }

    private struct SyntaxKey: Equatable {
        let document: UUID?
        let needed: Bool
    }

    private var syntaxKey: SyntaxKey {
        SyntaxKey(document: document?.allRows.first?.id, needed: needsSyntax)
    }

    private var taskKey: LoadKey {
        LoadKey(a: a, b: b, options: matchOptions, detectMoves: detectMoves, revision: changesetRevision,
                edits: model.fileEdits.revision, editing: editing,
                renditionOf: rendition.map { [$0.a, $0.b] })
    }

    private var matchOptions: LineMatchOptions {
        LineMatchOptions(whitespace: whitespacePolicy, ignoreCase: ignoreCase,
                         ignoreBlankLines: ignoreBlankLines,
                         filters: .enabled(inStored: textFilters))
    }

    private var typingInBar: Bool { findFieldFocused || goToLineFieldFocused }

    /// A patch needs a loaded diff that changes something. That's exact, not by the line-matching
    /// options: a whitespace-only change hidden by Ignore Whitespace still makes a patch.
    /// So does a change of file mode with no edits.
    private var canPatch: Bool {
        document != nil && (!textsIdentical || fileModeChange != nil) && rendition == nil
    }

    /// Of the files themselves: the text a rendition shows has no mode.
    private var fileModeChange: FileModeChange? { fileModeStatus?.change(shownFiles[0], shownFiles[1]) }

    /// Whether it's known if the file modes match, so "No differences" isn't said too early.
    private var modesKnown: Bool { fileModeStatus?.isLoaded(shownFiles[0], shownFiles[1]) ?? true }

    /// Find and Go to Line work on a loaded diff that has rows to show.
    private var canSearch: Bool {
        guard let document else { return false }
        return !document.isIdentical || viewingUnchangedFile
    }

    /// The diff's collapsed-gap IDs, for Expand All / Collapse All.
    private var gapIDs: [String] {
        document?.sections.compactMap { section in
            if case .gap = section { return section.id } else { return nil }
        } ?? []
    }

    /// Rows are on screen (not a summary placeholder) and some unchanged run can fold.
    private var canFoldGaps: Bool {
        guard let document, !isEmptyFileChange(document), !gapIDs.isEmpty else { return false }
        return !document.isIdentical || viewingUnchangedFile
    }

    private var allGapsExpanded: Bool { gapIDs.allSatisfy(expandedGaps.contains) }

    private func expandAllGaps() { expandedGaps.formUnion(gapIDs) }
    /// Folds every gap, then brings back the change or line the user was on (reopening its gap).
    private func collapseAllGaps() {
        expandedGaps = []
        if let id = lineTargetID ?? currentChangeID { reveal(id) }
    }

    /// Showing an identical or format-only file's lines rather than its summary.
    private var viewingUnchangedFile: Bool { unchangedFileSources == shownFiles }

    /// The files being compared, which the header names.
    private var shownFiles: [ComparisonSource] { [rendition?.a ?? a, rendition?.b ?? b] }

    /// Shows an identical or format-only file's lines, all unfolded.
    private func viewUnchangedFile() {
        unchangedFileSources = shownFiles
        expandAllGaps()
    }

    /// View File for a file with lines to show (not two empty files).
    @ViewBuilder
    private var viewFileButton: some View {
        if let document, !document.allRows.isEmpty {
            Button("View File") { viewUnchangedFile() }
                .foregroundStyle(.primary)
        }
    }

    /// Re-run Find when the query, its options, or the loaded diff changes.
    private struct FindKey: Hashable {
        let visible: Bool
        let query: String
        let options: TextSearchOptions
        let unified: Bool
        let document: UUID?
    }

    private var findKey: FindKey {
        FindKey(visible: findVisible, query: findQuery, options: findOptions, unified: unified,
                document: document?.allRows.first?.id)
    }

    /// Inside an open changeset, refreshing the changeset also reloads this file (its revision is
    /// part of `taskKey`); elsewhere this just reloads the file.
    private func refresh() {
        if let rendition { return rendition.refresh() }
        let edited = editedBuffers
        guard model.fileEdits.confirmDiscarding(edited, before: .reload) else { return }
        // Saved or discarded: either way the copies are no longer this diff's to undo.
        if !edited.isEmpty { undoManager?.removeAllActions(withTarget: model.fileEdits) }
        if let changesetRefresh {
            changesetRefresh()
        } else {
            fileModeStatus?.refresh()
            Task { await load(rereading: true) }
        }
    }

    /// A side's file changed on disk. A side with unsaved edits keeps showing them (the load reads
    /// its buffer, not the file), so only the other side really reloads, and the load raises the
    /// banner. Inside an open changeset its file list refreshes too.
    private func reloadAfterDiskChange() async {
        if let changesetRefresh, changesetRefresh.coversDiskChanges {
            changesetRefresh()
        } else {
            fileModeStatus?.refresh()
            await load(rereading: true)
        }
    }

    private func changedUnderEditsBanner(_ changed: [ChangedUnderEdits]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.modified)
            Text("\(changed.map { $0.url.lastPathComponent }.joined(separator: ", ")) changed on disk. Your unsaved edits are still shown; saving asks before replacing the file.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            Button("Keep Edits") { model.fileEdits.keepEdits(changed) }
                .buttonStyle(.borderless)
                .help("Keep working on your unsaved edits")
            Button("Reload from Disk…") { refresh() }
                .buttonStyle(.glassProminent).tint(Theme.brand)
                .controlSize(.small)
                .help("Re-read the files; asks to save or discard your edits first")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }

    @ViewBuilder
    private var content: some View {
        if editing, let sides {
            editPane(sides)
        } else if let document {
            if isEmptyFileChange(document) {
                emptyFileState(added: a.isAbsent)
            } else if document.isIdentical && !viewingUnchangedFile && formatDifferences.isEmpty {
                if modesKnown {
                    identicalState
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if document.isIdentical && !viewingUnchangedFile {
                formatOnlyState
            } else {
                diffScroll(document)
            }
        } else if let loadError {
            ContentUnavailableView("Couldn’t load files", systemImage: "exclamationmark.triangle", description: Text(loadError))
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A 0-byte file added or deleted: no rows, but exactly one side is absent.
    private func isEmptyFileChange(_ document: DiffDocument) -> Bool {
        document.allRows.isEmpty && a.isAbsent != b.isAbsent
    }

    /// A 0-byte file added or deleted: there are no lines on either side, but it isn't a match.
    private func emptyFileState(added: Bool) -> some View {
        ContentUnavailableView {
            Label(added ? "Empty file added" : "Empty file removed",
                  systemImage: added ? "doc.badge.plus" : "doc.badge.minus")
        } description: {
            Text(added ? "B is an empty file that A doesn’t have." : "A is an empty file that B doesn’t have.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The files' own bytes match, which matching text made from them doesn't show.
    private var sameContents: Bool { bytesIdentical && rendition == nil }

    private var identicalState: some View {
        ContentUnavailableView {
            if fileModeChange != nil {
                // `FileModeBanner` says how. Matching options may be hiding edits too.
                summaryLabel(sameContents ? "Same contents, different file mode" : "Different file mode",
                             systemImage: "lock.doc", color: Theme.modified)
            } else {
                summaryLabel("No differences", systemImage: "checkmark.seal.fill", color: Theme.added)
            }
        } description: {
            Text(fileModeChange != nil && sameContents ? "Every line of A and B matches."
                 : matchOptions.ignoredSummary.map { "A and B match when \($0)." }
                    ?? rendition?.matchMessage ?? "A and B are identical.")
        } actions: {
            viewFileButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Only the symbol takes the color; the words stay as readable as any other text.
    private func summaryLabel(_ title: String, systemImage: String, color: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(color)
        }
    }

    private var formatOnlyState: some View {
        ContentUnavailableView {
            summaryLabel("Text matches, formatting differs", systemImage: "textformat", color: Theme.modified)
        } description: {
            // Name the ignored differences too, so a match under the options isn't mistaken for
            // text that differs only in formatting.
            Text((formatDifferences + [matchOptions.ignoredSummary.map { "Text compared \($0)." }]
                    .compactMap { $0 }).joined(separator: "\n"))
        } actions: {
            // With Show Invisibles on, the lines show each one's ending.
            viewFileButton
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbar: some View {
        if let document {
            if isEmptyFileChange(document) {
                StatChip(text: a.isAbsent ? "Empty file added" : "Empty file removed",
                         color: a.isAbsent ? Theme.added : Theme.removed)
            } else if document.isIdentical && formatDifferences.isEmpty && !modesKnown {
                EmptyView()
            } else if document.isIdentical && formatDifferences.isEmpty && fileModeChange != nil {
                StatChip(text: "Mode changed", color: Theme.modified)
            } else {
                StatChip(text: document.stats.isIdentical && !formatDifferences.isEmpty
                         ? "Formatting differs" : document.stats.summary,
                         color: document.stats.isIdentical && formatDifferences.isEmpty ? Theme.added : .primary)
            }
        }
        editingControls

        HStack(spacing: 6) {
            Button { navigate(-1) } label: { Image(systemName: "chevron.up") }
                .help("Previous change (⌘[)")
                .accessibilityLabel("Previous change")
            Button { navigate(1) } label: { Image(systemName: "chevron.down") }
                .help("Next change (⌘])")
                .accessibilityLabel("Next change")
        }
        .buttonStyle(.borderless)
        .disabled(changeIDs.isEmpty)

        LineMatchingMenu(whitespace: $whitespacePolicy, ignoreCase: $ignoreCase,
                         ignoreBlankLines: $ignoreBlankLines, offersMovedLines: !editing)

        ShowInvisiblesButton()

        if !editing {
            diffLayoutControls
        }

        if canEditFiles || editing {
            GlassSegmentedControl(
                selection: Binding(get: { editing }, set: { setEditing($0) }),
                options: [
                    .init(value: false, title: "Diff", systemImage: "plus.forwardslash.minus"),
                    .init(value: true, title: "Edit", systemImage: "square.and.pencil"),
                ],
                compact: true)
            .fixedSize()
            .help(editing ? "Back to the diff" : "Type in the files, re-diffed as you go")
        }

        FilePropertiesButton(a: rendition?.a ?? a, b: rendition?.b ?? b)

        if let accessory { accessory }
    }

    /// Fold all gaps and Split / Unified: the diff's own, hidden while editing.
    @ViewBuilder
    private var diffLayoutControls: some View {
        Button { allGapsExpanded ? collapseAllGaps() : expandAllGaps() } label: {
            Image(systemName: allGapsExpanded && canFoldGaps ? "rectangle.compress.vertical"
                                                             : "rectangle.expand.vertical")
        }
        .buttonStyle(.borderless)
        .disabled(!canFoldGaps)
        .help(allGapsExpanded && canFoldGaps ? "Collapse All Unchanged Lines" : "Expand All Unchanged Lines")
        .accessibilityLabel(allGapsExpanded && canFoldGaps ? "Collapse all unchanged lines"
                                                           : "Expand all unchanged lines")

        GlassSegmentedControl(
            selection: $unified,
            options: [
                .init(value: false, title: "Split", systemImage: "rectangle.split.2x1"),
                .init(value: true, title: "Unified", systemImage: "list.bullet"),
            ],
            compact: true)
        .fixedSize()
    }

    // MARK: - Diff scroll

    private func diffScroll(_ document: DiffDocument) -> some View {
        // The GeometryReader turns the shared split fraction into a concrete left-column
        // width for every row, so all rows (and the PathBar) divide at the same x.
        let gutter = GutterLayout.current(maxLine: maxLineNumber, copyArrows: copyArrowCount)
        let copy = CopyDirections(toA: copyTarget(.bToA) != nil, toB: copyTarget(.aToB) != nil)
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(document.sections) { section in
                            sectionView(section, leftWidth: unified ? nil : leftColumnWidth(in: geo.size.width),
                                        gutter: gutter, copy: copy)
                        }
                    }
                }
                // The ruler takes its width from the right column, so the split still lines up
                // with the PathBar headings and the column handle, which use the full width.
                // Before the ruler's inset, so the sideways scroll bar stays under the rows.
                .horizontalLineScrolling(horizontalScroll, content: [overviewKey.document?.uuidString ?? "", "\(unified)"])
                .safeAreaInset(edge: .trailing, spacing: 0) {
                    OverviewRulerView(ruler: overview, viewport: overviewViewport) { proxy.overviewScroll($0) }
                }
                .environment(\.copyDiffHunk, { lines in copyPatch(covering: (lines.old, lines.new)) })
                .environment(\.copyDiffChange, copy.toA || copy.toB
                             ? { (lines: HunkLines, direction: TwoWayMerge.Direction) in
                                 copyChange(direction, covering: lines)
                             } : nil)
                .environment(\.revealMovedLines, { side, line in goToLine(line, side: side) })
                .onChange(of: currentChangeID) { _, id in
                    guard let id else { return }
                    revealChangeSideways(id)
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
                // The match itself, not its index: a new query can keep the index and move the match.
                .onChange(of: currentFindMatch) { _, match in
                    guard let match else { return }
                    revealFindMatchSideways(match)
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(target.id, anchor: .center) }
                }
            }
            .overlay(alignment: .topLeading) {
                if !unified {
                    ColumnSplitHandle(fraction: $splitFraction, width: geo.size.width)
                }
            }
        }
        .background(Theme.well)
        // Off the main actor: a long file has a row each, and every gap toggle rebuilds it.
        .task(id: overviewKey) {
            // A new diff: don't draw (or jump to) the old one's ticks while this one builds.
            let key = overviewKey
            if key.document != overviewDocument { overview = OverviewRuler(items: []) }
            let sections = document.sections, expandedGaps = expandedGaps, unified = unified
            let ruler = await offMain {
                OverviewRuler.diff(sections: sections, expandedGaps: expandedGaps, unified: unified)
            }
            guard !Task.isCancelled else { return }
            overview = ruler
            overviewDocument = key.document
        }
    }

    /// What the overview ruler's items depend on: the loaded diff, which gaps are open, and the layout.
    private struct OverviewKey: Equatable {
        let document: UUID?
        let expandedGaps: Set<String>
        let unified: Bool
    }

    private var overviewKey: OverviewKey {
        OverviewKey(document: document?.allRows.first?.id, expandedGaps: expandedGaps, unified: unified)
    }

    private func leftColumnWidth(in width: CGFloat) -> CGFloat {
        max(0, (width * splitFraction - 0.5).rounded())
    }

    @ViewBuilder
    private func sectionView(_ section: DiffDocument.Section, leftWidth: CGFloat?,
                             gutter: GutterLayout, copy: CopyDirections) -> some View {
        switch section {
        case .rows(let rows):
            ForEach(rows) { row in rowView(row, leftWidth: leftWidth, gutter: gutter, copy: copy) }
        case .gap(let gapID, let hiddenCount, let rows):
            if expandedGaps.contains(section.id) {
                ForEach(rows) { row in rowView(row, leftWidth: leftWidth, gutter: gutter, copy: copy) }
            } else {
                DiffGapView(count: hiddenCount) {
                    _ = expandedGaps.insert(section.id)
                }
                // The gap's own id, so the overview ruler can see and scroll to the folded bar.
                .id(gapID)
                .overviewItem(gapID, in: overviewViewport)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: DiffRow, leftWidth: CGFloat?, gutter: GutterLayout,
                         copy: CopyDirections) -> some View {
        let lines = Theme.syntaxHighlighting ? syntax : nil
        let leftTokens = lines?.left(row.leftNumber) ?? []
        let rightTokens = lines?.right(row.rightNumber) ?? []
        let isCurrent = row.id == currentChangeID || row.id == lineTargetID
        let find = rowFindHighlights(row.id)
        let leftEnding = ending(row.leftNumber, in: lineEndings.left)
        let rightEnding = ending(row.rightNumber, in: lineEndings.right)
        // Exact, like Copy as Patch: a change the line-matching options hide still has a hunk.
        // Including rows the options call equal: the exact patch may still have a hunk there.
        let hunkLines = (row.kind.isChange || row.isIgnored) && canPatch
            ? HunkLines(old: row.leftNumber, new: row.rightNumber) : nil
        let changeCopy = row.kind.isChange && (copy.toA || copy.toB)
            ? ChangeCopy(lines: HunkLines(old: row.leftNumber, new: row.rightNumber),
                         toA: copy.toA, toB: copy.toB, showsArrows: changeStartIDs.contains(row.id))
            : nil
        Group {
            if unified {
                UnifiedRowView(row: row, isCurrent: isCurrent,
                               leftTokens: leftTokens, rightTokens: rightTokens, find: find,
                               leftEnding: leftEnding, rightEnding: rightEnding,
                               gutter: gutter, hunkLines: hunkLines, changeCopy: changeCopy)
            } else {
                DiffRowView(row: row, isCurrent: isCurrent, leftWidth: leftWidth,
                            leftTokens: leftTokens, rightTokens: rightTokens, find: find,
                            leftEnding: leftEnding, rightEnding: rightEnding,
                            gutter: gutter, hunkLines: hunkLines, changeCopy: changeCopy)
            }
        }
        .id(row.id)
        .overviewItem(row.id, in: overviewViewport)
    }

    // MARK: - Sideways scrolling (Wrap Lines off)

    /// The `codeLineLayout` column a side's lines are drawn in.
    private func lineColumn(_ side: DiffSide) -> String {
        unified ? "lines" : side == .left ? "left" : "right"
    }

    private var currentFindMatch: DiffSearchMatch? {
        guard let findIndex, findIndex < findMatches.count else { return nil }
        return findMatches[findIndex]
    }

    /// Scrolls sideways to a Find match past the edge of its column.
    private func revealFindMatchSideways(_ match: DiffSearchMatch) {
        guard !Theme.wrapLines, let row = document?.allRows.first(where: { $0.id == match.rowID }),
              let text = match.side == .left ? row.leftText : row.rightText else { return }
        horizontalScroll.reveal(match.range, in: text, column: lineColumn(match.side))
    }

    /// Scrolls sideways to the first changed characters of the change Next/Previous moved to, or
    /// back to the start of the lines when it has none (an added or removed line).
    private func revealChangeSideways(_ rowID: UUID) {
        guard !Theme.wrapLines, let row = document?.allRows.first(where: { $0.id == rowID }) else { return }
        if let range = row.rightHighlights.min(by: { $0.lowerBound < $1.lowerBound }), let text = row.rightText {
            horizontalScroll.reveal(range, in: text, column: lineColumn(.right))
        } else if let range = row.leftHighlights.min(by: { $0.lowerBound < $1.lowerBound }), let text = row.leftText {
            horizontalScroll.reveal(range, in: text, column: lineColumn(.left))
        } else {
            horizontalScroll.scroll(to: 0)
        }
    }

    /// A 1-based line's ending, if that line has one.
    private func ending(_ line: Int?, in endings: [LineEnding?]) -> LineEnding? {
        guard let line, line >= 1, line <= endings.count else { return nil }
        return endings[line - 1]
    }

    /// The row's Find matches, with the current match marked on its side.
    private func rowFindHighlights(_ rowID: UUID) -> RowFindHighlights {
        var highlights = findHighlights[rowID] ?? RowFindHighlights()
        if let findIndex, findIndex < findMatches.count, findMatches[findIndex].rowID == rowID {
            let match = findMatches[findIndex]
            if match.side == .left { highlights.left.current = match.range } else { highlights.right.current = match.range }
        }
        return highlights
    }

    // MARK: - Navigation

    private func navigate(_ delta: Int) {
        if editing { return navigateEdited(delta) }
        guard !changeIDs.isEmpty else { return }
        lineTargetID = nil
        findAnchor = nil
        if currentChange == -1 {
            currentChange = delta > 0 ? 0 : changeIDs.count - 1
        } else {
            currentChange = (currentChange + delta + changeIDs.count) % changeIDs.count
        }
        currentChangeID = changeIDs[currentChange]
    }

    // MARK: - Copy Change and Save

    /// Which way a change can be copied in the loaded diff.
    private struct CopyDirections: Equatable {
        var toA: Bool
        var toB: Bool
    }

    /// The files this comparison can edit (each side that's an editable file).
    private var editableURLs: [URL] {
        guard let sides else { return [] }
        var seen = Set<URL>()
        return [sides.a.editing?.file?.url, sides.b.editing?.file?.url]
            .compactMap { $0 }
            .filter { seen.insert($0).inserted }
    }

    /// This comparison's files with unsaved edits. Found by source as well as by what's loaded:
    /// `sides` is empty while an option change loads, and Refresh and Save must still see them.
    private var editedBuffers: [FileEditBuffer] {
        model.fileEdits.dirtyBuffers(for: [a, b], shown: editableURLs)
    }

    /// The file a change copied in `direction` would go to, when the loaded diff is current (not
    /// waiting on a reload after an edit) and both sides exist.
    private func copyTarget(_ direction: TwoWayMerge.Direction) -> EditableFile? {
        guard loadedKey == taskKey else { return nil }
        return shownCopyTarget(direction)
    }

    /// The arrows each change of the shown diff starts with. Unlike `copyTarget` it holds through a
    /// reload in place, so the gutter doesn't change width (and rewrap B) at every copy.
    private var copyArrowCount: Int {
        guard !changeIDs.isEmpty else { return 0 }
        return [TwoWayMerge.Direction.aToB, .bToA].filter { shownCopyTarget($0) != nil }.count
    }

    private func shownCopyTarget(_ direction: TwoWayMerge.Direction) -> EditableFile? {
        guard let sides, document != nil, !a.isAbsent, !b.isAbsent,
              // Text decoded by a guess could carry mojibake into the other file.
              !sides.a.textIsUncertain, !sides.b.textIsUncertain else { return nil }
        return (direction == .aToB ? sides.b : sides.a).editing?.file
    }

    private func canCopyCurrentChange(_ direction: TwoWayMerge.Direction) -> Bool {
        copyTarget(direction) != nil && currentChange >= 0 && currentChange < hunks.count
    }

    /// Copy Change to A / B (⌥⌘← / ⌥⌘→): the change ⌘] / ⌘[ landed on.
    private func copyCurrentChange(_ direction: TwoWayMerge.Direction) {
        copyChange(direction, hunk: currentChange)
    }

    /// The change holding a row (its divider arrows or context menu).
    private func copyChange(_ direction: TwoWayMerge.Direction, covering lines: HunkLines) {
        guard let index = TwoWayMerge.hunkIndex(in: hunks, leftLine: lines.old, rightLine: lines.new) else {
            NSSound.beep()
            return
        }
        copyChange(direction, hunk: index)
    }

    /// Replaces the target side's lines for one change with the other side's, as an unsaved,
    /// undoable edit. The diff reloads in place, with the change that takes its place current.
    private func copyChange(_ direction: TwoWayMerge.Direction, hunk index: Int) {
        guard let file = copyTarget(direction), let sides, index >= 0, index < hunks.count else {
            NSSound.beep()
            return
        }
        let merged = TwoWayMerge.apply(hunks[index], direction, a: sides.a.text, b: sides.b.text)
        let store = model.fileEdits
        let revision = store.revision
        do {
            try store.edit(file, to: direction == .aToB ? merged.b : merged.a, undoManager: undoManager,
                           actionName: direction == .aToB ? "Copy Change to B" : "Copy Change to A")
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t copy the change"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        if store.revision != revision { pendingChangeIndex = index }
    }

    /// File ▸ Save (⌘S) and the toolbar's Save: writes each edited side in its own encoding and
    /// line endings. The file list it's in refreshes too. A folder comparison
    /// can't count on its watch for that: it's off without Refresh Automatically, and doesn't see a file
    /// outside the folders that a link in them leads to.
    private func save() {
        let buffers = editedBuffers
        guard !buffers.isEmpty else { return }
        if model.fileEdits.saveInteractively(buffers) { changesetRefresh?() }
    }

    /// The toolbar's Edited badge, Save, and a lock naming a side that can't be edited, shown
    /// when at least one side is an editable file.
    @ViewBuilder
    private var editingControls: some View {
        if let sides, sides.a.editing?.file != nil || sides.b.editing?.file != nil {
            let edited = editedBuffers
            if !edited.isEmpty {
                StatChip(text: "Edited", color: Theme.modified, systemImage: "pencil")
                    .help("Unsaved: " + edited.map { $0.url.lastPathComponent }.joined(separator: ", "))
            }
            if let reason = readOnlySummary(sides) {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .help(reason)
                    .accessibilityLabel(reason)
            }
            Button { save() } label: { Image(systemName: "square.and.arrow.down") }
                .buttonStyle(.borderless)
                .disabled(edited.isEmpty)
                .help(edited.isEmpty ? "No unsaved changes" : "Save changes (⌘S)")
                .accessibilityLabel("Save changes")
        }
    }

    /// "A is read-only: …" for a side that can't take copied changes.
    private func readOnlySummary(_ sides: (a: LoadedTextSide, b: LoadedTextSide)) -> String? {
        var notes: [String] = []
        if let reason = sides.a.editing?.readOnlyReason { notes.append("A is read-only. \(reason)") }
        if let reason = sides.b.editing?.readOnlyReason { notes.append("B is read-only. \(reason)") }
        for (name, side) in [("A", sides.a), ("B", sides.b)] where side.textIsUncertain && side.editing?.file == nil {
            notes.append("\(name)’s text encoding is a guess, so its changes can’t be copied.")
        }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    // MARK: - Edit presentation

    /// Edit is offered when both sides exist and at least one is an editable file.
    private var canEditFiles: Bool {
        guard let sides, !a.isAbsent, !b.isAbsent else { return false }
        return sides.a.editing?.file != nil || sides.b.editing?.file != nil
    }

    /// Switches between the diff and the editors. Each starts a fresh undo history: Copy Change's
    /// steps in the diff restore a whole file's text, which would also throw away typing, and the
    /// editors' typing steps go with their text views.
    private func setEditing(_ on: Bool) {
        guard on != editing else { return }
        if on {
            undoManager?.removeAllActions(withTarget: model.fileEdits)
            findVisible = false
            goToLineVisible = false
            pendingFindStep = nil
            // Both list the same changes in the same order.
            editHunk = currentChange >= 0 ? currentChange : nil
            editCaret = nil
        } else {
            // The diff picks up at the change the editors were on.
            pendingChangeIndex = editHunk
            editAnalysis = nil
            editCaret = nil
        }
        editing = on
    }

    /// Menu commands while editing: Find goes to the focused editor's own find bar, and there's
    /// no layout, gap folding, Go to Line, or single-change patch.
    private var editCommands: DiffCommandActions {
        let hasChanges = !(editAnalysis?.hunks.isEmpty ?? true)
        return DiffCommandActions(
            nextChange: hasChanges ? { navigate(1) } : nil,
            prevChange: hasChanges ? { navigate(-1) } : nil,
            refresh: { refresh() },
            copyChangeToA: canCopyEdited(.bToA) ? { copyEditedChange(.bToA) } : nil,
            copyChangeToB: canCopyEdited(.aToB) ? { copyEditedChange(.aToB) } : nil,
            copyPatch: canPatch ? { copyPatch(currentChangeOnly: false) } : nil,
            exportPatch: canPatch ? { exportPatch() } : nil,
            findInTextView: true,
            save: editedBuffers.isEmpty ? nil : { save() })
    }

    private func loadedSide(_ side: PastedTextSide) -> LoadedTextSide? {
        side == .a ? sides?.a : sides?.b
    }

    /// What an editor shows: the file's unsaved (or just saved) text, else the text as loaded.
    private func editText(_ side: PastedTextSide) -> String {
        guard let loaded = loadedSide(side) else { return "" }
        if let file = loaded.editing?.file, let buffer = model.fileEdits.buffer(showing: file) {
            return buffer.text
        }
        return loaded.text
    }

    /// Typing (and the editor's own undo) lands in the store, unsaved, with no window undo step.
    private func typed(_ text: String, on side: PastedTextSide) {
        guard let loaded = loadedSide(side), let file = loaded.editing?.file else { return }
        // The side shows edits since discarded (Refresh ▸ Don't Save), until its reload lands:
        // typing on top would bring them back.
        if loaded.isUnsaved, model.fileEdits.buffer(showing: file) == nil {
            NSSound.beep()
            return
        }
        do {
            try model.fileEdits.type(text, into: file)
        } catch {
            // The editor refuses what the encoding can't hold before it gets here; if something
            // slips through anyway, the editor goes back to the stored text on its next update.
            NSSound.beep()
        }
    }

    private func editPane(_ sides: (a: LoadedTextSide, b: LoadedTextSide)) -> some View {
        // A file compared with itself is typed into on A only: two editors on one buffer would
        // each replace the other's text, and its undo, on every keystroke.
        let sameFile = sides.a.editing?.file != nil && sides.a.editing?.file?.url == sides.b.editing?.file?.url
        let languages = Self.languages(nil, a, sides.a.text, b, sides.b.text)
        func side(_ which: PastedTextSide, _ loaded: LoadedTextSide) -> FileTextEditPane.Side {
            let file = which == .b && sameFile ? nil : loaded.editing?.file
            var canInsert: ((String) -> Bool)?
            if let encoding = file?.encoding {
                canInsert = { encoding.encode($0) != nil }
            }
            return FileTextEditPane.Side(
                text: Binding(get: { editText(which) }, set: { typed($0, on: which) }),
                readOnlyReason: file != nil ? nil
                    : which == .b && sameFile ? "B is the same file as A; type in A."
                    : (loaded.editing?.readOnlyReason ?? "This side can’t be edited."),
                typedLineEnding: file == nil ? nil : (which == .a ? typedEndings.a : typedEndings.b),
                canInsert: canInsert,
                language: which == .a ? languages?.left : languages?.right)
        }
        return FileTextEditPane(a: side(.a, sides.a), b: side(.b, sides.b),
                                analysis: editAnalysis, currentHunk: editHunk,
                                controller: editController, splitFraction: $splitFraction,
                                canCopy: { canCopyEdited($0) },
                                copy: { copyEditedChange($0) },
                                onCaretMove: { editCaretMoved($0, to: $1) })
    }

    /// Whether the editors' analysis describes the text they hold now (not mid-typing).
    private var editAnalysisIsCurrent: Bool {
        editAnalysis != nil && editAnalysisRevision == model.fileEdits.revision
    }

    private func canCopyEdited(_ direction: TwoWayMerge.Direction) -> Bool {
        guard let sides, editAnalysisIsCurrent, let editAnalysis, let editHunk, editHunk < editAnalysis.hunks.count,
              // Text decoded by a guess could carry mojibake into the other file.
              !sides.a.textIsUncertain, !sides.b.textIsUncertain else { return false }
        if direction == .aToB, sides.a.editing?.file?.url == sides.b.editing?.file?.url { return false }
        return (direction == .aToB ? sides.b : sides.a).editing?.file != nil
    }

    /// Copy Change in the editors: through the target editor, so it's undoable like typing.
    private func copyEditedChange(_ direction: TwoWayMerge.Direction) {
        guard canCopyEdited(direction), let analysis = editAnalysis,
              let index = editHunk else {
            NSSound.beep()
            return
        }
        let merged = TwoWayMerge.apply(analysis.hunks[index], direction, a: analysis.aText, b: analysis.bText)
        let target: PastedTextSide = direction == .aToB ? .b : .a
        let text = direction == .aToB ? merged.b : merged.a
        guard let file = loadedSide(target)?.editing?.file else { return }
        guard file.encoding.encode(text) != nil else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t copy the change"
            alert.informativeText = FileEditStore.CannotEncode(name: file.url.lastPathComponent,
                                                               encoding: file.encoding).localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        editCaret = nil
        revealEditHunk = true
        let actionName = direction == .aToB ? "Copy Change to B" : "Copy Change to A"
        if !editController.replaceText(on: target, with: text, actionName: actionName) {
            typed(text, on: target)
        }
    }

    private func navigateEdited(_ delta: Int) {
        guard let analysis = editAnalysis, !analysis.hunks.isEmpty else { return }
        let count = analysis.hunks.count
        let next = editHunk.map { ($0 + delta + count) % count } ?? (delta > 0 ? 0 : count - 1)
        editHunk = next
        editCaret = nil
        editController.reveal(a: analysis.a.hunkRanges[next], b: analysis.b.hunkRanges[next], onlyIfNeeded: false)
    }

    /// A click or arrow key in an editor makes the change under the caret current.
    private func editCaretMoved(_ side: PastedTextSide, to location: Int) {
        editCaret = EditCaret(side: side, location: location)
        if editAnalysisIsCurrent, let index = editAnalysis?.hunkIndex(containing: location, on: side) {
            editHunk = index
        }
    }

    /// Takes a load's analysis for the editors: their scroll links, and the current change (the
    /// one under the caret, else the same index, kept in range).
    private func adoptEditAnalysis(_ analysis: PastedTextAnalysis?) {
        editAnalysis = analysis
        guard let analysis else {
            editController.aToB = []
            editController.bToA = []
            return
        }
        editController.aToB = analysis.aToB
        editController.bToA = analysis.bToA
        if let editCaret, let index = analysis.hunkIndex(containing: editCaret.location, on: editCaret.side) {
            editHunk = index
        } else if let current = editHunk {
            editHunk = analysis.hunks.isEmpty ? nil : min(current, analysis.hunks.count - 1)
        }
        if revealEditHunk {
            revealEditHunk = false
            if let editHunk {
                editController.reveal(a: analysis.a.hunkRanges[editHunk], b: analysis.b.hunkRanges[editHunk],
                                      onlyIfNeeded: true)
            }
        }
    }

    // MARK: - Patch export

    /// The current change's A and B line numbers, for keeping only its hunk.
    private var currentChangeLines: (old: Int?, new: Int?)? {
        guard let currentChangeID,
              let row = document?.allRows.first(where: { $0.id == currentChangeID }) else { return nil }
        return (row.leftNumber, row.rightNumber)
    }

    /// Builds the patch off the main actor. Nil (after a beep or an alert) when there's nothing to
    /// export or a side can't be read.
    private func makePatch(onlyHunkCovering line: (old: Int?, new: Int?)?) async -> String? {
        let a = a, b = b
        // Unsaved edits are what the diff shows, so they're what the patch describes.
        let aEdited = model.fileEdits.dirtyBuffer(for: a)?.encodedText
        let bEdited = model.fileEdits.dirtyBuffer(for: b)?.encodedText
        let result = await offMain { () -> Result<String, Error> in
            Result {
                try ComparisonPatch.make(a: a, b: b, aData: try aEdited ?? a.loadData(),
                                         bData: try bEdited ?? b.loadData(), onlyHunkCovering: line)
            }
        }
        switch result {
        case .success(let patch):
            // Identical text (any difference shown is one the line-matching options ignore and
            // the patch can't), or the current change has no exact counterpart.
            if patch.isEmpty { NSSound.beep(); return nil }
            return patch
        case .failure(let error):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t make a patch"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return nil
        }
    }

    private func copyPatch(currentChangeOnly: Bool) {
        let line = currentChangeOnly ? currentChangeLines : nil
        if currentChangeOnly && line == nil { NSSound.beep(); return }
        copyPatch(covering: line)
    }

    /// Copies the whole patch, or only the hunk covering `line` (a row's A and B line numbers).
    private func copyPatch(covering line: (old: Int?, new: Int?)?) {
        Task {
            guard let patch = await makePatch(onlyHunkCovering: line) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(patch, forType: .string)
        }
    }

    private func exportPatch() {
        let a = a, b = b
        Task {
            guard let patch = await makePatch(onlyHunkCovering: nil) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = ComparisonPatch.suggestedFileName(a: a, b: b)
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try Data(patch.utf8).write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t save the patch"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }

    // MARK: - Find and Go to Line

    private func showFind() {
        goToLineVisible = false
        findVisible = true
        findFocusRequest &+= 1
    }

    private func showGoToLine() {
        findVisible = false
        pendingFindStep = nil
        goToLineVisible = true
        goToLineFocusRequest &+= 1
    }

    private func search() async {
        guard findVisible, !findQuery.isEmpty, let rows = document?.allRows else {
            findMatches = []
            findHasMore = false
            findHighlights = [:]
            findIndex = nil
            // Mid-reload the position is kept, so the new diff picks up where the old one was.
            if !findVisible || findQuery.isEmpty { findAnchor = nil }
            return
        }
        // Let a burst of typing settle before searching a long file.
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let query = findQuery, options = findOptions, unified = unified
        let (found, hasMore) = TextSearch.truncated(await offMain {
            TextSearch.matches(of: query, in: rows, options: options, unified: unified,
                               limit: TextSearch.matchLimit + 1)
        })
        // The key (query, options, document) changed while searching: a newer search owns the result.
        guard !Task.isCancelled else { return }
        // Start from the match the user was on, else the line or change they're looking at, not
        // the top of the file.
        let anchor = findAnchor ?? (lineTargetID ?? currentChangeID).flatMap { target in
            rows.firstIndex { $0.id == target }
        }
        var highlights: [UUID: RowFindHighlights] = [:]
        for match in found {
            if match.side == .left {
                highlights[match.rowID, default: RowFindHighlights()].left.matches.append(match.range)
            } else {
                highlights[match.rowID, default: RowFindHighlights()].right.matches.append(match.range)
            }
        }
        findMatches = found
        findHasMore = hasMore
        findHighlights = highlights
        if let delta = pendingFindStep {
            // The ⌘G / ⇧⌘G that reopened Find: step from where the user is, in its direction.
            pendingFindStep = nil
            findIndex = TextSearch.entryIndex(of: found, at: anchor, stepping: delta) { $0.position }
        } else {
            findIndex = TextSearch.startIndex(of: found, at: anchor) { $0.position }
        }
        let newAnchor = findIndex.map { found[$0].position }
        // Don't move the view when the current match stayed on the row it was on.
        let unmoved = findDocument == rows.first?.id && newAnchor == findAnchor
        if let findIndex, !unmoved { reveal(found[findIndex].rowID) }
        findAnchor = newAnchor
        findDocument = rows.first?.id
    }

    private func stepFind(_ delta: Int) {
        if !findVisible {
            // Closing Find cleared its matches; the search reopening it starts takes the step.
            showFind()
            pendingFindStep = delta
            return
        }
        // Still waiting on that search: the latest press decides the direction.
        if findMatches.isEmpty, pendingFindStep != nil {
            pendingFindStep = delta
            return
        }
        guard var next = TextSearch.step(from: findIndex, by: delta, count: findMatches.count) else { return }
        // After ⌘] / ⌘[ or Go to Line moved elsewhere, carry on from there instead.
        if findAnchor == nil, let rows = document?.allRows,
           let target = lineTargetID ?? currentChangeID,
           let anchor = rows.firstIndex(where: { $0.id == target }) {
            let atOrAfter = TextSearch.startIndex(of: findMatches, at: anchor) { $0.position } ?? 0
            next = delta > 0 ? atOrAfter : (atOrAfter - 1 + findMatches.count) % findMatches.count
        }
        findIndex = next
        findAnchor = findMatches[next].position
        reveal(findMatches[next].rowID)
    }

    private func goToLine(_ line: Int) {
        goToLine(line, side: goToLineSide)
    }

    private func goToLine(_ line: Int, side: DiffSide) {
        guard let rows = document?.allRows,
              let id = TextSearch.row(forLine: line, side: side, in: rows) else { return }
        lineTargetID = id
        findAnchor = nil
        if !Theme.wrapLines { horizontalScroll.scroll(to: 0) }
        reveal(id)
    }

    /// Scrolls to a row, first opening the collapsed gap that hides it.
    private func reveal(_ rowID: UUID) {
        scrollCounter &+= 1
        let token = scrollCounter
        func scroll() {
            // A later request superseded this one.
            guard token == scrollCounter else { return }
            scrollTarget = ScrollTarget(id: rowID, token: token)
        }
        if let gap = gapByRow[rowID], !expandedGaps.contains(gap) {
            expandedGaps.insert(gap)
            // Wait a turn so the opened rows exist in the lazy stack before scrolling to one.
            Task { @MainActor in scroll() }
        } else {
            scroll()
        }
    }

    // MARK: - Loading

    /// Diffs the two sides. They're only read when they aren't the ones last read (`readSides`),
    /// or always with `rereading` (a refresh, a change on disk).
    private func load(rereading: Bool = false) async {
        let request = UUID()
        loadRequest = request
        let key = taskKey
        // Loading what's already shown (the view came back on screen) reads it again too. An
        // option switched on and straight off again isn't that: another load came in between.
        let isRepeat = loadedKey == key && requestedKey == key
        // Other sources start without the last ones' banner; this load works out its own.
        if let requestedKey, requestedKey.a != key.a || requestedKey.b != key.b { changedUnderEdits = [] }
        requestedKey = key
        if rereading || isRepeat || readSides?.key.sameSides(as: key) != true { readSides = nil }
        let earlier = readSides
        // An edit (Copy Change, undo, save), a refresh, or a change on disk reloads in place: the
        // diff stays up while the new one is computed, and the change that took the copied one's
        // place becomes current. While editing, a change of line-matching options does too, so the
        // editors stay up.
        let inPlace = document != nil && loadedKey.map {
            key.sameFiles(as: $0) || (key.editing && key.a == $0.a && key.b == $0.b)
        } == true
        let reExpandGaps = inPlace && canFoldGaps && allGapsExpanded
        // Typing: let a burst of keystrokes settle (each cancels this task) before re-diffing.
        if inPlace, key.editing, let loadedKey, loadedKey.edits != key.edits,
           key.edits == model.fileEdits.typingRevision {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, request == loadRequest else { return }
        }
        // Read before the reset below clears `sides`.
        let shownBuffers = editableURLs.compactMap { model.fileEdits.buffer(for: $0) }
        if !inPlace {
            // Another file's undo steps mustn't stay on the window's undo manager.
            if let loadedKey, loadedKey.a != key.a || loadedKey.b != key.b {
                undoManager?.removeAllActions(withTarget: model.fileEdits)
            }
            document = nil
            loadError = nil
            formatDifferences = []
            textsIdentical = false
            bytesIdentical = false
            syntax = nil
            lineEndings = ([], [])
            maxLineNumber = 0
            changeIDs = []
            expandedGaps = []
            gapByRow = [:]
            currentChange = -1
            currentChangeID = nil
            lineTargetID = nil
            sides = nil
            hunks = []
            changeStartIDs = []
            loadedKey = nil
            loadedContent = nil
            pendingChangeIndex = nil
            editAnalysis = nil
            editHunk = nil
            editCaret = nil
            typedEndings = (nil, nil)
        }
        // A clean copy of a file that has since changed on disk holds undo and redo steps built on
        // the old text: redoing one would bring the old file back as if current. Drop them.
        // Found by source as well as by what was shown: `sides` is already empty when an earlier
        // load was superseded, and a deleted working copy is no longer its source's edit target.
        let sourceBuffers = model.fileEdits.buffers(for: [a, b])
        let staleClean = (shownBuffers + sourceBuffers)
            .filter { !$0.isDirty && model.fileEdits.changedOnDisk($0) }
        if !staleClean.isEmpty {
            undoManager?.removeAllActions(withTarget: model.fileEdits)
            model.fileEdits.discardClean(staleClean.map(\.url))
        }
        let a = a, b = b
        let editing = key.editing
        // A side that can't take edits (a git snapshot, which takes a git run to read) doesn't
        // change with them: an edit's reload keeps it rather than reading it again.
        let keptSides: (a: LoadedTextSide?, b: LoadedTextSide?) = {
            // Only for typing: a save, discard, or Refresh reads every side again.
            guard inPlace, let loadedKey, key.sameComparison(as: loadedKey),
                  key.a == loadedKey.a, key.b == loadedKey.b, loadedKey.edits != key.edits,
                  key.edits == model.fileEdits.typingRevision, let sides else { return (nil, nil) }
            return (sides.a.editing?.file == nil ? sides.a : nil, sides.b.editing?.file == nil ? sides.b : nil)
        }()
        let options = matchOptions
        // The editors' analysis is made from the same rows and can't show a move, so Edit's
        // diff has none (a move's highlights there would point at lines it never shows).
        let detectMoves = key.detectMoves && !key.editing
        // Switching between Diff and Edit needs what the other presentation computes (syntax
        // tokens, or the editors' analysis), and new line-matching options a new diff, even over
        // the same bytes.
        let shownContent = inPlace && loadedKey.map { key.sameFiles(as: $0) && $0.editing == key.editing } == true
            ? loadedContent : nil
        // Files with unsaved edits, and what they looked like when read, to tell whether they have
        // changed on disk underneath (checked off the main actor with the load). By source, as the
        // load picks the text to show, since an option change clears `sides`.
        let edited = sourceBuffers.filter { $0.isDirty }.map { $0.file }
        // The editors aren't highlighted, so typing doesn't tokenize.
        let highlights = Theme.syntaxHighlighting && !editing
        let renditionLanguage = rendition?.language
        let aAbsent = a.isAbsent
        let bAbsent = b.isAbsent
        // A file with unsaved edits shows them instead of what's on disk.
        let aUnsaved = model.fileEdits.dirtyBuffer(for: a).map { (file: $0.file, text: $0.text) }
        let bUnsaved = model.fileEdits.dirtyBuffer(for: b).map { (file: $0.file, text: $0.text) }

        struct Loaded: Sendable {
            var document: DiffDocument
            var formatDifferences: [String]
            var syntax: SyntaxLines?
            var identical: Bool
            var sameBytes: Bool
            var leftEndings: [LineEnding?]
            var rightEndings: [LineEnding?]
            var a: LoadedTextSide
            var b: LoadedTextSide
            /// The editors' diff, made only while editing.
            var analysis: PastedTextAnalysis?
            var aEnding: String?
            var bEnding: String?
        }
        // Reading the bytes (possibly a git blob) and the Myers + character-level diff are heavy
        // for large files — run them off the main actor so the UI never freezes mid-diff.
        // Tokenizing is linear but still real work on big files, so it rides along off-main too.
        // `loaded` is nil when both sides' bytes are the ones already shown. Cancellable: a newer
        // load (an option toggled, another file picked) stops this diff instead of waiting on it,
        // and the result of a cancelled one is dropped below.
        let outcome = await offMainCancellable {
            () -> Result<(loaded: Loaded?, a: LoadedTextSide, b: LoadedTextSide, content: Int,
                          changedUnderEdits: [ChangedUnderEdits]), Error> in
            Result {
                let changedUnderEdits = FileEditStore.changedOnDisk(edited)
                let aSide: LoadedTextSide, bSide: LoadedTextSide
                // Both or neither: a checkout changes the file and what HEAD names together, so a
                // file read again mustn't be diffed against the git side from before.
                if let earlier, FileEditStore.isCurrent(earlier.a, for: a, unsaved: aUnsaved),
                   FileEditStore.isCurrent(earlier.b, for: b, unsaved: bUnsaved) {
                    (aSide, bSide) = (earlier.a, earlier.b)
                } else {
                    aSide = try keptSides.a ?? FileEditStore.load(a, unsaved: aUnsaved)
                    bSide = try keptSides.b ?? FileEditStore.load(b, unsaved: bUnsaved)
                }
                var hasher = Hasher()
                hasher.combine(aSide.data.count)
                aSide.data.withUnsafeBytes { hasher.combine(bytes: $0) }
                bSide.data.withUnsafeBytes { hasher.combine(bytes: $0) }
                let content = hasher.finalize()
                if content == shownContent { return (nil, aSide, bSide, content, changedUnderEdits) }
                let aText = aSide.text, bText = bSide.text
                var syntax: SyntaxLines?
                if let earlier, let tokens = earlier.syntax,
                   earlier.a.data == aSide.data, earlier.b.data == bSide.data {
                    syntax = tokens
                } else if highlights {
                    let languages = Self.languages(renditionLanguage, a, aText, b, bText)
                    syntax = SyntaxLines(left: aText, languages?.left, right: bText, languages?.right)
                }
                // By bytes, as `ComparisonPatch` reads them: decoded text hides a BOM or encoding
                // change, and String == calls canonically equivalent texts equal.
                let identical = ComparisonPatch.isEmpty(aData: aSide.data, bData: bSide.data, a: a, b: b)
                let document = LineDiff.document(aText, bText, options: options,
                                                 leftAbsent: aAbsent, rightAbsent: bAbsent,
                                                 detectMoves: detectMoves)
                let loaded = Loaded(document: document,
                              formatDifferences: textFormatDifferences(aText, bText,
                                                                       leftAbsent: aAbsent, rightAbsent: bAbsent),
                              syntax: syntax, identical: identical,
                              sameBytes: !aAbsent && !bAbsent && aSide.data == bSide.data,
                              leftEndings: aAbsent ? [] : LineEnding.endings(in: aText),
                              rightEndings: bAbsent ? [] : LineEnding.endings(in: bText),
                              a: aSide, b: bSide,
                              analysis: editing ? PastedTextAnalysis.make(a: aText, b: bText, rows: document.allRows) : nil,
                              // The file's style on disk, not the edits': a typed line can't sway it.
                              aEnding: aSide.editing?.file.map { ThreeWayMerge.lineStyle(of: $0.text).ending },
                              bEnding: bSide.editing?.file.map { ThreeWayMerge.lineStyle(of: $0.text).ending })
                return (loaded, aSide, bSide, content, changedUnderEdits)
            }
        }
        // Discard a result the user has already navigated past — otherwise an older, slower diff
        // can land after a newer one and overwrite it.
        guard !Task.isCancelled, request == loadRequest, key == taskKey else { return }
        if case .success(let result) = outcome { changedUnderEdits = result.changedUnderEdits }
        switch outcome {
        case .success(let result) where result.loaded == nil:
            // Same bytes as shown: keep the diff, scroll, folds, and current change as they are.
            sides = (result.a, result.b)
            readSides = ReadSides(key: key, a: result.a, b: result.b, syntax: syntax)
            loadedKey = key
            pendingChangeIndex = nil
            // The editors' analysis still describes these bytes, at the store's new revision.
            if editAnalysis != nil { editAnalysisRevision = key.edits }
        case .success(let result):
            guard let loaded = result.loaded else { return }
            loadedContent = result.content
            let doc = loaded.document
            document = doc
            loadError = nil
            formatDifferences = loaded.formatDifferences
            syntax = loaded.syntax
            textsIdentical = loaded.identical
            bytesIdentical = loaded.sameBytes
            lineEndings = (loaded.leftEndings, loaded.rightEndings)
            sides = (loaded.a, loaded.b)
            readSides = ReadSides(key: key, a: loaded.a, b: loaded.b, syntax: loaded.syntax)
            loadedKey = key
            maxLineNumber = LineNumberGutter.maxLineNumber(in: doc.allRows)
            changeIDs = hunkStartIDs(doc.allRows)
            changeStartIDs = Set(changeIDs)
            hunks = TwoWayMerge.hunks(in: doc.allRows)
            var gaps: [UUID: String] = [:]
            for section in doc.sections {
                if case .gap(_, _, let rows) = section {
                    for row in rows { gaps[row.id] = section.id }
                }
            }
            gapByRow = gaps
            // The old diff's gap and row IDs mean nothing in the new one.
            if inPlace {
                expandedGaps = []
                lineTargetID = nil
            }
            // Still viewing an unchanged file after a refresh: its gaps are new, so unfold them.
            if (viewingUnchangedFile && doc.isIdentical) || reExpandGaps { expandAllGaps() }
            // A copy makes the change that took its place current; any other in-place reload
            // (undo, redo, a save outside a changeset) keeps the position.
            if let pending = pendingChangeIndex ?? (inPlace && currentChange >= 0 ? currentChange : nil),
               !changeIDs.isEmpty {
                currentChange = min(pending, changeIDs.count - 1)
                currentChangeID = changeIDs[currentChange]
            } else {
                currentChange = -1
                currentChangeID = nil
            }
            pendingChangeIndex = nil
            typedEndings = (loaded.aEnding, loaded.bEnding)
            editAnalysisRevision = key.edits
            adoptEditAnalysis(loaded.analysis)
        case .failure(let error):
            document = nil
            sides = nil
            readSides = nil
            editAnalysis = nil
            hunks = []
            changeIDs = []
            changeStartIDs = []
            loadedKey = nil
            loadedContent = nil
            changedUnderEdits = []
            pendingChangeIndex = nil
            currentChange = -1
            currentChangeID = nil
            loadError = error.localizedDescription
        }
    }

    /// Makes the tokens a load skipped because syntax highlighting was off, once it's turned on.
    private func tokenizeIfNeeded() async {
        guard needsSyntax, let sides else { return }
        let shown = syntaxKey.document
        let languages = Self.languages(rendition?.language, a, sides.a.text, b, sides.b.text)
        let left = sides.a.text, right = sides.b.text
        let tokens = await offMain {
            SyntaxLines(left: left, languages?.left, right: right, languages?.right)
        }
        // Another diff landed meanwhile: its own key change starts this again if it needs tokens.
        guard !Task.isCancelled, needsSyntax, syntaxKey.document == shown else { return }
        syntax = tokens
        readSides?.syntax = tokens
    }

    /// IDs of the first row of each contiguous run of changed rows, so Next/Previous jumps
    /// hunk-to-hunk instead of stepping through every single changed line.
    private func hunkStartIDs(_ rows: [DiffRow]) -> [UUID] {
        var ids: [UUID] = []
        var prevChanged = false
        for row in rows {
            let changed = row.kind.isChange
            if changed && !prevChanged { ids.append(row.id) }
            prevChanged = changed
        }
        return ids
    }
}

/// The draggable strip over a split comparison's column divider; double-click recenters.
struct ColumnSplitHandle: View {
    @Binding var fraction: Double
    let width: CGFloat
    @State private var dragBase: Double?

    var body: some View {
        Color.clear
            .frame(width: 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if dragBase == nil { dragBase = fraction }
                        let base = dragBase ?? fraction
                        fraction = min(0.8, max(0.2, base + value.translation.width / max(width, 1)))
                    }
                    .onEnded { _ in dragBase = nil }
            )
            .onTapGesture(count: 2) { withAnimation(.snappy) { fraction = 0.5 } }
            .help("Drag to resize the columns · double-click to recenter")
            .offset(x: width * fraction - 4.5)
    }
}

/// Toolbar toggle for drawing spaces, tabs, and line endings (also View ▸ Show Invisibles, ⇧⌘I).
struct ShowInvisiblesButton: View {
    var body: some View {
        let on = Theme.showInvisibles
        Button { ThemeManager.shared.showInvisibles.toggle() } label: {
            Image(systemName: "paragraphsign")
                .foregroundStyle(on ? Theme.brandAlt : Color.gray)
        }
        .buttonStyle(.borderless)
        .help(on ? "Hide Invisibles (⇧⌘I)" : "Show Invisibles (⇧⌘I)")
        .accessibilityLabel("Show Invisibles")
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// Picks which differences count when matching lines: whitespace, letter case, blank lines, and
/// text filters (whose list is edited in Settings ▸ Text Filters).
struct LineMatchingMenu: View {
    @Binding var whitespace: WhitespacePolicy
    @Binding var ignoreCase: Bool
    @Binding var ignoreBlankLines: Bool
    /// Offers Highlight Moved Lines: the editors' own diff doesn't show moves.
    var offersMovedLines = true
    @AppStorage(TextFilter.storageKey) private var storedFilters = ""
    @AppStorage(MovedLines.storageKey) private var detectMoves = true

    private var options: LineMatchOptions {
        LineMatchOptions(whitespace: whitespace, ignoreCase: ignoreCase,
                         ignoreBlankLines: ignoreBlankLines,
                         filters: .enabled(inStored: storedFilters))
    }

    /// Turns one stored filter on or off; the list is shared by every comparison.
    private func isEnabled(_ filter: TextFilter) -> Binding<Bool> {
        Binding(
            get: { filter.isEnabled },
            set: { enabled in
                var filters = TextFilter.decode(storedFilters)
                guard let index = filters.firstIndex(where: { $0.id == filter.id }) else { return }
                filters[index].isEnabled = enabled
                storedFilters = TextFilter.encode(filters)
            })
    }

    var body: some View {
        Menu {
            Section("Whitespace") {
                ForEach(WhitespacePolicy.allCases, id: \.self) { option in
                    Button {
                        whitespace = option
                    } label: {
                        if whitespace == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }
            Divider()
            Toggle("Ignore Case", isOn: $ignoreCase)
            Toggle("Ignore Blank Lines", isOn: $ignoreBlankLines)
            Divider()
            if offersMovedLines {
                Toggle("Highlight Moved Lines", isOn: $detectMoves)
                Divider()
            }
            Section("Text Filters") {
                // A filter still being written (no pattern yet) isn't offered. An invalid pattern
                // is skipped, but it can still be turned off here.
                ForEach(TextFilter.decode(storedFilters).filter { !$0.pattern.isEmpty }) { filter in
                    Toggle(TextFilter.validationError(for: filter.pattern) == nil
                           ? filter.displayName : "\(filter.displayName) (Invalid)", isOn: isEnabled(filter))
                }
                EditInSettingsButton(title: "Edit Text Filters…", tab: .filters)
            }
        } label: {
            Image(systemName: options.isExact ? "space" : "space.circle.fill")
                .foregroundStyle(options.isExact ? Color.gray : Theme.brandAlt)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(options.ignoredSummary.map { "Matching lines \($0)" } ?? "Matching lines exactly")
        .accessibilityLabel("Line matching options")
    }
}

/// A single unified-diff line (or pair, for a modified row).
struct UnifiedRowView: View {
    let row: DiffRow
    var isCurrent: Bool = false
    /// Syntax tokens for the row's left (A) and right (B) lines.
    var leftTokens: [SyntaxToken] = []
    var rightTokens: [SyntaxToken] = []
    var find = RowFindHighlights()
    /// The A and B line endings, drawn as badges with invisibles shown.
    var leftEnding: LineEnding? = nil
    var rightEnding: LineEnding? = nil
    var gutter = GutterLayout()
    /// The row's lines for Copy Hunk as Patch; nil where there's no change to copy.
    var hunkLines: HunkLines? = nil
    /// Copy Change to A / B for the row's change (context menu only: no divider here).
    var changeCopy: ChangeCopy? = nil

    var body: some View {
        VStack(spacing: 0) {
            switch row.kind {
            case .equal:
                if let left = row.leftText, let right = row.rightText, !left.hasSameBytes(as: right) {
                    // A match only under the line-matching options: show both spellings, dimmed.
                    Group {
                        // −/+ say which line is A and which is B; the dimming says it isn't a change.
                        line(marker: "−", old: row.leftNumber, new: nil, text: left, kind: .equal, highlights: [],
                             tokens: leftTokens, find: find.left, ending: leftEnding?.rawValue)
                        line(marker: "+", old: nil, new: row.rightNumber, text: right, kind: .equal, highlights: [],
                             tokens: rightTokens, find: find.right, ending: rightEnding?.rawValue)
                    }
                    .opacity(0.45)
                } else {
                    // An ignored blank line exists on only one side; show whichever side has it.
                    // Otherwise the two sides are identical and A's text is drawn once.
                    // Both numbers: B's line numbers drift from A's after any insertion or deletion.
                    line(marker: " ", old: row.leftNumber, new: row.rightNumber,
                         text: row.leftText ?? row.rightText, kind: .equal, highlights: [],
                         tokens: row.leftText != nil ? leftTokens : rightTokens,
                         find: row.leftText != nil ? find.left : find.right,
                         ending: LineEnding.label(left: leftEnding, right: rightEnding,
                                                  hasLeft: row.leftText != nil, hasRight: row.rightText != nil))
                        .opacity(row.isIgnored ? 0.45 : 1)
                }
            case .inserted:
                line(marker: "+", old: nil, new: row.rightNumber, text: row.rightText, kind: .inserted, highlights: row.rightHighlights,
                     tokens: rightTokens, find: find.right, ending: rightEnding?.rawValue, move: row.move)
            case .deleted:
                line(marker: "−", old: row.leftNumber, new: nil, text: row.leftText, kind: .deleted, highlights: row.leftHighlights,
                     tokens: leftTokens, find: find.left, ending: leftEnding?.rawValue, move: row.move)
            case .modified:
                line(marker: "−", old: row.leftNumber, new: nil, text: row.leftText, kind: .deleted, highlights: row.leftHighlights,
                     tokens: leftTokens, find: find.left, ending: leftEnding?.rawValue)
                line(marker: "+", old: nil, new: row.rightNumber, text: row.rightText, kind: .inserted, highlights: row.rightHighlights,
                     tokens: rightTokens, find: find.right, ending: rightEnding?.rawValue)
            }
        }
        .background(isCurrent ? Theme.brand.opacity(0.12) : .clear)
        // Selecting a line copies what's drawn (tabs expanded); these copy the source text.
        .contextMenu {
            DiffRowCopyMenu(left: row.leftText, right: row.rightText, hunkLines: hunkLines,
                            changeCopy: changeCopy)
        }
    }

    @ViewBuilder
    private func line(marker: String, old: Int?, new: Int?, text: String?, kind: DiffRow.Kind, highlights: [Range<Int>],
                      tokens: [SyntaxToken], find: LineFindHighlights, ending: String?,
                      move: DiffRow.Move? = nil) -> some View {
        let accent = Theme.color(for: kind, moved: move != nil)
        VStack(alignment: .leading, spacing: 0) {
            // On a strip of its own above the block's first line, past the gutter, so it covers
            // no code and the code column keeps its width.
            if let move, move.startsBlock {
                MovedBlockBadge(move: move, movedTo: kind == .deleted)
                    .padding(.leading, 2.5 + 4 + gutter.numberWidth * 2 + 12 + 14)
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            unifiedLine(marker: marker, old: old, new: new, text: text, kind: kind, highlights: highlights,
                        tokens: tokens, find: find, ending: ending, accent: accent)
        }
        .background(alignment: .leading) {
            Rectangle().fill(kind.isChange ? accent : .clear).frame(width: 2.5)
        }
        .background(Theme.fill(for: kind, moved: move != nil))
    }

    @ViewBuilder
    private func unifiedLine(marker: String, old: Int?, new: Int?, text: String?, kind: DiffRow.Kind,
                             highlights: [Range<Int>], tokens: [SyntaxToken], find: LineFindHighlights,
                             ending: String?, accent: Color) -> some View {
        // On the first baseline, so a wrapped line shows its numbers once, at its top.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // A's (old) and B's (new) line numbers, each sized to the file's widest number.
            Text(old.map(String.init) ?? "")
                .font(Theme.gutterFont).foregroundStyle(.secondary.opacity(0.7))
                .frame(width: gutter.numberWidth, alignment: .trailing).padding(.leading, 4)
                .accessibilityLabel(old.map { "Old line \($0)" } ?? "")
                .accessibilityHidden(old == nil)
            Text(new.map(String.init) ?? "")
                .font(Theme.gutterFont).foregroundStyle(.secondary.opacity(0.7))
                .frame(width: gutter.numberWidth, alignment: .trailing).padding(.horizontal, 6)
                .accessibilityLabel(new.map { "New line \($0)" } ?? "")
                .accessibilityHidden(new == nil)
            Text(marker)
                .font(Theme.codeFont).foregroundStyle(accent == .clear ? .secondary : accent)
                .frame(width: 14)
            DiffLineText(text: text ?? "", highlights: highlights, isRemoved: kind == .deleted,
                         tokens: tokens, find: find, ending: ending)
                .equatable()
        }
        .padding(.leading, 2.5)  // the change bar
        .padding(.vertical, 1.5)
    }
}
