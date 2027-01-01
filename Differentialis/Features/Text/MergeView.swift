import SwiftUI
import UniformTypeIdentifiers

struct MergeView: View {
    @Bindable var session: MergeSession
    @Environment(AppModel.self) private var model
    /// The window's undo manager: Review choices register here so Edit ▸ Undo (⌘Z) reverts them.
    @Environment(\.undoManager) private var undoManager
    /// The region Next/Previous Change last moved to, highlighted in Review.
    @State private var currentStopID: UUID?
    /// Bumped on every navigation so pressing ⌘] on the only conflict scrolls back to it.
    @State private var scrollRequest = 0
    /// Scroll identity for the line-ending choice, which is not a hunk.
    @State private var lineStyleStopID = UUID()
    /// Which Review cards are on screen, for the change overview ruler.
    @State private var overviewViewport = OverviewViewport()
    /// Sideways scrolling for Review's lines while Wrap Lines is off.
    @State private var horizontalScroll = HorizontalScroll()
    /// View ▸ Resolve Conflict ▸ Advance to Next Conflict After Choosing.
    @AppStorage(MergeNavigation.autoAdvanceKey) private var autoAdvance = false
    /// Show Base: conflict cards add the common ancestor between Left and Right, and highlight
    /// each side against it. Off by default; remembered for every merge.
    @AppStorage(MergeNavigation.showBaseKey) private var showBase = false

