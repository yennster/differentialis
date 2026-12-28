import SwiftUI
import AppKit

struct FolderComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource

    @State private var list = FolderList()
    @State private var selection: FolderEntry.ID?
    /// The folder highlighted in the tree instead of the open file, which stays open.
    @State private var folderSelection: FolderTree.Folder.ID?
    @FocusState private var isListFocused: Bool
    @AppStorage(FolderList.Layout.key) private var layout = FolderList.Layout.flat
    @State private var scanning = true
    /// A Refresh (⌘R) is rescanning with the current list still on screen.
    @State private var refreshing = false
    /// Counts refreshes, so each also reloads the open file in place.
    @State private var refreshRevision = 0
    /// ⌘R from the open file's diff asks here, through the `changesetRefresh` environment.
    @State private var refreshRequests = RefreshRequests()
    @State private var scanIssues: [String] = []
    @State private var scanRequest: UUID?
    @State private var ignored: [String] = []
    @State private var scannedOptions: FolderScanOptions?
    @State private var scanTask: Task<ScanOutcome, Never>?
    @AppStorage(FolderScanOptions.ignorePatternsKey)
    private var ignorePatternsText = FolderScanOptions.defaultIgnorePatternsText
    @AppStorage(FolderScanOptions.honorGitignoreKey)
    private var honorGitignore = FolderScanOptions.defaultHonorGitignore
    @AppStorage("folderSortKey") private var sortKey = FolderSortKey.path
    @AppStorage("folderSortAscending") private var sortAscending = true
    @State private var showIssues = false
    @Environment(AppModel.self) private var model
    @State private var reviews = ReviewList()
    @State private var reveal: RevealRequest<FolderEntry.ID>?
    /// The rows that can be marked as reviewed, from the last scan.
    @State private var reviewItems: [FolderEntry.ID: ReviewItem] = [:]
    @AppStorage(AutoRefresh.key) private var autoRefresh = AutoRefresh.defaultEnabled

    private struct ScanOutcome: Sendable {
        var result: FolderScanResult
        var sorted: [FolderEntry]
        var reviewItems: [FolderEntry.ID: ReviewItem]
        var reviewSnapshot: ReviewSnapshot
    }

    private var aRoot: URL? { if case .file(let url) = a { return url }; return nil }
    private var bRoot: URL? { if case .file(let url) = b { return url }; return nil }

    private var scanOptions: FolderScanOptions {
        FolderScanOptions(patternsText: ignorePatternsText, honorGitignore: honorGitignore)
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: a, b: b) { toolbar }
            Divider().opacity(0.4)
            if scanning {
                ProgressView("Scanning folders…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else if list.entries.isEmpty, let issue = scanIssues.first {
                ContentUnavailableView("Couldn’t scan folders", systemImage: "folder.badge.questionmark",
                                       description: Text(issue))
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else {
                HSplitView {
                    fileList
                        .frame(minWidth: 250, idealWidth: 300, maxWidth: 400)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)   // The list opens narrow, so the diff gets the room.
                }
            }
        }
        // Editing the ignore settings rescans an open comparison.
        .task(id: "\(aRoot?.path ?? a.displayName)|\(bRoot?.path ?? b.displayName)|\(scanOptions.ignorePatterns)|\(honorGitignore)") {
            if let scannedOptions, scannedOptions != scanOptions {
                // Settings edits arrive per keystroke; rescan once typing pauses.
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
            }
            await scan()
        }
        .focusedSceneValue(\.reviewCommands, reviewCommands)
        .onChange(of: selection) { _, _ in recheckShownEntry() }
        .onChange(of: refreshRequests.count) { _, _ in refresh() }
        // Files added, removed, or saved under either folder rescan in place. The open file's own
        // diff watches that file itself.
        .task(id: "\(aRoot?.path ?? "")|\(bRoot?.path ?? "")|\(scanOptions.ignorePatterns)|\(honorGitignore)|\(autoRefresh)") {
            await watchFolders()
        }
        .onChange(of: list.filter) { _, _ in keepSelectionVisible() }
        .onChange(of: layout, initial: true) { _, layout in
            list.layout = layout
            dropHiddenFolderSelection()
            guard let id = shownEntry?.id else { return }
            // After the list has its new rows.
            Task { reveal = RevealRequest(id) }
        }
        .task(id: "\(sortKey.rawValue)|\(sortAscending)") { await resort() }
    }

    @ViewBuilder
    private var toolbar: some View {
        if scanning || refreshing {
            StatChip(text: "Scanning…", color: .secondary, systemImage: "arrow.triangle.2.circlepath")
        } else {
            let s = list.stats
            let reviewed = reviewedCount
            HStack(spacing: 6) {
                if reviewed > 0 {
                    StatChip(text: "\(reviewed) of \(reviewItems.count) reviewed", color: Theme.brand,
                             systemImage: "checkmark.circle")
                }
                if s.added > 0 { StatChip(text: "+\(s.added)", color: Theme.added) }
                if s.removed > 0 { StatChip(text: "−\(s.removed)", color: Theme.removed) }
                if s.modified > 0 { StatChip(text: "~\(s.modified)", color: Theme.modified) }
                if s.added == 0 && s.removed == 0 && s.modified == 0 && scanIssues.isEmpty {
                    StatChip(text: "Identical", color: Theme.added)
                }
                if !scanIssues.isEmpty {
                    Button { showIssues.toggle() } label: {
                        StatChip(text: "\(scanIssues.count) issue\(scanIssues.count == 1 ? "" : "s")",
                                 color: Theme.conflict, systemImage: "exclamationmark.triangle.fill")
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Show what couldn’t be scanned")
                    .accessibilityLabel("Show \(scanIssues.count) scan issue\(scanIssues.count == 1 ? "" : "s")")
                    .popover(isPresented: $showIssues, arrowEdge: .bottom) {
                        FolderScanIssuesView(issues: scanIssues)
                    }
                }
            }
        }
        GlassSegmentedControl(
            selection: $list.filter.changesOnly,
            options: [.init(value: true, title: "Changes"), .init(value: false, title: "All")],
            compact: true)
        .fixedSize()
    }

    private var fileList: some View {
        Group {
            if let placeholder = list.placeholder {
                placeholderView(placeholder)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(list.rows, selection: rowSelection) { row in
                    Group {
                        switch row.content {
                        case .folder(let folder, let isCollapsed):
                            FolderTreeRow(folder: folder, isCollapsed: isCollapsed) {
                                folderSelection = folder.id
                                isListFocused = true   // For the arrow keys: a button takes no focus.
                                list.setCollapsed(!isCollapsed, folder)
                            }
                        case .file(let entry):
                            let review = self.review(for: entry)
                            HStack(spacing: 8) {
                                rowContent(entry).dimmed(whenReviewed: review)
                                if let review { ReviewToggle(review: review) }
                            }
                            .padding(.leading, layout == .tree ? FolderTreeRow.disclosureWidth : 0)
                            .contextMenu { fileMenu(for: entry) }
                        }
                    }
                    .padding(.leading, FolderTreeRow.indent(row.depth))
                    .listRowSeparator(layout == .tree ? .hidden : .automatic)
                    .tag(row.id)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .focused($isListFocused)
                .onKeyPress(.leftArrow) { step { $0.stepOut(from: $1) } }
                .onKeyPress(.rightArrow) { step { $0.stepIn(from: $1) } }
                .scrolls(to: reveal)
            }
        }
        .floatingTopBar { layoutBar }
        .floatingBottomBar {
            VStack(spacing: 6) {
                if !ignored.isEmpty { ignoredFooter }
                folderFilterBar
            }
        }
    }

    private var layoutBar: some View {
        HStack(spacing: 4) {
            GlassSegmentedControl(
                selection: $layout,
                options: [.init(value: .tree, title: "Tree", systemImage: "list.bullet.indent"),
                          .init(value: .flat, title: "Flat", systemImage: "list.bullet")],
                compact: true)
            .fixedSize()
            .environment(\.showsSegmentTitles, false)
            Spacer()
            if layout == .tree {
                treeButton("Expand All", systemImage: "arrow.up.and.line.horizontal.and.arrow.down",
                           isEnabled: list.canExpand) {
                    list.expandAll()
                }
                treeButton("Collapse All", systemImage: "arrow.down.and.line.horizontal.and.arrow.up",
                           isEnabled: list.canCollapse) {
                    list.collapseAll()
                }
            }
        }
    }

    private func treeButton(_ title: String, systemImage: String, isEnabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            action()
            dropHiddenFolderSelection()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!isEnabled)
        .help(title)
        .accessibilityLabel(title)
    }

    /// The highlighted row: a folder in the tree, or the open file.
    private var rowSelection: Binding<FolderTree.Row.ID?> {
        Binding {
            folderSelection ?? selection
        } set: { id in
            // Collapsing a folder can take the highlighted row away; its file stays open.
            if id == nil, let current = folderSelection ?? selection,
               !list.rows.contains(where: { $0.id == current }) { return }
            select(id)
        }
    }

    private func select(_ id: FolderTree.Row.ID?) {
        if let id, FolderTree.isFolder(id) {
            folderSelection = id
        } else {
            folderSelection = nil
            selection = id
        }
    }

    /// Opens a file from outside the list, with the folders above it, and scrolls to it.
    private func open(_ id: FolderEntry.ID) {
        select(id)
        list.reveal(id)
        reveal = RevealRequest(id)
    }

    private func step(_ move: (inout FolderList, FolderTree.Row.ID) -> FolderTree.Row.ID?) -> KeyPress.Result {
        guard layout == .tree, let current = folderSelection ?? selection,
              let next = move(&list, current) else { return .ignored }
        select(next)
        reveal = RevealRequest(next)
        return .handled
    }

    private func dropHiddenFolderSelection() {
        guard let folderSelection, !list.rows.contains(where: { $0.id == folderSelection }) else { return }
        self.folderSelection = nil
    }

    private func rowContent(_ entry: FolderEntry) -> some View {
        HStack(spacing: 8) {
            // Unknown rows always carry a note, but keep their own "?" badge so they
            // read differently from files that couldn't be compared.
            Text(entry.error == nil || entry.status == .unknown ? entry.status.letter : "!")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 18, height: 18)
                .background(entry.error == nil ? color(entry.status) : Theme.conflict,
                            in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if layout == .flat || entry.opensLinkPath {
                        Image(systemName: entry.opensLinkPath ? "link" : entry.isImage ? "photo" : "doc.text")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .help(entry.opensLinkPath ? "Symbolic link" : "")
                    }
                    Text(entry.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                }
                if layout == .flat, !entry.directory.isEmpty {
                    Text(entry.directory).font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let error = entry.error {
                    Text(error).font(.system(size: 9.5)).foregroundStyle(Theme.conflict).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let detail = sortDetail(for: entry) {
                Text(detail)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Shows the value being sorted on, so the order is explainable at a glance.
    private func sortDetail(for entry: FolderEntry) -> String? {
        switch sortKey {
        case .size:
            return entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        case .modified:
            return entry.modified?.formatted(date: .numeric, time: .shortened)
        case .path, .name, .status, .tests:
            return nil
        }
    }

    private var ignoredFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.slash").font(.system(size: 10.5))
            Text("\(ignored.count) item\(ignored.count == 1 ? "" : "s") ignored")
                .font(.system(size: 11))
            Spacer()
            EditInSettingsButton(title: "Edit…", tab: .folders)
                .font(.system(size: 11))
                .buttonStyle(.borderless)
                .help("Change ignore patterns in Settings ▸ Folders")
        }
        .foregroundStyle(.secondary)
        .floatingBarStyle()
        .help(ignoredSummary)
    }

    private var ignoredSummary: String {
        let shown = ignored.prefix(12).joined(separator: "\n")
        let more = ignored.count > 12 ? "\n…and \(ignored.count - 12) more" : ""
        let gitignore = scannedOptions?.honorGitignore == true ? " or .gitignore" : ""
        return "Left out by ignore patterns\(gitignore):\n\(shown)\(more)"
    }

    @ViewBuilder
    private func placeholderView(_ placeholder: FolderListPlaceholder) -> some View {
        switch placeholder {
        case .identical(let fileCount):
            ContentUnavailableView {
                Label("Folders Are Identical", systemImage: "checkmark.circle")
            } description: {
                Text(fileCount == 1 ? "The one file matches on both sides."
                                    : "All \(fileCount) files match on both sides.")
            } actions: {
                Button("Show All Files") { list.filter.changesOnly = false }
            }
        case .noDifferencesFound(let issueCount):
            ContentUnavailableView {
                Label("No Differences Found", systemImage: "exclamationmark.triangle")
            } description: {
                Text("\(issueCount) item\(issueCount == 1 ? "" : "s") couldn’t be read, so the folders may still differ.")
            } actions: {
                // The popover hangs off the toolbar's issue chip, which "Scanning…" replaces.
                Button("Show Issues") { showIssues = true }
                    .disabled(refreshing)
                if !list.entries.isEmpty {
                    Button("Show All Files") { list.filter.changesOnly = false }
                }
            }
        case .empty:
            ContentUnavailableView("Both Folders Are Empty", systemImage: "folder",
                                   description: Text(ignored.isEmpty ? "There are no files to compare."
                                                     : "There are no files to compare besides the ignored items below."))
        case .hiddenByChangesMode(let matchCount):
            ContentUnavailableView {
                Label("No Changed Files Match", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(matchCount == 1 ? "1 unchanged file matches. Switch to All to see it."
                                     : "\(matchCount) unchanged files match. Switch to All to see them.")
            } actions: {
                Button("Show All Files") { list.filter.changesOnly = false }
            }
        case .noMatches:
            if list.filter.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView {
                    Label("No Matching Files", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No files match the status filter.")
                } actions: {
                    Button("Clear Filters") { list.filter.clear() }
                }
            } else {
                ContentUnavailableView.search(text: list.filter.query)
            }
        }
    }

    private var folderFilterBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(.secondary)
            TextField("Filter files", text: $list.filter.query).textFieldStyle(.plain).font(.system(size: 12))
            Menu {
                Button("All Statuses") { list.filter.select(nil) }
                Divider()
                ForEach(FolderStatus.allCases, id: \.self) { status in
                    Button {
                        list.filter.select(status)
                    } label: {
                        Label(status.label, systemImage: list.filter.status == status ? "checkmark" : "circle.fill")
                    }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(list.filter.status.map(color) ?? Color.gray)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Filter by status")
            Menu {
                ForEach(FolderSortKey.allCases) { key in
                    Button {
                        if sortKey != key {
                            sortKey = key
                            sortAscending = key.defaultAscending
                        }
                    } label: {
                        if sortKey == key { Label(key.label, systemImage: "checkmark") } else { Text(key.label) }
                    }
                }
                Divider()
                Button {
                    sortAscending = true
                } label: {
                    if sortAscending { Label("Ascending", systemImage: "checkmark") } else { Text("Ascending") }
                }
                Button {
                    sortAscending = false
                } label: {
                    if !sortAscending { Label("Descending", systemImage: "checkmark") } else { Text("Descending") }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .foregroundStyle(sortKey == .path && sortAscending ? Color.gray : Theme.brand)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Sort by \(sortKey.label.lowercased())")
            if list.filter.isActive {
                Button {
                    list.filter.clear()
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Clear filters")
            }
            Text(list.filter.isActive ? "\(list.visible.count)/\(list.modeEntryCount)" : "\(list.modeEntryCount)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
        }
        .floatingBarStyle()
    }

    private var reviewReader: FolderReviewReader? {
        guard let aRoot, let bRoot else { return nil }
        return FolderReviewReader(aRoot: aRoot, bRoot: bRoot)
    }

    private func isReviewed(_ id: FolderEntry.ID, scope: String) -> Bool {
        guard !model.reviewed.changes.isEmpty, let item = reviewItems[id] else { return false }
        return reviews.isReviewed(item, scope: scope, marks: model.reviewed)
    }

    private var reviewedCount: Int {
        guard !model.reviewed.changes.isEmpty, let scope = reviewReader?.reviewScope else { return 0 }
        return reviewItems.keys.filter { isReviewed($0, scope: scope) }.count
    }

    private func review(for entry: FolderEntry) -> RowReview? {
        guard let reader = reviewReader, let item = reviewItems[entry.id] else { return nil }
        let reviewed = isReviewed(entry.id, scope: reader.reviewScope)
        return RowReview(isReviewed: reviewed) {
            Task {
                let outcome = await reviews.setReviewed(!reviewed, item, reader: reader, marks: model.reviewed)
                // Show its new content first.
                if outcome == .changedOnDisk { refreshRequests.request() }
                if let message = outcome.message(for: item.path) { model.errorMessage = message }
            }
        }
    }

    /// The entry just opened is read as it is on disk now, whatever the scan found.
    private func recheckShownEntry() {
        guard let reader = reviewReader, let item = shownEntry.flatMap({ reviewItems[$0.id] }) else { return }
        Task { await reviews.recheck([item], reader: reader, marks: model.reviewed) }
    }

    private var reviewCommands: ReviewCommandActions {
        guard !scanning, let scope = reviewReader?.reviewScope else { return ReviewCommandActions() }
        // Rows with nothing to review (identical files, in All) are never the next one.
        let next = ReviewOrder.nextUnreviewed(after: shownEntry?.id, in: list.visible.map(\.id)) { id in
            reviewItems[id] == nil || isReviewed(id, scope: scope)
        }
        return ReviewCommandActions(current: shownEntry.flatMap { review(for: $0) },
                                    selectNextUnreviewed: next.map { id in
                                        { open(id) }
                                    })
    }

    /// The entry whose comparison is on screen.
    private var shownEntry: FolderEntry? {
        list.visible.first { $0.id == selection } ?? list.visible.first
    }

    @ViewBuilder
    private func fileMenu(for entry: FolderEntry) -> some View {
        if let review = self.review(for: entry) {
            Button(review.menuTitle) { review.toggle() }
            Divider()
        }
        // Resolve the absolute path against whichever side actually contains the file.
        let root = entry.bURL == nil && entry.aURL != nil ? aRoot : (bRoot ?? aRoot)
        Button("Copy Name") { copyToPasteboard(entry.name) }
        Button("Copy Path") { copyToPasteboard(entry.relativePath) }
        if let root {
            Button("Copy Full Path") {
                copyToPasteboard(root.appendingPathComponent(entry.relativePath).path)
            }
        }
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    /// ⌘R while no file is open. An open file publishes its own commands, which these would replace if
    /// they were set on a view around it.
    private var refreshCommands: DiffCommandActions {
        DiffCommandActions(refresh: { refreshRequests.request() })
    }

    // ZStack-wrapped so the HSplitView pane keeps one stable view identity while its
    // contents change — otherwise every selection replaces the pane's NSView and resets
    // the divider the user dragged (same fix as RepositoryView's detail panes).
    private var detail: some View {
        ZStack {
            if let entry = shownEntry,
               let comparison = comparison(for: entry) {
                ComparisonDetailView(comparison: comparison)
                    .id(entry.id)
                    .environment(\.changesetRefresh, ChangesetRefreshAction(folder: refreshRequests))
                    .environment(\.changesetRevision, refreshRevision)
            } else if let placeholder = list.placeholder {
                if placeholder.isFilterResult {
                    ContentUnavailableView("No File Selected", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("No files match the current filters."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusedSceneValue(\.diffCommands, refreshCommands)
                } else {
                    ContentUnavailableView("Nothing to Compare", systemImage: "equal.circle",
                                           description: Text("There are no differences to show."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusedSceneValue(\.diffCommands, refreshCommands)
                }
            } else {
                ContentUnavailableView("Select a file", systemImage: "sidebar.left",
                                       description: Text("Choose a file to see its differences."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            }
        }
    }

    private func comparison(for entry: FolderEntry) -> Comparison? {
        guard let aRoot, let bRoot else { return nil }
        return entry.comparison(aRoot: aRoot, bRoot: bRoot)
    }

    private func color(_ status: FolderStatus) -> Color {
        switch status {
        case .added: return Theme.added
        case .removed: return Theme.removed
        case .modified: return Theme.modified
        case .unknown: return Theme.conflict
        case .identical: return .secondary
        }
    }

    /// Rescans in place while either folder's contents change on disk, skipping changes the scan
    /// would leave out (`.git`, ignore patterns, what the last scan ignored). One rescan at a time:
    /// events during a scan merge into the next one.
    private func watchFolders() async {
        guard autoRefresh, let aRoot, let bRoot else { return }
        let honorGitignore = honorGitignore
        // What git ignores on each side (one git run per side, off the main actor), so build
        // output the scan leaves out doesn't rescan, but the same path on the side that doesn't
        // ignore it still does.
        let roots = await offMain {
            [aRoot, bRoot].map { root in
                FolderWatch.Root(path: FilePaths.canonical(root.path, followingFinalLink: true),
                                 gitIgnored: honorGitignore ? (try? GitIgnoredPaths.load(root: root)) : nil)
            }
        }
        var seen = Set<String>()
        let unique = roots.filter { seen.insert(FilePaths.key($0.path)).inserted }
        let rules = FolderIgnoreRules(patterns: scanOptions.ignorePatterns)
        guard !Task.isCancelled else { return }
        for await batch in DirectoryWatcher.batches(watching: unique.map(\.path), quiet: .milliseconds(500)) {
            guard !Task.isCancelled else { return }
            // What the last scan left out, .gitignored build output included.
            let ignoredPaths = Set(ignored.map(FilePaths.key))
            // A big batch (an npm install) is a lot of matching: keep it off the main actor.
            let relevant = await offMain {
                FolderWatch.isRelevant(batch, roots: unique, ignoring: rules, ignoredPaths: ignoredPaths)
            }
            guard relevant, !Task.isCancelled else { continue }
            await scan(inPlace: true)
        }
    }

    /// ⌘R, here or in the open file: rescans with the list, the open file, and the divider kept in
    /// place, and reloads the open file too (Refresh Automatically may be off), without waiting for
    /// the scan, which can take a while in a large folder.
    private func refresh() {
        if !scanning {
            refreshing = true
            refreshRevision += 1
            showIssues = false
        }
        Task { await scan(inPlace: true) }
    }

    /// `inPlace` (a refresh, files changed on disk) keeps the current list on screen while the new
    /// scan runs.
    private func scan(inPlace: Bool = false) async {
        let request = UUID()
        scanRequest = request
        scannedOptions = scanOptions
        if !(inPlace && !scanning) {
            scanning = true
            refreshing = false
            showIssues = false
            list.replace(entries: [], issueCount: 0)
            scanIssues = []
            ignored = []
        }
        guard let aRoot, let bRoot else {
            guard request == scanRequest else { return }
            selection = nil
            scanning = false
            refreshing = false
            return
        }
        let options = scanOptions
        let key = sortKey, ascending = sortAscending
        // Only one scan runs at a time: a refresh or a settings edit stops the walk in progress.
        scanTask?.cancel()
        let reader = FolderReviewReader(aRoot: aRoot, bRoot: bRoot)
        let marked = model.reviewed.markedPaths(in: reader.reviewScope)
        let previousReviews = reviews.snapshot
        let task = Task.detached {
            let result = FolderScanner.scanDetailed(a: aRoot, b: bRoot, options: options)
            var items: [FolderEntry.ID: ReviewItem] = [:]
            for entry in result.entries where !Task.isCancelled { items[entry.id] = entry.reviewItem }
            return ScanOutcome(
                result: result,
                sorted: FolderEntry.sorted(result.entries, by: key, ascending: ascending),
                reviewItems: items,
                reviewSnapshot: ReviewSnapshot.take(Array(items.values), reader: reader, marked: marked,
                                                    reusing: previousReviews))
        }
        scanTask = task
        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        // A newer refresh of the same folders is just as authoritative as navigating to a new pair.
        // The task key alone cannot distinguish those overlapping, same-key requests.
        guard !Task.isCancelled, !task.isCancelled, request == scanRequest else {
            // A disk-change rescan that took over a refresh was itself cancelled (Refresh
            // Automatically turned off): nothing else would end the refresh.
            if request == scanRequest { refreshing = false }
            return
        }
        scanTask = nil
        let result = outcome.result
        reviewItems = outcome.reviewItems
        reviews.adopt(outcome.reviewSnapshot)
        list.replace(entries: key == sortKey && ascending == sortAscending ? outcome.sorted : result.entries,
                     issueCount: result.issues.count,
                     sortedBy: key == sortKey && ascending == sortAscending ? key : .path,
                     ascending: key == sortKey && ascending == sortAscending ? ascending : true)
        scanIssues = result.issues
        ignored = result.ignored
        if selection == nil || !list.entries.contains(where: { $0.id == selection }) {
            selection = (list.visible.first { $0.status.isChange } ?? list.entries.first { $0.status.isChange })?.id
        }
        keepSelectionVisible()
        scanning = false
        // Even if a disk-change rescan took over the refresh, this is the scan that finished it.
        refreshing = false
        // The sort changed while scanning; the resort it triggered skipped the empty list.
        if key != sortKey || ascending != sortAscending { Task { await resort() } }
    }

    /// Re-sorts off the main actor: sorting tens of thousands of entries takes a noticeable moment.
    private func resort() async {
        guard !scanning, list.entries.count > 1 else { return }
        let request = scanRequest
        let current = list.entries, key = sortKey, ascending = sortAscending
        let sorted = await Task.detached { FolderEntry.sorted(current, by: key, ascending: ascending) }.value
        guard !Task.isCancelled, request == scanRequest, !scanning,
              key == sortKey, ascending == sortAscending else { return }
        list.replace(entries: sorted, issueCount: list.issueCount, sortedBy: key, ascending: ascending)
        keepSelectionVisible()
    }

    private func keepSelectionVisible() {
        dropHiddenFolderSelection()
        guard !list.visible.contains(where: { $0.id == selection }) else { return }
        selection = list.visible.first?.id
    }
}

/// Lists every enumeration and read error from a folder scan, selectable and copyable.
struct FolderScanIssuesView: View {
    let issues: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(issues.count) item\(issues.count == 1 ? "" : "s") couldn’t be scanned")
                    .font(.headline)
                Spacer()
                Button("Copy All") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(issues.joined(separator: "\n"), forType: .string)
                }
            }
            Text("These files or folders were skipped or couldn’t be compared.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(issues.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 280)
        }
        .padding(14)
        .frame(width: 480)
    }
}