    // Find (⌘F) in Review, and Go to Line (⌘L) in Result. In Result, Find is the editor's own.
    @State private var findVisible = false
    @State private var findQuery = ""
    @State private var findOptions = TextSearchOptions()
    @State private var findMatches: [MergeSearchMatch] = []
    @State private var findHasMore = false
    /// ⌘G / ⇧⌘G pressed while Find was closed: the direction to step once the search it started
    /// has matches.
    @State private var pendingFindStep: Int?
    @State private var findByHunk: [UUID: HunkFindHighlights] = [:]
    @State private var findIndex: Int?
    @State private var findFocusRequest = 0
    @State private var findScrollRequest = 0
    @State private var goToLineVisible = false
    @State private var goToLineFocusRequest = 0
    @State private var resultEditorHandle = CodeEditorHandle()
    /// The current match's hunk, part, and line, so re-searching after a resolve or an option
    /// change carries on there.
    @State private var findAnchor: TextSearch.ReviewAnchor?
    /// The line the current match is on, to scroll only when a re-search moves it.
    @State private var findCurrentLine: MergeLineID?
    @FocusState private var findFieldFocused: Bool
    @FocusState private var goToLineFieldFocused: Bool
    /// A source changed on disk while the merge had unsaved work: offer a reload instead of
    /// discarding the work automatically.
    @State private var sourcesChanged = false
    @AppStorage(AutoRefresh.key) private var autoRefresh = AutoRefresh.defaultEnabled
    /// Try Syntax-Aware Merge: running, its proposal to accept, or why there is none.
    @State private var syntaxMergeRunning = false
    @State private var syntaxProposal: SyntaxMergeProposal?
    @State private var syntaxMergeError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            if sourcesChanged {
                sourcesChangedBanner
            }
            if findVisible && canFindInReview {
                FindBar(query: $findQuery, options: $findOptions,
                        matchCount: findMatches.count, hasMoreMatches: findHasMore, currentIndex: findIndex,
                        focusRequest: findFocusRequest, fieldFocused: $findFieldFocused,
                        next: { stepFind(1) }, previous: { stepFind(-1) },
                        close: { findVisible = false; pendingFindStep = nil })
                Divider().opacity(0.4)
            }
            if goToLineVisible && session.loaded && session.loadError == nil {
                GoToLineBar(side: .constant(.left), showsSidePicker: false,
                            focusRequest: goToLineFocusRequest, fieldFocused: $goToLineFieldFocused,
                            go: goToResultLine, close: { goToLineVisible = false })
                Divider().opacity(0.4)
            }
            if let loadError = session.loadError {
                ContentUnavailableView("Couldn’t load files", systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
            } else if !session.loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.presentation == .review {
                review
            } else {
                resultEditor
            }
        }
        .codeFontZoomGesture()
        // The session outlives this view, so coming back to an already-loaded merge keeps its
        // choices and edits instead of re-reading the sources.
        .task {
            if session.needsLoad {
                await session.load()
            } else if autoRefresh {
                // Coming back to a merge: its sources may have changed while it was out of view.
                await sourcesChangedOnDisk()
            }
        }
        .onSourceFilesChange([session.base, session.left, session.right]) { await sourcesChangedOnDisk() }
        // Any reload (⌘R, the banner, a change on disk) answers the banner.
        .onChange(of: session.loaded) { _, loaded in
            if loaded {
                sourcesChanged = false
            } else {
                // A proposal from before a reload can't be used any more.
                syntaxProposal = nil
            }
        }
        .onAppear { session.undoManager = undoManager }
        .onChange(of: undoManager) { old, new in
            old?.removeAllActions(withTarget: session)
            session.undoManager = new
        }
        // The window's undo manager is shared by every sidebar item, so a choice must not stay
        // undoable from another comparison (and it holds the session unowned).
        .onDisappear {
            undoManager?.removeAllActions(withTarget: session)
            session.undoManager = nil
        }
        .task(id: findKey) { await search() }
        // Offered only once a merge with conflicts is on screen and Mergiraf is found.
        .task(id: session.loaded && !session.conflictIDs.isEmpty) { await session.findSyntaxMerger() }
        .sheet(item: $syntaxProposal) { proposal in
            SyntaxMergeProposalView(proposal: proposal) {
                if !session.accept(proposal) {
                    syntaxMergeError = SyntaxMerger.Failure.outdated.localizedDescription
                }
            }
        }
        .alert("No syntax-aware merge", isPresented: Binding(get: { syntaxMergeError != nil },
                                                             set: { if !$0 { syntaxMergeError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(syntaxMergeError ?? "")
        }
        // Colors follow the merge, so a large file isn't held back by them. The first hunk's id is new
        // with every load.
        .task(id: Theme.syntaxHighlighting && session.loaded ? session.hunks.first?.id : nil) {
            if Theme.syntaxHighlighting { await session.loadSyntax() }
        }
        // Show Base turned on after the merge loaded: compute each side against Base, off-main.
        .task(id: showBase && session.loaded && !session.baseHighlightsReady) {
            if showBase { await session.loadBaseHighlights() }
        }
        .focusedSceneValue(\.diffCommands, DiffCommandActions(
            nextChange: canNavigate ? { navigate(1) } : nil,
            prevChange: canNavigate ? { navigate(-1) } : nil,
            refresh: { reload() },
            find: canFind ? { showFind() } : nil,
            findNext: canFind ? { stepFind(1) } : nil,
            findPrevious: canFind ? { stepFind(-1) } : nil,
            goToLine: canFind ? { showGoToLine() } : nil,
            findInTextView: canFind && session.presentation == .result,
            // Straight to the Result editor, so ⌥⌘F and ⌘E work with focus on the toolbar too.
            textFinder: canFind && session.presentation == .result ? { resultEditorHandle.perform($0) } : nil,
            jumpToSelection: canFind && session.presentation == .result
                ? { resultEditorHandle.jumpToSelection() } : nil,
            save: session.loaded ? { save() } : nil,
            chooseMergeSource: choicesAtCurrentStop.isEmpty ? nil : { source in
                guard let stop = keyboardStopID, choicesAtCurrentStop.contains(source) else { return }
                choose(source, at: stop, reveal: true)
            },
            mergeSourceChoices: choicesAtCurrentStop))
    }

    private var review: some View {
        // Review numbers its lines as the Result it generates, which is what Go to Line opens.
        // Once the Result is edited by hand those numbers no longer match it, so they're hidden.
        let resultLines = session.resultDirty ? nil : ThreeWayMerge.resultLines(session.hunks)
        let gutterWidth = resultLines.map { lines in
            GutterLayout.current(maxLine: lines.last.map { $0.start + $0.count - 1 } ?? 0).numberWidth
        }
        let syntax = Theme.syntaxHighlighting ? session.syntax : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if session.lineStyleConflict {
                        LineStyleConflictBlock(base: session.baseLineStyle,
                                               left: session.leftLineStyle,
                                               right: session.rightLineStyle,
                                               isCurrent: currentStopID == lineStyleStopID) { source in
                            choose(source, at: lineStyleStopID)
                        }
                            .id(lineStyleStopID)
                            .overviewItem(lineStyleStopID, in: overviewViewport)
                    }
                    // Long hunks are split into rows of a few dozen lines, so the lazy stack
                    // only lays out the lines near the viewport (#102).
                    ForEach(MergeReviewLayout.rows(session.hunks)) { row in
                        let hunk = session.hunks[row.hunkIndex]
                        HunkBlock(hunk: hunk, row: row, isCurrent: hunk.id == currentStopID,
                                  find: findHighlights(for: hunk.id),
                                  numbers: resultLines?[row.hunkIndex], gutterWidth: gutterWidth ?? 0,
                                  differences: session.conflictHighlights[hunk.id],
                                  showBase: showBase,
                                  syntax: syntax,
                                  highlightsAgainstBase: session.baseHighlightsReady) { source in
                            choose(source, at: hunk.id)
                        }
                        .id(row.id)
                        .overviewItem(row.id, item: hunk.id, units: row.units, in: overviewViewport)
                    }
                }
                .padding(.vertical, 6)
            }
            // Before the ruler's inset, so the sideways scroll bar stays under the lines.
            .horizontalLineScrolling(horizontalScroll, content: session.hunks.first?.id)
            // A Base column changes the conflict columns' width, so their lines measure again.
            .onChange(of: showBase) { _, _ in horizontalScroll.reset() }
            .safeAreaInset(edge: .trailing, spacing: 0) {
                OverviewRulerView(ruler: .merge(hunks: session.hunks, lineStyleConflict: session.lineStyleConflict,
                                                lineStyleID: lineStyleStopID, showBase: showBase),
                                  viewport: overviewViewport) {
                    proxy.overviewScroll($0, hunks: session.hunks, showBase: showBase, viewport: overviewViewport)
                }
            }
            .background(Theme.well)
            .onChange(of: scrollRequest) { _, _ in
                // A late line scroll from an earlier ruler click mustn't pull the view back.
                overviewViewport.cancelPendingScroll()
                guard let id = currentStopID else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: findScrollRequest) { _, request in
                overviewViewport.cancelPendingScroll()
                guard let findIndex, findIndex < findMatches.count else { return }
                let match = findMatches[findIndex]
                revealSideways(match)
                // Bring the line's row into the lazy stack, then centre the matching line: a long
                // hunk is several rows (`MergeReviewLayout`).
                proxy.scrollTo(MergeReviewLayout.rowID(hunk: match.hunkID, part: match.part, line: match.line),
                               anchor: .center)
                Task { @MainActor in
                    // Give the lazy stack a moment to lay the hunk out, so its lines have ids.
                    try? await Task.sleep(for: .milliseconds(30))
                    guard request == findScrollRequest else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(MergeLineID(hunk: match.hunkID, part: match.part, line: match.line),
                                       anchor: .center)
                    }
                }
            }
            // The conflict chip can switch from Result to Review, which mounts this list after the
            // request was made, so a pending target is honoured on appear as well.
            .onAppear {
                // Deferred a turn so the lazy list has laid out before scrollTo runs.
                guard currentStopID != nil else { return }
                Task { @MainActor in scrollRequest &+= 1 }
            }
        }
    }

    /// With Wrap Lines off, scrolls sideways to a Find match past the edge of its line's column.
    private func revealSideways(_ match: MergeSearchMatch) {
        guard let hunk = session.hunks.first(where: { $0.id == match.hunkID }) else { return }
        let lines: [String]
        let column: String
        switch match.part {
        case .left: lines = hunk.leftLines; column = "conflict"
        case .right: lines = hunk.rightLines; column = "conflict"
        case .base: lines = hunk.baseLines; column = "conflictBase"
        case .chosen: lines = hunk.chosen; column = hunk.resolution == .unchanged ? "unchanged" : "resolved"
        }
        guard match.line < lines.count else { return }
        horizontalScroll.reveal(match.range, in: lines[match.line], column: column, invisibles: false)
    }

    // MARK: - Find and Go to Line

    private var canFind: Bool { session.loaded && session.loadError == nil }
    private var canFindInReview: Bool { canFind && session.presentation == .review }

    /// Re-run Find when the query, its options, or a hunk's resolution changes.
    private struct FindKey: Hashable {
        let visible: Bool
        let query: String
        let options: TextSearchOptions
        let hunks: [UUID]
        let resolutions: [MergeResolution]
        let showBase: Bool
    }

    private var findKey: FindKey {
        FindKey(visible: findVisible && canFindInReview, query: findQuery, options: findOptions,
                hunks: session.hunks.map(\.id), resolutions: session.hunks.map(\.resolution),
                showBase: showBase)
    }

    private func showFind() {
        if session.presentation == .result {
            // Result is a text view with its own find bar.
            resultEditorHandle.perform(.showFindInterface)
            return
        }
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

    /// Go to Line opens the line in the Result the merge saves; Review's line numbers are the same
    /// lines while the Result hasn't been edited by hand.
    private func goToResultLine(_ line: Int) {
        session.presentation = .result
        resultEditorHandle.goToLine(line)
    }

    private func stepFind(_ delta: Int) {
        if session.presentation == .result {
            resultEditorHandle.perform(delta > 0 ? .nextMatch : .previousMatch)
            return
        }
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
        // After ⌘] / ⌘[ moved to another hunk, carry on from there instead.
        // The line-ending stop sits above every hunk.
        if findAnchor == nil, let currentStopID,
           let anchor = currentStopID == lineStyleStopID
               ? 0 : TextSearch.reviewLinePositions(of: session.hunks, showBase: showBase)[currentStopID] {
            let atOrAfter = TextSearch.startIndex(of: findMatches, at: anchor) { $0.position } ?? 0
            next = delta > 0 ? atOrAfter : (atOrAfter - 1 + findMatches.count) % findMatches.count
        }
        setCurrentMatch(next)
        findScrollRequest &+= 1
    }

    private func setCurrentMatch(_ index: Int?) {
        findIndex = index
        guard let index, index < findMatches.count else {
            findAnchor = nil
            findCurrentLine = nil
            return
        }
        let match = findMatches[index]
        findAnchor = TextSearch.reviewAnchor(for: match)
        findCurrentLine = MergeLineID(hunk: match.hunkID, part: match.part, line: match.line)
    }

    private func search() async {
        guard findKey.visible, !findQuery.isEmpty else {
            findMatches = []
            findHasMore = false
            findByHunk = [:]
            setCurrentMatch(nil)
            return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let query = findQuery, options = findOptions, hunks = session.hunks, showBase = showBase
        let (found, hasMore) = TextSearch.truncated(await offMain {
            TextSearch.matches(of: query, in: hunks, options: options, showBase: showBase,
                               limit: TextSearch.matchLimit + 1)
        })
        guard !Task.isCancelled else { return }
        var byHunk: [UUID: HunkFindHighlights] = [:]
        for match in found {
            byHunk[match.hunkID, default: [:]][match.part, default: [:]][match.line, default: LineFindHighlights()]
                .matches.append(match.range)
        }
        findMatches = found
        findHasMore = hasMore
        findByHunk = byHunk
        // Carry on from the match the user was on (resolving a hunk re-runs the search), else from
        // the hunk Next/Previous Change last moved to.
        let anchor = findAnchor.flatMap { TextSearch.reviewPosition(of: $0, in: hunks, showBase: showBase) }
            ?? currentStopID.flatMap { TextSearch.reviewLinePositions(of: hunks, showBase: showBase)[$0] }
        let previousLine = findCurrentLine
        if let delta = pendingFindStep {
            // The ⌘G / ⇧⌘G that reopened Find: step from where the user is, in its direction.
            pendingFindStep = nil
            setCurrentMatch(TextSearch.entryIndex(of: found, at: anchor, stepping: delta) { $0.position })
        } else {
            setCurrentMatch(TextSearch.startIndex(of: found, at: anchor) { $0.position })
        }
        // Don't move the view when the current match is still on the line it was on.
        if findIndex != nil, findCurrentLine != previousLine { findScrollRequest &+= 1 }
    }

    /// Find highlights for one hunk, by part and line, with the current match marked.
    private func findHighlights(for hunkID: UUID) -> HunkFindHighlights {
        var result = findByHunk[hunkID] ?? [:]
        if let findIndex, findIndex < findMatches.count, findMatches[findIndex].hunkID == hunkID {
            let match = findMatches[findIndex]
            result[match.part, default: [:]][match.line, default: LineFindHighlights()].current = match.range
        }
        return result
    }

    // MARK: - Navigation

    private var navigationStops: [MergeNavigation.Stop] {
        MergeNavigation.stops(hunks: session.hunks, lineStyleConflict: session.lineStyleConflict,
                              lineStyleID: lineStyleStopID)
    }

    /// ⌘] / ⌘[ act on the Review list; the Result editor keeps its own text navigation.
    private var canNavigate: Bool {
        session.loaded && session.loadError == nil && session.presentation == .review
            && navigationStops.contains { $0.changed }
    }

    private func navigate(_ delta: Int) {
        guard let target = MergeNavigation.target(from: currentStopID, delta: delta, in: navigationStops)
        else { return }
        move(to: target)
    }

    // MARK: - Choices

    /// The choices View ▸ Resolve Conflict (⌃⌘1…⌃⌘5) can make on the stop ⌘] / ⌘[ last moved
    /// to: every source for a change or conflict, and Left, Right, or Base for the line-ending
    /// conflict. None outside Review, where that stop isn't shown.
    private var choicesAtCurrentStop: Set<MergeResolution> {
        guard session.loaded, session.loadError == nil, session.presentation == .review,
              let stop = keyboardStopID else { return [] }
        if stop == lineStyleStopID {
            return session.lineStyleConflict ? [.takeLeft, .takeRight, .takeBase] : []
        }
        guard session.hunks.contains(where: { $0.id == stop && $0.isChange }) else { return [] }
        return Set(MergeResolution.choices)
    }

    /// Where a choice key acts: the stop ⌘] / ⌘[ moved to, or before any navigation (a fresh
    /// load or Refresh) the first unresolved conflict, which the choice then scrolls to.
    private var keyboardStopID: UUID? {
        currentStopID ?? MergeNavigation.firstUnresolvedConflict(in: navigationStops)
    }

    /// A choice on a hunk or the line-ending conflict, from its card or the keyboard. Navigation
    /// carries on from there; with auto-advance on, resolving a conflict moves to the next one.
    /// `reveal` scrolls to the stop when it stays current (a keyboard choice may be off screen).
    private func choose(_ source: MergeResolution, at stopID: UUID, reveal: Bool = false) {
        let wasConflict = navigationStops.contains { $0.id == stopID && $0.unresolvedConflict }
        if stopID == lineStyleStopID {
            guard let style = session.lineStyle(for: source) else { return }
            session.resolveLineStyle(style)
        } else {
            session.resolve(hunk: stopID, as: source)
        }
        currentStopID = stopID
        if autoAdvance, wasConflict,
           let next = MergeNavigation.nextConflict(afterChoiceAt: stopID, in: navigationStops) {
            move(to: next)
        } else if reveal {
            move(to: stopID)
        }
    }

    private func jumpToFirstConflict() {
        guard let target = MergeNavigation.firstUnresolvedConflict(in: navigationStops) else { return }
        session.presentation = .review
        move(to: target)
    }

    private func jumpToNextNearbyEdit() {
        guard let target = MergeNavigation.nextNearbyEdit(from: currentStopID, in: session.hunks) else { return }
        session.presentation = .review
        move(to: target)
    }

    private func trySyntaxMerge() {
        guard !syntaxMergeRunning else { return }
        syntaxMergeRunning = true
        Task { @MainActor in
            defer { syntaxMergeRunning = false }
            do {
                syntaxProposal = try await session.trySyntaxMerge()
            } catch {
                syntaxMergeError = error.localizedDescription
            }
        }
    }

    private func move(to id: UUID) {
        currentStopID = id
        // The next search or ⌘G starts from here, not from the last match.
        findAnchor = nil
        scrollRequest &+= 1
    }

    /// One row, or two (without the color legend) in a window too narrow for that: every control
    /// keeps its full width, so a row that's too wide would push Save and the sidebar out of view.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                headerTitle
                legends
                Spacer()
                presentationPicker
                statusChips
                reviewControls()
                if canEditMerge { lineEndingMenu }
                saveButton
            }
            // About the width with every control showing, so that resolving a conflict or editing the
            // Result doesn't change the number of rows.
            .frame(minWidth: session.conflictIDs.isEmpty ? 1_060 : 1_400)
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    headerTitle
                    Spacer(minLength: 0)
                    presentationPicker
                    if canEditMerge { lineEndingMenu }
                    saveButton
                }
                // The full text fits the smallest window except with everything showing at once.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        statusChips
                        Spacer(minLength: 0)
                        reviewControls()
                    }
                    HStack(spacing: 12) {
                        statusChips
                        Spacer(minLength: 0)
                        reviewControls(shortTitles: true)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var canEditMerge: Bool { session.loaded && session.loadError == nil }

    private var headerTitle: some View {
        Label("3-Way Merge", systemImage: "arrow.triangle.merge")
            .font(.system(size: 13, weight: .semibold))
            .fixedSize()
    }

    private var legends: some View {
        HStack(spacing: 6) {
            legend("Base", .secondary)
            legend("Left", Theme.removed)
            legend("Right", Theme.modified)
        }
        .fixedSize()
    }

    @ViewBuilder
    private var presentationPicker: some View {
        if session.loaded {
            GlassSegmentedControl(
                selection: $session.presentation,
                options: [
                    .init(value: .review, title: "Review", systemImage: "list.bullet.rectangle"),
                    .init(value: .result, title: "Result", systemImage: "square.and.pencil"),
                ],
                compact: true)
            .fixedSize()
        }
    }

    @ViewBuilder
    private var statusChips: some View {
        if session.unresolvedConflicts > 0 {
            let count = session.unresolvedConflicts
            Button(action: jumpToFirstConflict) {
                StatChip(text: "\(count) conflict\(count == 1 ? "" : "s")",
                         color: Theme.conflict, systemImage: "exclamationmark.triangle.fill")
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Show the first unresolved conflict (⌘] for the next)")
            .accessibilityLabel("\(count) unresolved conflict\(count == 1 ? "" : "s")")
            .accessibilityHint("Shows the first unresolved conflict")
        } else if session.loaded {
            StatChip(text: "Resolved", color: Theme.added, systemImage: "checkmark.seal.fill")
                .fixedSize()
        }
        if session.loaded, session.nearbyEdits > 0 { nearbyEditsButton }
        if session.resultDirty {
            StatChip(text: "Edited", color: Theme.brandAlt, systemImage: "pencil")
                .fixedSize()
        }
    }

    /// Review only: in Result, ⌘Z belongs to the editor, and with hand edits the text wouldn't
    /// change to match.
    @ViewBuilder
    private func reviewControls(shortTitles: Bool = false) -> some View {
        if canEditMerge, session.presentation == .review {
            // Kept while any card that was a conflict could come back (undo), so it doesn't
            // come and go as the last conflict is resolved.
            if !session.conflictIDs.isEmpty { showBaseToggle }
            if session.simpleConflicts > 0 { resolveSimpleButton(shortTitle: shortTitles) }
            if session.unresolvedConflicts > 0 { resolveAllMenu }
        }
    }

    private var saveButton: some View {
        Button { save() } label: {
            Label(session.savesToOutput ? "Save" : "Save Merged…", systemImage: "square.and.arrow.down")
        }
        .help("Save the merged result (⌘S)")
        .buttonStyle(.glass)
        .fixedSize()
        .disabled(!session.loaded)
    }

    /// How many places both sides edited nearby lines (`MergeSession.nearbyEdits`); steps through them.
    private var nearbyEditsButton: some View {
        let count = session.nearbyEdits
        let places = "\(count) place\(count == 1 ? "" : "s")"
        return Button(action: jumpToNextNearbyEdit) {
            StatChip(text: "\(count) nearby edit\(count == 1 ? "" : "s")",
                     color: Theme.modified, systemImage: "eye")
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Left and Right edited neighboring lines in \(places), and both edits were kept. Click to check the next one.")
        .accessibilityLabel("\(places) where both sides edited nearby lines")
        .accessibilityHint("Shows the next one")
    }

    /// Show Base: adds the common ancestor to each conflict card. Shown in Review when the merge
    /// has conflicts; the choice is kept for every merge (also View ▸ Resolve Conflict). Icon-only,
    /// since the header is already full; a button-style toggle shows its on state.
    private var showBaseToggle: some View {
        Toggle(isOn: $showBase) {
            Label("Show Base", systemImage: "rectangle.split.3x1")
                .labelStyle(.iconOnly)
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help(showBase ? "Hide Base: show conflicts as Left and Right only"
                       : "Show Base: put the common ancestor between Left and Right in each conflict, with each side’s changes from it highlighted")
        .accessibilityLabel("Show Base")
    }

    /// Takes the word-level merge of every conflict whose sides change different parts of the same
    /// lines, as one undo step. Offered, never applied on open.
    private func resolveSimpleButton(shortTitle: Bool) -> some View {
        let count = session.simpleConflicts
        let summary = "\(count) conflict\(count == 1 ? "" : "s") can be resolved automatically"
        return Button { session.resolveSimpleConflicts() } label: {
            Label(shortTitle ? "Resolve \(count) Simple"
                      : count == 1 ? "Resolve 1 Simple Conflict" : "Resolve \(count) Simple Conflicts",
                  systemImage: "wand.and.stars")
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help("\(summary): Left and Right change different parts of the same lines, so both edits are kept. Each stays changeable, and Edit ▸ Undo reverts it.")
        .accessibilityHint(summary)
    }

    /// Resolves every conflict still open the same way, as one undo step.
    private var resolveAllMenu: some View {
        let contentConflicts = session.hunks.contains { $0.isConflict && !$0.resolved }
        return Menu {
            Section("Resolve All Remaining Conflicts") {
                ForEach(MergeResolution.choices, id: \.self) { source in
                    Button("Take \(source.choiceTitle)") { session.resolveAllRemaining(as: source) }
                        // Both names no line ending, so it can't settle that conflict alone.
                        .disabled(!contentConflicts && session.lineStyle(for: source) == nil)
                }
            }
            if session.canTrySyntaxMerge {
                Section("Mergiraf") {
                    Button("Try Syntax-Aware Merge…") { trySyntaxMerge() }
                        .disabled(syntaxMergeRunning)
                }
            }
        } label: {
            Label(syntaxMergeRunning ? "Merging…" : "Resolve All", systemImage: "checklist")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Resolve every remaining conflict with the same choice. Edit ▸ Undo reverts it.")
    }

    /// The output line ending and final newline, which can be inspected or changed at any time.
    /// Picking one here also settles a line-ending conflict.
    private var lineEndingMenu: some View {
        let open = session.lineStyleConflict
        let current = TextLineStyle(ending: session.lineEnding, finalNewline: session.finalNewline)
        return Menu {
            // While Left and Right disagree, only a whole source style is offered: an ending alone
            // would silently keep a final-newline value nobody chose, and vice versa.
            if !open {
                Picker("Line Ending", selection: Binding(
                    get: { session.lineEnding },
                    set: { session.resolveLineStyle(TextLineStyle(ending: $0, finalNewline: session.finalNewline)) })) {
                    ForEach(TextLineStyle.endings, id: \.ending) { option in
                        Text(option.name).tag(option.ending)
                    }
                }
                .pickerStyle(.inline)
                Toggle("Final Newline", isOn: Binding(
                    get: { session.finalNewline },
                    set: { session.resolveLineStyle(TextLineStyle(ending: session.lineEnding, finalNewline: $0)) }))
            }
            Section(open ? "Choose a Source’s Style" : "Use a Source’s Style") {
                Button("Base: \(session.baseLineStyle.label)") { session.resolveLineStyle(session.baseLineStyle) }
                Button("Left: \(session.leftLineStyle.label)") { session.resolveLineStyle(session.leftLineStyle) }
                Button("Right: \(session.rightLineStyle.label)") { session.resolveLineStyle(session.rightLineStyle) }
            }
        } label: {
            Label(open ? "Line ending: choose" : current.label,
                  systemImage: open ? "exclamationmark.triangle.fill" : "return")
                .foregroundStyle(open ? Theme.conflict : .secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(open ? "Left and Right use different line endings: choose the output’s"
                   : "The saved file’s line ending and final newline. Click to change them.")
        .accessibilityLabel(open ? "Line ending conflict" : "Line ending: \(current.label)")
    }

    /// Refresh (⌘R) and the changed-on-disk banner's Reload: asks before discarding unsaved work.
    private func reload() {
        guard session.confirmDiscardingChanges(before: .reload) else { return }
        currentStopID = nil
        sourcesChanged = false
        Task { await session.load() }
    }

    /// A source file changed on disk: reload a merge with nothing to lose, or else say so and let
    /// the person choose (`sourcesChangedBanner`).
    private func sourcesChangedOnDisk() async {
        // A load that failed (a file missing mid-checkout) is retried too.
        guard session.loaded || session.loadError != nil, session.sourcesChangedOnDisk else { return }
        if session.hasUnsavedChanges {
            sourcesChanged = true
        } else {
            currentStopID = nil
            sourcesChanged = false
            await session.load()
        }
    }

    private var sourcesChangedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.modified)
            Text("A file in this merge changed on disk. Reload to merge the new version, or Ignore to keep working on this one.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 12)
            Button("Ignore") {
                session.acknowledgeSourceChanges()
                sourcesChanged = false
            }
                .buttonStyle(.borderless)
                .help("Keep working on the merge as loaded")
            Button("Reload…") { reload() }
                .buttonStyle(.glassProminent).tint(Theme.brand)
                .controlSize(.small)
                .help("Re-read the files; asks to save your work first")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }

    /// The Save button and File ▸ Save (⌘S).
    private func save() {
        // A merge from git mergetool is finished by saving it resolved: git is waiting on the
        // close. A save that keeps conflict markers is progress, so the merge stays open. A
        // conflict opened from the Repository view also saves to its file, but nothing is waiting
        // on it, so its tab stays open.
        let finishes = session.waitToken != nil && session.savesToOutput
        if session.saveInteractively(), finishes, session.outputResolved {
            model.finishMerge(session)
        }
    }

    private var resultEditor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(session.resultDirty
                     ? "Manual edits take precedence over the hunk selections."
                     : "This is the exact text that will be saved.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if session.resultDirty {
                    Button("Reset from Review") {
                        session.resetResultFromReview()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.ultraThinMaterial)

            PlainCodeEditor(text: Binding(
                get: { session.resultText },
                set: { session.editResult($0) }),
                font: DiffEditorStyle.codeFont(Theme.codeFontSize),
                tabWidth: Theme.tabWidth,
                accessibilityLabel: "Merged result",
                handle: resultEditorHandle,
                showsLineNumbers: true,
                wrapsLines: Theme.wrapLines,
                codeColors: .current(for: session.resultLanguage))
                .padding(8)
                .background(Theme.well)
        }
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// The save and discard prompts for a merge session. They live with the view layer because they
/// run AppKit alerts and panels; `AppModel` uses them when closing a merge or quitting.
@MainActor
extension MergeSession {
    enum DiscardReason { case reload, close(title: String) }

    /// Asks before an action that would throw away unsaved merge work. Returns true when the
    /// action may go ahead: there was nothing to lose, the user saved, or chose not to save.
    func confirmDiscardingChanges(before reason: DiscardReason) -> Bool {
        guard loaded, hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch reason {
        case .reload:
            alert.messageText = "Save the merge before reloading?"
            alert.informativeText = "Reloading re-reads the files and discards your conflict choices and Result edits."
        case .close(let title):
            alert.messageText = "Save “\(title)” before closing?"
            alert.informativeText = "Your conflict choices and Result edits will be lost if you don’t save them."
        }
        alert.addButton(withTitle: savesToOutput ? "Save" : "Save…")
        alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: "Don’t Save")
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveInteractively()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Runs the save flow: conflict warnings, then the save panel. Returns true only when the
    /// Result was written.
    @discardableResult
    func saveInteractively() -> Bool {
        // Save rewrites every line to the chosen line ending, so an edited result needs that
        // choice made too.
        if lineStyleConflict {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Choose an output line-ending style"
            alert.informativeText = "Left and right use different line endings. Resolve the formatting conflict in Review before saving."
            alert.addButton(withTitle: "Review")
            alert.runModal()
            presentation = .review
            return false
        }

        // Never silently write the left side over an unresolved conflict — warn, then emit
        // standard conflict markers so nothing is lost.
        // Any remaining <<<<<<< or >>>>>>> marker counts as unresolved; a lone ======= line is
        // ignored because it is a Markdown or reStructuredText heading.
        let conflictMarkersRemain = containsConflictMarkers(resultText)
        if (!resultDirty && unresolvedConflicts > 0) || conflictMarkersRemain {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Unresolved conflicts"
            if conflictMarkersRemain {
                alert.informativeText = "The result still contains conflict markers. They will be saved as shown so you can finish resolving them later."
            } else {
                alert.informativeText = "\(unresolvedConflicts) conflict\(unresolvedConflicts == 1 ? " is" : "s are") still unresolved. It will be written with conflict markers so no content is lost."
            }
            alert.addButton(withTitle: "Save with Markers")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }

        if needsUTF8 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Save the merge as UTF-8?"
            alert.informativeText = "The result has characters that the files’ encoding, which looks like Latin-1, can’t store. If the files use another older encoding, saving as UTF-8 garbles their accented and non-Latin characters."
            // Cancel is the default, because the encoding is a guess.
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Save as UTF-8")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }

        let url: URL
        if savesToOutput, let output {
            // git mergetool (or a conflict opened from the Repository view) named the file to
            // write; asking again would just invite a wrong answer. But never write over changes
            // made to it since this merge was loaded without asking.
            if outputChangedOnDisk {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "“\(output.lastPathComponent)” changed on disk"
                alert.informativeText = "It was modified, resolved, or removed after this merge was opened. Saving replaces it with the merge result."
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            url = output
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = defaultSaveName
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let chosen = panel.url else { return false }
            url = chosen
        }

        do {
            try write(to: url)
            return true
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t save the merged file"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return false
        }
    }
}

private struct LineStyleConflictBlock: View {
    let base: TextLineStyle
    let left: TextLineStyle
    let right: TextLineStyle
    var isCurrent = false
    let choose: (MergeResolution) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Line-ending conflict — choose the output style",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.conflict)
            HStack(spacing: 8) {
                choice("Left", style: left, source: .takeLeft, key: 1)
                choice("Right", style: right, source: .takeRight, key: 2)
                choice("Base", style: base, source: .takeBase, key: 5)
            }
        }
        .padding(12)
        .background(Theme.conflict.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.conflict.opacity(0.4)))
        .currentMergeStop(isCurrent, shape: MergeCardShape(cornerRadius: 10, isFirst: true, isLast: true))
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func choice(_ title: String, style: TextLineStyle, source: MergeResolution,
                        key: Int) -> some View {
        Button {
            choose(source)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 10.5, weight: .bold))
                Text(style.label).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(7)
        }
        .buttonStyle(.bordered)
        .help("Use \(title)’s line ending (⌃⌘\(key) when selected)")
    }
}

/// Find matches in one hunk: by the part of the hunk, then by line index within that part.
typealias HunkFindHighlights = [MergeSearchPart: [Int: LineFindHighlights]]

/// Scroll identity of one line in merge Review, so Find can centre the matching line.
struct MergeLineID: Hashable {
    let hunk: UUID
    let part: MergeSearchPart
    let line: Int
}

private struct HunkBlock: View {
    let hunk: MergeHunk
    /// The part of the hunk this block draws: a long unchanged stretch or resolved card is split
    /// into several rows of the lazy list, each drawing some of its lines.
    let row: MergeReviewRow
    var isCurrent = false
    var find: HunkFindHighlights = [:]
    /// Where this hunk's lines are in the generated Result, or nil to show no line numbers.
    var numbers: MergeResultLines? = nil
    var gutterWidth: CGFloat = 0
    /// What differs between Left and Right (or each against Base), for a conflict card.
    var differences: MergeConflictHighlights? = nil
    /// Show Base: a Base column between Left and Right, with each side highlighted against it.
    var showBase = false
    /// Code colors, when they're on and ready.
    var syntax: MergeSyntax? = nil
    /// `differences` include each side against Base; until they do, the sides keep Left vs Right.
    var highlightsAgainstBase = false
    let choose: (MergeResolution) -> Void

    var body: some View {
        if hunk.resolution == .unchanged {
            unchangedView
        } else if hunk.isConflict && !hunk.resolved {
            conflictView
        } else {
            resolvedView
        }
    }

    private static let maxColoredCardLines = 2_000

    private func tokens(_ part: MergeSearchPart, _ line: Int) -> [SyntaxToken] {
        syntax?.tokens(for: hunk, part: part, line: line) ?? []
    }

    /// This row's lines of `chosen`, clamped in case the hunk changed under a stale row.
    private var rowLines: Range<Int> { row.lines.clamped(to: hunk.chosen.indices) }

    private var unchangedView: some View {
        let palette = Theme.syntax.dimmed
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rowLines, id: \.self) { index in
                lineText(hunk.chosen[index], color: .secondary.opacity(0.7), find: find[.chosen]?[index],
                         number: numbers.map { $0.start + index },
                         // A match's color would swallow faded ones.
                         tokens: find[.chosen]?[index] == nil ? tokens(.chosen, index) : [], palette: palette,
                         column: "unchanged")
                    .id(MergeLineID(hunk: hunk.id, part: .chosen, line: index))
            }
        }
        .padding(.horizontal, 14)
    }

    /// A resolved card, or the part of one this row draws. The rows of a split card join into
    /// one card: only the first has the header and rounded top, only the last the rounded bottom,
    /// and the border is open where rows meet.
    private var resolvedView: some View {
        let shape = MergeCardShape(cornerRadius: 8, isFirst: row.isFirst, isLast: row.isLast)
        return VStack(alignment: .leading, spacing: 0) {
            if row.isFirst {
                HStack(spacing: 8) {
                    Circle().fill(hunk.resolution.tint).frame(width: 7, height: 7)
                    Text(hunk.resolution == .autoMerged ? "Auto-merged" : "Took \(hunk.resolution.label)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(hunk.resolution.tint)
                    if hunk.nearbyPlace != nil {
                        Label("Both sides edited nearby lines", systemImage: "eye")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .help("Left and Right changed lines right next to each other. Both edits were kept, so check that they still work together. Making a choice here, even the same one, clears this note.")
                    }
                    Spacer()
                    sourceMenu
                }
                .padding(.bottom, 3)
            }
            ForEach(rowLines, id: \.self) { index in
                lineText(hunk.chosen[index], color: .primary, find: find[.chosen]?[index],
                         number: numbers.map { $0.start + index },
                         tokens: tokens(.chosen, index), column: "resolved")
                    .id(MergeLineID(hunk: hunk.id, part: .chosen, line: index))
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, row.isFirst ? 10 : 0)
        .padding(.bottom, row.isLast ? 10 : 0)
        .background(hunk.resolution.tint.opacity(0.08), in: shape.fill)
        .overlay { shape.border(hunk.resolution.tint.opacity(0.25)) }
        .currentMergeStop(isCurrent, shape: shape)
        .padding(.horizontal, 12)
        .padding(.top, row.isFirst ? 3 : 0)
        .padding(.bottom, row.isLast ? 3 : 0)
    }

    /// Highlight the sides against Base, and Base itself, only when Base is shown, its highlights
    /// are ready, and there is a Base: in an add/add conflict every line is new, and Left against
    /// Right says more.
    private var againstBase: Bool { showBase && highlightsAgainstBase && !hunk.baseLines.isEmpty }

    private var conflictView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.conflict)
                Text("Conflict: choose a side").font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.conflict)
            }
            HStack(alignment: .top, spacing: 8) {
                conflictColumn(title: "Left", part: .left, lines: hunk.leftLines, color: Theme.removed,
                               find: find[.left] ?? [:], firstNumber: numbers?.left,
                               differences: (againstBase ? differences?.leftFromBase : differences?.left) ?? [:],
                               differenceColor: Theme.removedHighlight) {
                    choose(.takeLeft)
                }
                if showBase {
                    // Base isn't in the Result, so it has no line numbers and no gutter, which
                    // makes its lines wider than the sides': it scrolls sideways as a column of
                    // its own.
                    conflictColumn(title: "Base", part: .base, lines: hunk.baseLines, color: .secondary,
                                   find: find[.base] ?? [:], firstNumber: nil,
                                   differences: againstBase ? differences?.base ?? [:] : [:],
                                   differenceColor: Theme.baseHighlight, column: "conflictBase") {
                        choose(.takeBase)
                    }
                }
                conflictColumn(title: "Right", part: .right, lines: hunk.rightLines, color: Theme.modified,
                               find: find[.right] ?? [:], firstNumber: numbers?.right,
                               differences: (againstBase ? differences?.rightFromBase : differences?.right) ?? [:],
                               differenceColor: Theme.modifiedHighlight) {
                    choose(.takeRight)
                }
            }
            HStack(spacing: 8) {
                Button("Use Both") { choose(.takeBoth) }
                    .buttonStyle(.bordered)
                    .help("Left’s lines, then Right’s (⌃⌘3 when selected)")
                Button("Use Both, Right First") { choose(.takeBothRightFirst) }
                    .buttonStyle(.bordered)
                    .help("Right’s lines, then Left’s (⌃⌘4 when selected)")
                // The Base column has its own Use button while it's shown.
                if !showBase {
                    Button("Use Base") { choose(.takeBase) }
                        .buttonStyle(.bordered)
                        .help("The common ancestor’s lines (⌃⌘5 when selected)")
                }
                if hunk.autoMerged != nil {
                    Button { choose(.autoMerged) } label: {
                        Label("Auto-Merge", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .help("Left and Right change different parts of the same lines: keep both edits")
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(Theme.conflict.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.conflict.opacity(0.4)))
        .currentMergeStop(isCurrent, shape: MergeCardShape(cornerRadius: 10, isFirst: true, isLast: true))
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    /// One column of a conflict card.
    private func conflictColumn(title: String, part: MergeSearchPart, lines: [String], color: Color,
                                find: [Int: LineFindHighlights], firstNumber: Int?,
                                differences: [Int: [Range<Int>]], differenceColor: Color,
                                column: String = "conflict",
                                choose: @escaping () -> Void) -> some View {
        let shortcut = switch part {
        case .left: 1
        case .right: 2
        default: 5
        }
        let isNumbered = firstNumber != nil
        // A card draws all its lines at once, so a huge one goes without colors.
        let drawnLines = hunk.leftLines.count + hunk.rightLines.count + (showBase ? hunk.baseLines.count : 0)
        let colored = drawnLines <= Self.maxColoredCardLines
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 10.5, weight: .bold)).foregroundStyle(color)
                Spacer()
                Button("Use \(title)") { choose() }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help("Use \(title)’s lines (⌃⌘\(shortcut) when selected)")
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    lineText(line, color: .primary, find: find[index], number: firstNumber.map { $0 + index },
                             numbered: isNumbered,
                             differences: differences[index] ?? [], differenceColor: differenceColor,
                             tokens: colored ? tokens(part, index) : [],
                             column: column)
                        .id(MergeLineID(hunk: hunk.id, part: part, line: index))
                }
                if lines.isEmpty {
                    lineText("(empty)", color: .secondary, number: nil, numbered: isNumbered, column: column)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(MergeResolution.choices, id: \.self) { source in
                Button(source.choiceTitle) { choose(source) }
            }
            if hunk.autoMerged != nil {
                Divider()
                Button(MergeResolution.autoMerged.choiceTitle) { choose(.autoMerged) }
            }
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// One line of a hunk. `number` is its Result line number; `numbered` reserves the gutter for
    /// a line without one, so it stays aligned with numbered lines.
    /// `palette` replaces the theme's code colors, faded so unchanged lines stay behind the changes.
    /// `column` groups lines for sideways scrolling with Wrap Lines off (`codeLineLayout`): the
    /// narrower conflict columns overflow sooner than the full-width lines.
    private func lineText(_ text: String, color: Color, find: LineFindHighlights? = nil,
                          number: Int?, numbered: Bool? = nil,
                          differences: [Range<Int>] = [], differenceColor: Color = .clear,
                          tokens: [SyntaxToken] = [], palette: SyntaxPalette? = nil,
                          column: String = "merge") -> some View {
        let wraps = Theme.wrapLines
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if numbered ?? (number != nil) {
                Text(number.map(String.init) ?? "")
                    .font(Theme.gutterFont)
                    .foregroundStyle(.secondary.opacity(0.7))
                    .frame(width: gutterWidth, alignment: .trailing)
                    // Read once per line would drown the text; VoiceOver users have Go to Line.
                    .accessibilityHidden(true)
            }
            // Only lines with code colors, matches, or changed characters pay for an attributed string.
            Group {
                if !text.isEmpty, find != nil || !differences.isEmpty || !tokens.isEmpty {
                    Text(highlightedLine(text, ranges: differences, color: differenceColor,
                                         tokens: tokens, palette: palette ?? Theme.syntax,
                                         find: find ?? LineFindHighlights(), invisibles: false))
                } else {
                    // Tabs drawn at the Tab Width setting, like the text diff.
                    Text(verbatim: text.isEmpty ? " " : DisplayLine(text, tabWidth: Theme.tabWidth,
                                                                    showInvisibles: false).text)
                }
            }
            .font(Theme.codeFont)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: !wraps, vertical: true)
            .codeLineLayout(wraps: wraps, column: column)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A merge card's outline, or one row's slice of it when a long card is split into rows: rounded
/// only at the card's real top and bottom, and with no border line where two rows meet.
private struct MergeCardShape {
    let cornerRadius: CGFloat
    let isFirst: Bool
    let isLast: Bool

    var fill: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: isFirst ? cornerRadius : 0,
                               bottomLeadingRadius: isLast ? cornerRadius : 0,
                               bottomTrailingRadius: isLast ? cornerRadius : 0,
                               topTrailingRadius: isFirst ? cornerRadius : 0)
    }

    /// The border, stretched past an open edge and clipped there, so only the sides show.
    func border(_ color: Color, lineWidth: CGFloat = 1) -> some View {
        fill.strokeBorder(color, lineWidth: lineWidth)
            .padding(.top, isFirst ? 0 : -(lineWidth + 1))
            .padding(.bottom, isLast ? 0 : -(lineWidth + 1))
            .clipped()
    }
}

private extension View {
    /// Marks the region Next/Previous Change moved to, with the same brand tint the text diff
    /// uses for its current change.
    func currentMergeStop(_ isCurrent: Bool, shape: MergeCardShape) -> some View {
        overlay {
            if isCurrent {
                ZStack {
                    shape.fill.fill(Theme.brand.opacity(0.12))
                    shape.border(Theme.brand.opacity(0.6), lineWidth: 1.5)
                }
                .allowsHitTesting(false)
            }
        }
    }
}
