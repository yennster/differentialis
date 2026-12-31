import SwiftUI
import AppKit

struct RepositoryView: View {
    let repo: GitRepository
    @Environment(AppModel.self) private var model

    enum Mode: Hashable { case commits, files }

    @State private var mode: Mode = .commits
    @State private var commits: [GitCommit] = []
    @State private var selectedCommit: GitCommit.ID?
    @State private var changeset: ResolvedChangeset?
    @State private var selectedChangesetFile: GitChangedFile.ID?
    @State private var loading = true
    @State private var changesetLoading = false
    @State private var historyError: String?
    @State private var changesetError: String?
    @State private var historyLoadToken: UUID?
    @State private var changesetLoadToken: UUID?
    /// The selected commit's message body (`%b`), read when the commit is selected, not with the
    /// history; tagged with its commit so a body never shows under another commit's header.
    @State private var messageBody: (commit: GitCommit.ID, text: String)?
    @State private var messageExpanded = false
    /// The ref whose history is listed: `HEAD`, or a full ref name from `model.repoRefs`.
    @State private var historyRef = "HEAD"
    /// The commit the loaded pages start from (`historyRef` resolved when the list loaded), so
    /// Load More keeps paging the same history even after new commits land on the branch.
    @State private var historyStart: String?
    @State private var hasMoreCommits = false
    @State private var loadingMoreCommits = false
    @State private var moreCommitsError: String?
    @State private var moreCommitsToken: UUID?
    /// Says why History went back to HEAD after the picked branch or tag disappeared.
    @State private var historyNotice: String?

    @State private var workingFiles: [GitChangedFile] = []
    @State private var workingScope = FilesScope.layer(.all)
    /// The scope `workingFiles` was loaded for. Until a switch's reload lands, rows keep the
    /// endpoints of the scope they came from.
    @State private var loadedWorkingScope = FilesScope.layer(.all)
    /// As of the last load of the Checkpoint list; nil when none is set.
    @State private var checkpoint: Checkpoint?
    @State private var settingCheckpoint = false
    /// Whether `workingFiles` are listed in sections by folder (see `ChangedFolder.usesSections`).
    @State private var showsSections = true
    @State private var selectedFile: GitChangedFile.ID?
    @State private var workingFilter = GitFileFilter()
    @State private var changesetFilter = GitFileFilter()
    @State private var workingError: String?
    @State private var workingLoadToken: UUID?
    @State private var workingLoading = true

    @AppStorage(GitFileSort.key) private var sort = GitFileSort.name
    @State private var workingReviews = ReviewList()
    /// A commit's files never change, so this one never needs a snapshot.
    @State private var commitReviews = ReviewList()

    @State private var reveal: RevealRequest<GitChangedFile.ID>?
    @State private var orderedWorking = LastResult<ListInput, WorkingList>()
    @State private var orderedChangeset = LastResult<ListInput, [GitChangedFile]>()

    private struct WorkingList {
        var folders: [ChangedFolder] = []
        /// In list order, top to bottom.
        var files: [GitChangedFile]
        var rows: [ChangedFileRow]
    }

    private struct ListInput: Equatable {
        var files: [GitChangedFile]
        var filter: GitFileFilter
        var sort: GitFileSort
    }

    @State private var showCustom = false
    @State private var leftCollapsed = false
    @State private var changesetFilesCollapsed = false
    /// The lists open at their minimum widths, which are larger where the diff can spare the room.
    @State private var hasRoomForLists = false
    /// ⌘R from a diff inside this view asks here, through the `changesetRefresh` environment.
    @State private var refreshRequests = RefreshRequests()
    /// Bumped after each refresh: the open diff folds it into its load key and reloads in place.
    @State private var revision = 0
    /// Refreshes still running; the toolbar button is off while any is.
    @State private var refreshesRunning = 0
    @AppStorage(AutoRefresh.key) private var autoRefresh = AutoRefresh.defaultEnabled

    // In two halves: the compiler can't type-check all these modifiers as one expression.
    var body: some View {
        content
            .task(id: repo.url.path) {
                await loadCommits()
                await loadWorkingFiles()
            }
            .onChange(of: selectedCommit) { _, _ in
                messageExpanded = false
                Task { await loadChangeset() }
            }
            .onChange(of: historyRef) { _, _ in Task { await loadCommits() } }
            .onChange(of: mode) { _, newMode in if newMode == .files { Task { await loadWorkingFiles() } } }
            // The file just opened is read as it is on disk now, whatever the list was loaded with.
            .onChange(of: selectedFile) { _, _ in workingReview.recheck(shownWorkingFile) }
            .onChange(of: workingScope) { _, _ in Task { await loadWorkingFiles() } }
            // Largest Change needs line counts, which working rows otherwise go without.
            .onChange(of: sort) { _, sort in
                guard sort == .largest, mode == .files else { return }
                Task {
                    await loadWorkingFiles(inPlace: true)
                    revision &+= 1   // The open diff shows what the list was just loaded with.
                }
            }
            .onChange(of: workingFilter) { _, _ in keepWorkingSelectionVisible() }
            .onChange(of: changesetFilter) { _, _ in keepChangesetSelectionVisible() }
    }

    private var content: some View {
        Group {
            switch mode {
            case .commits: commitsLayout
            case .files: filesLayout
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { hasRoomForLists = $0 }
        .toolbar { toolbarContent }
        .focusedSceneValue(\.reviewCommands, reviewCommands)
        // ⌘R refreshes history and working files, as the toolbar button does: a diff inside routes
        // its Refresh here, and the detail panes without a diff publish `refreshCommands`. Not
        // published from here: an ancestor's value would win over the diff's whenever focus sits
        // in a list, turning off the diff's own commands.
        .environment(\.changesetRefresh, ChangesetRefreshAction(repository: refreshRequests))
        .environment(\.changesetRevision, revision)
        // This view watches the whole repository (`watchRepository`); the diffs inside don't also
        // watch their own files.
        .environment(\.filesWatchedByAncestor, true)
        .task(id: "\(repo.url.path)|\(autoRefresh)") { await watchRepository() }
        // Overlapping refreshes are fine: each loader's token drops all but the newest result.
        .onChange(of: refreshRequests.count) { _, _ in Task { await refresh() } }
        .onChange(of: model.trustRevision) { _, _ in Task { await refresh() } }
    }

    // MARK: - Layout
    //
    // Commits mode is a single three-pane split — commit list · changed files · diff — rather than
    // a commit-list HSplitView wrapping the changeset's own HSplitView. Collapsing that two-level
    // nesting into one NSSplitView keeps the layout's width distribution predictable (nested
    // NSSplitViews fight over width and resize nondeterministically). The window-left sidebar is
    // kept clip-free separately, by RootView's fixed-width sidebar pane.

    @ViewBuilder
    private var commitsLayout: some View {
        HSplitView {
            listColumn { commitListContent }
            if changesetFilesCollapsed {
                CollapsedRail(title: "Files") { withAnimation(.panel) { changesetFilesCollapsed = false } }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            } else {
                changesetFilesColumn
                    .frame(minWidth: hasRoomForLists ? 250 : 210, idealWidth: 280, maxWidth: 360, maxHeight: .infinity)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            changesetDiffColumn
                // minHeight 0: a commit message keeps its full height, however narrow the split view
                // measures it, and would make the window's content far taller than the window.
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .layoutPriority(1)   // The lists open narrow, so the diff gets the room.
        }
    }

    @ViewBuilder
    private var filesLayout: some View {
        HSplitView {
            listColumn { filesListContent }
            workingFileDetail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
        }
    }

    // The leading list column (commits or working files), or a thin rail when collapsed.
    @ViewBuilder
    private func listColumn<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if leftCollapsed {
            CollapsedRail(title: leftCollapsedTitle) { withAnimation(.panel) { leftCollapsed = false } }
                .transition(.move(edge: .leading).combined(with: .opacity))
        } else {
            VStack(spacing: 0) {
                leftHeader
                Divider().opacity(0.4)
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // The Files scopes need more room than a commit list does.
            .frame(minWidth: mode == .files ? FilesScope.minimumListWidth : hasRoomForLists ? 300 : 240, idealWidth: 320, maxWidth: 460, maxHeight: .infinity)
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    private var leftCollapsedTitle: String {
        mode == .commits ? "History" : "Files"
    }

    private var leftHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                modeButton(.commits, icon: "clock.arrow.circlepath", help: "Commit history")
                modeButton(.files, icon: "list.bullet", help: "Changed files")
            }
            .padding(2)
            .background(Theme.wellDeep, in: Capsule())
            Text(leftCollapsedTitle)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.7))
            Spacer()
            Text(mode == .commits ? commitCountLabel : workingCountLabel)
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .lineLimit(1)
            Button { withAnimation(.panel) { leftCollapsed = true } } label: {
                Image(systemName: "sidebar.left")
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless).help("Hide list")
        }
        .padding(.horizontal, 12)
        // Fixed height shared with the Files pane header so the two rows align across panes.
        .frame(height: 42)
    }

    /// "300+ commits" while older history is still unloaded.
    private var commitCountLabel: String {
        hasMoreCommits ? "\(commits.count)+ commits" : "\(commits.count) commits"
    }

    private var workingCountLabel: String {
        ReviewCount.label(shown: filteredWorkingFiles.count,
                          reviewed: workingReview.reviewedCount(in: workingFiles), total: workingFiles.count)
    }

    private var workingReview: GitReview {
        GitReview(repo: repo, list: workingReviews, model: model) { refreshRequests.request() }
    }

    private var commitReview: GitReview {
        GitReview(repo: repo, list: commitReviews, model: model) { refreshRequests.request() }
    }

    private var reviewCommands: ReviewCommandActions {
        switch mode {
        case .commits:
            guard !changesetLoading else { return ReviewCommandActions() }
            return commitReview.commands(current: shownChangesetFile, shown: filteredChangesetFiles) {
                selectedChangesetFile = $0
                reveal = RevealRequest($0)
            }
        case .files:
            guard !workingLoading else { return ReviewCommandActions() }
            return workingReview.commands(current: shownWorkingFile, shown: filteredWorkingFiles) {
                selectedFile = $0
                reveal = RevealRequest($0)
            }
        }
    }

    private func modeButton(_ m: Mode, icon: String, help: String) -> some View {
        Button { mode = m } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(mode == m ? Theme.badgeForeground : Color.secondary)
                .frame(width: 32, height: 22)
                .background(mode == m ? Theme.brand : .clear, in: Capsule())
                // Without this the inactive button's .clear background isn't hit-tested, so only the
                // tiny icon is clickable and switching modes feels broken. Make the whole pill tappable.
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == m ? .isSelected : [])
        .help(help)
    }

    private var commitListContent: some View {
        VStack(spacing: 0) {
            historyRefMenu
                .padding(.horizontal, 12).padding(.vertical, 8)
            if let historyNotice {
                Text(historyNotice)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 6)
            }
            commitList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Which ref's history the list shows. HEAD follows checkouts; any other ref is listed with
    /// `git log <ref>` without checking it out. Grouped like the Custom Comparison ref picker.
    private var historyRefMenu: some View {
        let refs = model.repoRefs
        return Menu {
            historyRefButton(GitRef(name: "HEAD", fullName: "HEAD", kind: .head))
            historyRefSection("Local Branches", refs.filter { $0.kind == .branch })
            historyRefSection("Remote Branches", refs.filter { $0.kind == .remoteBranch })
            historyRefSection("Tags", refs.filter { $0.kind == .tag })
        } label: {
            HStack(spacing: 7) {
                Image(systemName: historyRefSymbol).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(historyRefName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(Theme.wellDeep, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Show the history of HEAD or another branch or tag")
        .accessibilityLabel("History of \(historyRefName)")
    }

    @ViewBuilder
    private func historyRefSection(_ title: String, _ refs: [GitRef]) -> some View {
        if !refs.isEmpty {
            Section(title) {
                ForEach(refs) { ref in historyRefButton(ref) }
            }
        }
    }

    private func historyRefButton(_ ref: GitRef) -> some View {
        Button {
            historyNotice = nil
            historyRef = ref.fullName
        } label: {
            if ref.fullName == historyRef {
                Label(ref.name, systemImage: "checkmark")
            } else {
                Label(ref.name, systemImage: ref.symbol)
            }
        }
    }

    private var historyRefName: String {
        if let ref = model.repoRefs.first(where: { $0.fullName == historyRef }) { return ref.name }
        // A ref that dropped out of `repoRefs` (deleted on refresh) still reads as its short name.
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where historyRef.hasPrefix(prefix) {
            return String(historyRef.dropFirst(prefix.count))
        }
        return historyRef
    }

    private var historyRefSymbol: String {
        model.repoRefs.first { $0.fullName == historyRef }?.symbol ?? "smallcircle.filled.circle"
    }

    @ViewBuilder
    private var commitList: some View {
        if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let historyError {
            ContentUnavailableView("Couldn’t load history", systemImage: "exclamationmark.triangle",
                                   description: Text(historyError))
        } else if commits.isEmpty {
            ContentUnavailableView("No commits yet", systemImage: "clock.badge.questionmark",
                                   description: Text("This repository does not have a first commit yet."))
        } else {
            List(selection: $selectedCommit) {
                ForEach(commits) { commit in
                    CommitRow(commit: commit)
                        .tag(commit.id)
                        .contextMenu { commitMenu(commit) }
                }
                if hasMoreCommits { loadMoreRow }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    /// The last row while older history remains. Scrolling it into view loads the next page; after
    /// a failure it waits for Try Again instead, so a broken repository doesn't retry in a loop.
    private var loadMoreRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if loadingMoreCommits {
                ProgressView().controlSize(.small)
                Text("Loading older commits…").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if let moreCommitsError {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                Text(moreCommitsError).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                Button("Try Again") { Task { await loadMoreCommits() } }
                    .controlSize(.small)
            } else {
                Button("Load More Commits") { Task { await loadMoreCommits() } }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .selectionDisabled()
        .onAppear {
            guard moreCommitsError == nil else { return }
            Task { await loadMoreCommits() }
        }
    }

    private var filesListContent: some View {
        VStack(spacing: 0) {
            GlassSegmentedControl(selection: $workingScope, options: FilesScope.segments, compact: true, fitsTitles: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .help(workingScopeHelp)
            if workingScope == .checkpoint, let checkpoint {
                CheckpointBar(checkpoint: checkpoint, remove: removeCheckpoint)
            }
            workingFilesList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var workingScopeHelp: String {
        switch workingScope {
        case .layer(.all): return "Staged, unstaged, and untracked changes; each row says which layer it shows"
        case .layer(.staged): return "Staged changes: HEAD → Index"
        case .layer(.unstaged): return "Unstaged changes: Index → Working Copy"
        case .checkpoint: return "Everything saved in the working copy since you set the checkpoint"
        }
    }

    @ViewBuilder
    private var workingFilesList: some View {
        if workingLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let workingError {
            ContentUnavailableView("Couldn’t load working changes", systemImage: "exclamationmark.triangle",
                                   description: Text(workingError))
        } else if workingFiles.isEmpty {
            switch loadedWorkingScope {
            case .layer(.all):
                ContentUnavailableView("No working changes", systemImage: "checkmark.circle",
                                       description: Text("Your working tree matches HEAD."))
            case .layer(.staged):
                ContentUnavailableView("Nothing staged", systemImage: "checkmark.circle",
                                       description: Text("The index matches HEAD."))
            case .layer(.unstaged):
                ContentUnavailableView("No unstaged changes", systemImage: "checkmark.circle",
                                       description: Text("The working tree matches the index."))
            case .checkpoint:
                CheckpointPlaceholder(hasCheckpoint: checkpoint != nil, isSetting: settingCheckpoint, set: setCheckpoint)
            }
        } else {
            Group {
                if filteredWorkingFiles.isEmpty {
                    ContentUnavailableView.search(text: workingFilter.query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let review = workingReview, sides = Self.workingEndpoints(loadedWorkingScope)
                    let showsLayer = loadedWorkingScope == .layer(.all)
                    let isByFolder = sort == .name
                    List(selection: $selectedFile) {
                        if isByFolder, showsSections {
                            ForEach(workingList.folders) { group in
                                Section(group.title) {
                                    ForEach(group.files) { file in
                                        GitFileListRow(file: file, repo: repo, review: review, sides: sides,
                                                       showsDirectory: false, showsLayer: showsLayer)
                                    }
                                }
                            }
                        } else {
                            ForEach(workingList.rows) { row in
                                // One view per row, whatever is in it (see AGENTS.md).
                                HStack(spacing: 0) {
                                    switch row {
                                    case .folder(let folder):
                                        ChangedFolderHeader(title: folder.title)
                                    case .file(let file):
                                        GitFileListRow(file: file, repo: repo, review: review, sides: sides,
                                                       showsDirectory: !isByFolder, showsLayer: showsLayer)
                                    }
                                }
                                .selectionDisabled(row.isFolder)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .scrolls(to: reveal)
                }
            }
            .floatingBottomBar {
                GitFileFilterBar(filter: $workingFilter, files: workingFiles,
                                 resultCount: filteredWorkingFiles.count)
            }
        }
    }

    /// In list order, top to bottom.
    private var filteredWorkingFiles: [GitChangedFile] { workingList.files }

    /// By folder for Name; the other orders cut across folders.
    private var workingList: WorkingList {
        orderedWorking(ListInput(files: workingFiles, filter: workingFilter, sort: sort)) { input in
            let shown = input.filter.apply(to: input.files)
            guard input.sort == .name else {
                let files = input.sort.apply(to: shown)
                return WorkingList(files: files, rows: files.map(ChangedFileRow.file))
            }
            let folders = ChangedFolder.grouping(shown)
            return WorkingList(folders: folders, files: folders.flatMap(\.files), rows: ChangedFileRow.rows(folders))
        }
    }

    // MARK: - Detail

    // The selected commit's changed files (middle pane in commits mode), with a header that can
    // collapse the pane to a rail to give the diff more room.
    private var changesetFilesColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Files")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.7))
                Spacer()
                Text(ReviewCount.label(shown: filteredChangesetFiles.count,
                                       reviewed: commitReview.reviewedCount(in: changeset?.files ?? []),
                                       total: changeset?.files.count ?? 0))
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Button { withAnimation(.panel) { changesetFilesCollapsed = true } } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless).help("Hide files")
            }
            .padding(.horizontal, 12)
            .frame(height: 42)  // matches leftHeader
            Divider().opacity(0.4)
            changesetFilesList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .floatingBottomBar {
                    if let files = changeset?.files, !files.isEmpty {
                        GitFileFilterBar(filter: $changesetFilter, files: files,
                                         resultCount: filteredChangesetFiles.count)
                    }
                }
        }
    }

    private var filteredChangesetFiles: [GitChangedFile] {
        orderedChangeset(ListInput(files: changeset?.files ?? [], filter: changesetFilter, sort: sort)) {
            $0.sort.apply(to: $0.filter.apply(to: $0.files))
        }
    }

    private var shownChangesetFile: GitChangedFile? {
        let files = filteredChangesetFiles
        return files.first { $0.id == selectedChangesetFile } ?? files.first
    }

    @ViewBuilder
    private var changesetFilesList: some View {
        if changesetLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let changesetError {
            ContentUnavailableView("Couldn’t load changes", systemImage: "exclamationmark.triangle",
                                   description: Text(changesetError))
        } else if let changeset, !filteredChangesetFiles.isEmpty {
            List(filteredChangesetFiles, selection: $selectedChangesetFile) { file in
                let review = commitReview.row(for: file)
                GitFileRow(file: file, review: review)
                    .tag(file.id)
                    .contextMenu {
                        GitFileMenu(repo: repo, file: file,
                                    history: repo.fileHistoryTarget(for: file, a: changeset.a, aLabel: changeset.aLabel,
                                                                    b: changeset.b, bLabel: changeset.bLabel),
                                    review: review) {
                            repo.makeComparison(file: file, a: changeset.a, aLabel: changeset.aLabel,
                                                b: changeset.b, bLabel: changeset.bLabel)
                        }
                    }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .scrolls(to: reveal)
        } else if let changeset, !changeset.files.isEmpty {
            ContentUnavailableView.search(text: changesetFilter.query)
        } else if loading {
            ProgressView()
        } else {
            Color.clear
        }
    }

    // The selected file's diff, under a header for the selected commit (trailing pane in commits mode).
    // ZStack-wrapped for the same reason as workingFileDetail: a stable pane identity keeps
    // the HSplitView divider where the user dragged it across commit and file selections.
    private var changesetDiffColumn: some View {
        ZStack {
            changesetDiffContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)   // Centers the placeholders.
        }
    }

    /// ⌘R for a detail pane with no diff in it (loading, an error, nothing selected).
    private var refreshCommands: DiffCommandActions {
        DiffCommandActions(refresh: { refreshRequests.request() })
    }

    @ViewBuilder
    private var changesetDiffContent: some View {
        if changesetLoading {
            ProgressView("Loading changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusedSceneValue(\.diffCommands, refreshCommands)
        } else if let changesetError {
            ContentUnavailableView("Couldn’t load this commit", systemImage: "exclamationmark.triangle",
                                   description: Text(changesetError))
                .focusedSceneValue(\.diffCommands, refreshCommands)
        } else if let commit = commits.first(where: { $0.id == selectedCommit }), let changeset {
            VStack(spacing: 0) {
                commitHeader(commit)
                Divider().opacity(0.4)
                if let file = shownChangesetFile {
                    ComparisonDetailView(comparison: repo.makeComparison(
                        file: file, a: changeset.a, aLabel: changeset.aLabel,
                        b: changeset.b, bLabel: changeset.bLabel))
                        .id(file.id)
                } else if changeset.files.isEmpty {
                    ContentUnavailableView("No files changed", systemImage: "doc",
                                           description: Text("This commit has no file changes."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusedSceneValue(\.diffCommands, refreshCommands)
                } else {
                    ContentUnavailableView.search(text: changesetFilter.query)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusedSceneValue(\.diffCommands, refreshCommands)
                }
            }
        } else if commits.isEmpty, !loading, historyError == nil {
            ContentUnavailableView("No commits yet", systemImage: "clock.badge.questionmark",
                                   description: Text("Switch to Files to review changes before the first commit."))
                .focusedSceneValue(\.diffCommands, refreshCommands)
        } else {
            ContentUnavailableView("Select a commit", systemImage: "point.3.filled.connected.trianglepath.dotted",
                                   description: Text("Choose a commit to review its changes, or open a Custom Comparison."))
                .focusedSceneValue(\.diffCommands, refreshCommands)
        }
    }

    // The detail panes are wrapped in a ZStack so the HSplitView child keeps one stable view
    // identity while its contents change. Handing the split view a bare if/else (or a view
    // keyed with .id) makes every selection change replace the pane's NSView, which resets
    // the user's divider position back to the ideal widths.
    private var workingFileDetail: some View {
        ZStack {
            if workingLoading {
                ProgressView("Loading working changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else if let workingError {
                ContentUnavailableView("Couldn’t load working changes", systemImage: "exclamationmark.triangle",
                                       description: Text(workingError))
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else if let file = filteredWorkingFiles.first(where: { $0.id == selectedFile }) ?? filteredWorkingFiles.first {
                VStack(spacing: 0) {
                    if let merge = repo.conflictMerge(for: file) {
                        conflictBanner(file: file, merge: merge)
                        Divider().opacity(0.4)
                    }
                    ComparisonDetailView(comparison: workingComparison(for: file))
                }
                .id(file.id)
            } else {
                ContentUnavailableView("Working copy", systemImage: "pencil.and.list.clipboard",
                                       description: Text("Select a changed file to see its diff."))
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            }
        }
    }

    /// The endpoints a working row compares when it doesn't carry its own: the scope's layer.
    /// (All Changes and Checkpoint rows and conflicts always carry theirs.)
    private func workingComparison(for file: GitChangedFile) -> Comparison {
        let sides = Self.workingEndpoints(loadedWorkingScope)
        return repo.makeComparison(file: file, a: sides.a, aLabel: sides.aLabel, b: sides.b, bLabel: sides.bLabel)
    }

    /// Above an unresolved conflict's Ours ↔ Theirs diff: the way into a real 3-way merge.
    private func conflictBanner(file: GitChangedFile, merge: Comparison) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.conflict)
            VStack(alignment: .leading, spacing: 1) {
                Text("Unresolved conflict").font(.system(size: 12.5, weight: .semibold))
                Text("Showing Ours ↔ Theirs. Merge them with Base, then Save writes \((file.path as NSString).lastPathComponent); stage it in git to mark it resolved.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button { model.openMerge(merge) } label: {
                Label("Open in 3-Way Merge", systemImage: "arrow.triangle.merge")
            }
            .buttonStyle(.glass)
            .help("Merge Base, Ours, and Theirs, saving the result to the working-copy file")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    @ViewBuilder
    private func commitMenu(_ commit: GitCommit) -> some View {
        Button("Copy Full SHA") { Pasteboard.copy(commit.id) }
        Button("Copy Short SHA") { Pasteboard.copy(commit.shortSHA) }
        Button("Copy Message") { copyMessage(of: commit) }
        Divider()
        Button("Copy as Patch") { Task { await CommitPatchActions.copy(commit, in: repo) } }
        Button("Export as Patch…") { Task { await CommitPatchActions.export(commit, in: repo) } }
        Divider()
        Button("Compare with HEAD") {
            model.runCustomComparison(a: .commit(commit.id), b: .reference("HEAD"))
        }
        Button("Compare with Working Copy") {
            model.runCustomComparison(a: .commit(commit.id), b: .workingCopy(.all))
        }
        // A changeset tab is defined by two endpoints; a root commit has no parent to start from.
        Button("Open Commit in Tab") {
            guard let parent = commit.firstParent else { return }
            model.runCustomComparison(a: .commit(parent), b: .commit(commit.id),
                                      name: "\(commit.shortSHA) \(commit.summary)")
        }
        .disabled(commit.firstParent == nil)
    }

    /// The list only has the subject line; the whole message comes from git, off the main actor.
    private func copyMessage(of commit: GitCommit) {
        let repo = repo
        Task {
            let message = await offMain { try? repo.fullMessage(of: commit.id) }
            Pasteboard.copy(message ?? commit.summary)
        }
    }

    private func commitHeader(_ commit: GitCommit) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if !commit.labels.isEmpty {
                    // Wraps onto more lines rather than scrolling, so every label stays in view.
                    CommitLabelFlow(spacing: 4) {
                        ForEach(commit.labels.sortedForDisplay, id: \.fullName) { CommitLabelCapsule(label: $0) }
                    }
                }
                Text(commit.summary).font(.system(size: 13.5, weight: .semibold)).lineLimit(3)
                    .textSelection(.enabled)
                Text(commitByline(commit))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .help(commitDatesHelp(commit))
                if let messageBody, messageBody.commit == commit.id, !messageBody.text.isEmpty {
                    commitMessageBody(messageBody.text)
                }
            }
            // Takes the whole width itself: beside a Spacer, a body's full-width frames would
            // split the pane with it and wrap everything at half width.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// Author, short SHA, and author date, then the commit date when a rebase, amend, or
    /// cherry-pick moved it at least a minute past the author date.
    private func commitByline(_ commit: GitCommit) -> String {
        var byline = "\(commit.author) · \(commit.shortSHA) · \(commit.date.formatted(date: .abbreviated, time: .shortened))"
        if let committed = commit.committerDate, abs(committed.timeIntervalSince(commit.date)) >= 60 {
            byline += " · committed \(committed.formatted(date: .abbreviated, time: .shortened))"
        }
        return byline
    }

    private func commitDatesHelp(_ commit: GitCommit) -> String {
        var help = "Authored \(commit.date.formatted(date: .complete, time: .standard))"
        if let committed = commit.committerDate {
            help += "\nCommitted \(committed.formatted(date: .complete, time: .standard))"
        }
        return help
    }

    /// Lines past which a body starts collapsed behind Show More.
    private static let collapsedBodyLines = 6

    /// The body under the subject. A long one starts clipped to a few lines; expanded, it scrolls
    /// within a bounded height so the diff below keeps most of the pane.
    @ViewBuilder
    private func commitMessageBody(_ text: String) -> some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        // The character rule catches long unwrapped paragraphs, which take many lines on screen.
        let isLong = lines > Self.collapsedBodyLines || text.count > 900
        let bodyText = Text(text).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.85))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 2) {
            if isLong && !messageExpanded {
                Text(text).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.85))
                    .lineLimit(Self.collapsedBodyLines)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isLong {
                // Hugs a body shorter than the cap: the fixed size asks for the ideal height,
                // which the frame clamps, instead of taking all the height on offer.
                ScrollView { bodyText }
                    .frame(maxHeight: 240)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                bodyText
            }
            if isLong {
                Button(messageExpanded ? "Show Less" : "Show More") { messageExpanded.toggle() }
                    .buttonStyle(.link).font(.system(size: 11))
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Toolbar

    // `.automatic`, not `.primaryAction`: on macOS primary actions pack against the window's
    // leading edge, but RootView's sidebar is a plain fixed-width pane the toolbar knows nothing
    // about, so leading items ran across the sidebar and the Compare… capsule straddled the
    // sidebar/detail divider (#77). Automatic items sit at the trailing edge, over the detail.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarSpacer(.flexible, placement: .automatic)
        ToolbarItemGroup(placement: .automatic) {
            Button { refreshRequests.request() } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh history and working changes (⌘R)")
                .disabled(refreshesRunning > 0)
            Button(action: setCheckpoint) { Image(systemName: "flag") }
                .help("Set Checkpoint: list only what changes in the working copy from now on")
                .accessibilityLabel("Set Checkpoint")
                .disabled(settingCheckpoint)
            Button { revealInFinder() } label: { Image(systemName: "folder") }
                .help("Reveal in Finder")
            Button { openTerminal() } label: { Image(systemName: "terminal") }
                .help("Open in Terminal")
        }
        // Keeps the repo utilities and the comparison action in separate glass groups; the
        // label marks Custom Comparison as the most prominent action rather than a lone glyph.
        ToolbarSpacer(.fixed, placement: .automatic)
        ToolbarItem(placement: .automatic) {
            Button { showCustom.toggle() } label: {
                Label("Compare…", systemImage: "arrow.triangle.branch")
                    .labelStyle(CompactTitleAndIconLabelStyle())
            }
            .help("Custom Comparison")
            .background {
                SemitransientPopoverPresenter(isPresented: $showCustom) {
                    CustomComparisonPopover(repo: repo, commits: commits,
                                            historyName: historyRef == "HEAD" ? nil : historyRefName) {
                        showCustom = false
                    }
                        .environment(model)
                }
            }
        }
    }

    // MARK: - Actions

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([repo.url])
    }

    private func openTerminal() {
        NSWorkspace.shared.open([repo.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    // Git drives the `git` binary synchronously (Process.waitUntilExit), which pumps
    // the run loop. Running that on the main actor from inside a SwiftUI update cycle
    // re-enters the update driver and crashes (EXC_BAD_ACCESS), so every git call below
    // is hopped off the main thread via Task.detached and only the results land back on it.

    /// Commits per history page.
    private static let historyPageSize = 300

    /// `inPlace` (a refresh) keeps the lists, any error, and the open diff's pane on screen while git
    /// runs, instead of swapping them for spinners; the open file then reloads in that pane. A refresh
    /// reloads as many commits as were already loaded, so older pages and their selection survive.
    private func loadCommits(inPlace: Bool = false) async {
        let token = UUID()
        historyLoadToken = token
        // Any page still loading belongs to the history being replaced.
        moreCommitsToken = nil
        loadingMoreCommits = false
        moreCommitsError = nil
        if !inPlace {
            loading = true
            historyError = nil
        }
        let previousSelection = selectedCommit
        let repo = repo
        let ref = historyRef
        let count = inPlace ? max(Self.historyPageSize, commits.count) : Self.historyPageSize
        let outcome = await Task.detached { () -> Result<(start: String?, page: GitHistoryPage), Error> in
            do {
                guard let start = try repo.historyStart(ref) else {
                    return .success((start: nil, page: GitHistoryPage(commits: [], hasMore: false)))
                }
                return .success((start: start, page: try repo.historyPage(from: start, limit: count)))
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled, token == historyLoadToken, ref == historyRef else { return }
        let loaded: (start: String?, page: GitHistoryPage)
        switch outcome {
        case .success(let value):
            loaded = value
        case .failure(let error):
            if ref != "HEAD", let gitError = error as? GitError, case .unknownRevision = gitError {
                // The branch or tag was deleted (or renamed) since it was picked: go back to HEAD,
                // whose reload the change starts.
                historyNotice = "“\(historyRefName)” no longer exists, so History shows HEAD."
                historyRef = "HEAD"
                return
            }
            commits = []
            historyStart = nil
            hasMoreCommits = false
            selectedCommit = nil
            changeset = nil
            historyError = error.localizedDescription
            loading = false
            return
        }
        historyError = nil
        historyStart = loaded.start
        commits = loaded.page.commits
        hasMoreCommits = loaded.page.hasMore
        // Keep the selected commit across a refresh when it's still present.
        if selectedCommit == nil || !commits.contains(where: { $0.id == selectedCommit }) {
            selectedCommit = commits.first?.id
        }
        loading = false
        // A changed selection triggers loadChangeset through onChange. Refreshing an already
        // selected commit does not, so reload it explicitly without doubling the initial work.
        if selectedCommit == previousSelection { await loadChangeset(inPlace: inPlace) }
    }

    /// Appends the next page of the listed history, paging from the commit the list started at.
    private func loadMoreCommits() async {
        guard hasMoreCommits, !loadingMoreCommits, let start = historyStart,
              let generation = historyLoadToken else { return }
        let token = UUID()
        moreCommitsToken = token
        loadingMoreCommits = true
        moreCommitsError = nil
        let repo = repo
        let skip = commits.count
        let pageSize = Self.historyPageSize
        let outcome = await Task.detached { () -> Result<GitHistoryPage, Error> in
            do { return .success(try repo.historyPage(from: start, skip: skip, limit: pageSize)) }
            catch { return .failure(error) }
        }.value
        // A newer Load More, or a reload that began after this one, owns the row's state now.
        guard token == moreCommitsToken else { return }
        moreCommitsToken = nil
        loadingMoreCommits = false
        // A reload or refresh since then replaced the list this page continues. One that started
        // before this load and landed during it keeps the generation, but resolves a new start.
        guard !Task.isCancelled, generation == historyLoadToken, start == historyStart,
              commits.count == skip else { return }
        switch outcome {
        case .success(let page):
            let known = Set(commits.map(\.id))
            commits.append(contentsOf: page.commits.filter { !known.contains($0.id) })
            hasMoreCommits = page.hasMore
        case .failure(let error):
            moreCommitsError = error.localizedDescription
        }
    }

    private func loadChangeset(inPlace: Bool = false) async {
        let token = UUID()
        changesetLoadToken = token
        let previousFileSelection = selectedChangesetFile
        if !inPlace { changesetError = nil }
        guard let commit = commits.first(where: { $0.id == selectedCommit }) else {
            changeset = nil
            changesetError = nil
            selectedChangesetFile = nil
            changesetLoading = false
            return
        }
        if !inPlace {
            changesetLoading = true
            changeset = nil
        }
        // A commit's body never changes, so a refresh of the same commit keeps the one it has.
        if messageBody?.commit != commit.id {
            messageBody = nil
            Task { await loadMessageBody(for: commit, token: token) }
        }
        let repo = repo
        // Largest Change waits for the counts, so the list doesn't reorder once it's on screen.
        let countsLines = sort == .largest
        let outcome = await Task.detached { () -> ((files: [GitChangedFile], a: GitSide, b: GitSide, aLabel: String, bLabel: String)?, String?) in
            do {
                var result = try repo.changeset(forCommit: commit)
                if countsLines, let stats = try? repo.lineStats(forCommit: commit) {
                    result.files = repo.attachingLineStats(stats, to: result.files)
                }
                return (result, nil)
            }
            catch { return (nil, error.localizedDescription) }
        }.value
        // The user may have clicked another commit while this loaded — don't clobber the newer one.
        guard !Task.isCancelled, token == changesetLoadToken,
              commit.id == selectedCommit else { return }
        changesetLoading = false
        if let result = outcome.0 {
            changesetError = nil
            // A refresh of the same commit keeps the counts on screen until new ones arrive.
            var files = result.files
            if inPlace, !countsLines, let previous = changeset {
                let stats = Dictionary(previous.files.compactMap { file in file.lineStat.map { (file.path, $0) } },
                                       uniquingKeysWith: { first, _ in first })
                files = repo.attachingLineStats(stats, to: files)
            }
            changeset = ResolvedChangeset(files: files, a: result.a, aLabel: result.aLabel,
                                          b: result.b, bLabel: result.bLabel)
            // Preserve the current file selection across a refresh when it still exists.
            selectedChangesetFile = previousFileSelection
            if selectedChangesetFile == nil || !result.files.contains(where: { $0.id == selectedChangesetFile }) {
                selectedChangesetFile = filteredChangesetFiles.first?.id
            }
            keepChangesetSelectionVisible()
            if !countsLines { Task { await loadLineStats(for: commit, token: token) } }
        } else {
            changeset = nil
            selectedChangesetFile = nil
            changesetError = outcome.1
        }
    }

    /// The message body, read on its own so the list's `git log` stays one line per commit. A
    /// newer selection or refresh owns the header by the time an older read lands, so that one
    /// is dropped; a failure leaves the header with the subject alone.
    private func loadMessageBody(for commit: GitCommit, token: UUID) async {
        let repo = repo
        let body = await offMain { try? repo.messageBody(of: commit.id) }
        guard token == changesetLoadToken, commit.id == selectedCommit else { return }
        if let body { messageBody = (commit: commit.id, text: body) }
    }

    /// Line counts arrive after the file list: `--numstat` reads every blob. Decoration only, so a
    /// failure leaves the rows without counts, and a newer load drops this result.
    private func loadLineStats(for commit: GitCommit, token: UUID) async {
        let repo = repo
        let stats = await offMain { try? repo.lineStats(forCommit: commit) }
        guard token == changesetLoadToken, commit.id == selectedCommit,
              let stats, let current = changeset else { return }
        changeset = ResolvedChangeset(files: repo.attachingLineStats(stats, to: current.files),
                                      a: current.a, aLabel: current.aLabel,
                                      b: current.b, bLabel: current.bLabel)
    }

    /// Follows the working tree and git directory while Settings ▸ General ▸ Refresh Automatically
    /// is on: a commit, checkout, or ref change reloads everything (as ⌘R does); staging, or a
    /// saved file, reloads Changed Files, and the open diff when it shows that file. Changes are
    /// handled one at a time; those arriving meanwhile merge into the next pass.
    private func watchRepository() async {
        guard autoRefresh else { return }
        let root = repo.url
        // Reads `.git` and resolves paths; no git runs, but it's still file-system work.
        let watch = await offMain { RepositoryWatch(root: root) }
        guard !Task.isCancelled else { return }
        for await batch in DirectoryWatcher.batches(watching: watch.directories, quiet: .milliseconds(400)) {
            guard !Task.isCancelled else { return }
            // A checkout or an npm install is a big batch: sort it off the main actor.
            let change = await offMain { watch.changes(in: batch) }
            guard !change.isEmpty, !Task.isCancelled else { continue }
            await apply(change)
            // A build writing into the working tree would otherwise run git status back to back;
            // what changes meanwhile is merged into the next pass.
            if !change.refs && !change.index && mode == .files {
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func apply(_ change: RepositoryDiskChange) async {
        if change.refs {
            await refresh()
            return
        }
        // History doesn't move without a ref changing; Changed Files reloads when it's shown.
        guard mode == .files else { return }
        let before = shownWorkingFile
        await loadWorkingFiles(inPlace: true)
        guard let shown = shownWorkingFile else { return }
        // A different file is a new diff anyway; the same one reloads when its endpoints changed
        // (staged, unstaged), its file was written, or the index it's compared with was.
        let entryChanged = before?.id == shown.id && before != shown
        let fileWritten = change.touches(shown.path) || shown.oldPath.map(change.touches) == true
        // Every working row but an untracked file reads the index on one side. An index rewrite
        // that changed nothing (another tool's git status) reloads to the same bytes, which the
        // diff views keep as shown.
        if entryChanged || fileWritten || change.index { revision &+= 1 }
    }

    /// The working file whose diff is on screen.
    private var shownWorkingFile: GitChangedFile? {
        filteredWorkingFiles.first(where: { $0.id == selectedFile }) ?? filteredWorkingFiles.first
    }

    private func refresh() async {
        refreshesRunning += 1
        defer { refreshesRunning -= 1 }
        await loadCommits(inPlace: true)
        await loadWorkingFiles(inPlace: true)
        revision &+= 1
        model.refreshRefs()
    }

    private func loadWorkingFiles(inPlace: Bool = false) async {
        let token = UUID()
        workingLoadToken = token
        if !inPlace {
            workingLoading = true
            workingError = nil
        }
        let repo = repo
        let scope = workingScope
        let endpoints = Self.workingEndpoints(scope), store = CheckpointStore.standard
        let countsLines = sort == .largest
        let marked = model.reviewed.markedPaths(in: repo.reviewScope)
        let previousReviews = workingReviews.snapshot
        // Nothing to keep while a spinner or another order is on screen.
        let currentStyle = inPlace && !workingLoading && sort == .name && !workingFiles.isEmpty ? showsSections : nil
        let outcome = await Task.detached { () -> ([GitChangedFile]?, ReviewSnapshot, String?, Checkpoint?, Bool) in
            var checkpoint: Checkpoint?
            do {
                var files: [GitChangedFile], stats: [String: GitLineStat]?
                switch scope {
                case .layer(let layer):
                    files = try repo.workingChanges(scope: layer)
                    if countsLines { stats = try? repo.lineStats(for: files, a: endpoints.a, b: endpoints.b) }
                case .checkpoint:
                    checkpoint = store.checkpoint(for: repo)
                    files = try checkpoint.map { try store.changes(since: $0, in: repo) } ?? []
                    if countsLines { stats = checkpoint.map { store.lineStats(for: files, since: $0, in: repo) } }
                }
                if let stats { files = repo.attachingLineStats(stats, to: files) }
                let snapshot = ReviewSnapshot.take(files.compactMap(repo.reviewItem), reader: repo,
                                                   marked: marked, reusing: previousReviews)
                return (files, snapshot, nil, checkpoint, ChangedFolder.usesSections(for: files, keeping: currentStyle))
            }
            catch { return (nil, ReviewSnapshot(), error.localizedDescription, checkpoint, true) }
        }.value
        guard !Task.isCancelled, token == workingLoadToken else { return }
        checkpoint = outcome.3
        guard let files = outcome.0 else {
            workingFiles = []
            selectedFile = nil
            workingError = outcome.2
            workingLoading = false
            return
        }
        let previousPath = workingFiles.first { $0.id == selectedFile }?.path
        workingError = nil
        workingFiles = files
        showsSections = outcome.4
        workingReviews.adopt(outcome.1)
        loadedWorkingScope = scope
        selectedFile = GitChangedFile.selection(keeping: selectedFile, path: previousPath, in: filteredWorkingFiles)
        keepWorkingSelectionVisible()
        workingLoading = false
    }

    /// The snapshots a scope compares.
    private static func workingEndpoints(_ scope: FilesScope) -> GitSides {
        switch scope {
        case .layer(.all), .checkpoint: return GitSides(a: .ref("HEAD"), aLabel: "HEAD", b: .workingCopy, bLabel: "Working Copy")
        case .layer(.staged): return GitSides(a: .ref("HEAD"), aLabel: "HEAD", b: .index, bLabel: "Index")
        case .layer(.unstaged): return GitSides(a: .index, aLabel: "Index", b: .workingCopy, bLabel: "Working Copy")
        }
    }

    // MARK: - Checkpoint

    private func setCheckpoint() {
        guard !settingCheckpoint else { return }
        settingCheckpoint = true
        let repo = repo
        Task {
            let result = await offMain { Result { try CheckpointStore.standard.set(for: repo) } }
            settingCheckpoint = false
            switch result {
            case .success:
                mode = .files
                // Switching scope loads the list; it needs asking when it's already the one shown.
                if workingScope == .checkpoint { await loadWorkingFiles() } else { workingScope = .checkpoint }
            case .failure(let error):
                model.errorMessage = "The checkpoint couldn’t be set. \(error.localizedDescription)"
            }
        }
    }

    private func removeCheckpoint() {
        let repo = repo
        Task {
            let result = await offMain { Result { try CheckpointStore.standard.remove(for: repo) } }
            if case .failure(let error) = result {
                model.errorMessage = "The checkpoint couldn’t be removed. \(error.localizedDescription)"
            }
            await loadWorkingFiles()
        }
    }

    private func keepWorkingSelectionVisible() {
        guard !filteredWorkingFiles.contains(where: { $0.id == selectedFile }) else { return }
        selectedFile = filteredWorkingFiles.first?.id
    }

    private func keepChangesetSelectionVisible() {
        guard !filteredChangesetFiles.contains(where: { $0.id == selectedChangesetFile }) else { return }
        selectedChangesetFile = filteredChangesetFiles.first?.id
    }
}

struct CommitRow: View {
    let commit: GitCommit

    /// Capsules shown before the subject; the rest collapse into a "+N" with their names in its tooltip.
    private static let visibleLabels = 2

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.brand.gradient).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    let labels = commit.labels.sortedForDisplay
                    ForEach(labels.prefix(Self.visibleLabels), id: \.fullName) { label in
                        // Ahead of the subject for space (it keeps a minimum width below).
                        CommitLabelCapsule(label: label, maxWidth: 80).layoutPriority(1)
                    }
                    if labels.count > Self.visibleLabels {
                        let rest = labels.dropFirst(Self.visibleLabels)
                        Text("+\(rest.count)")
                            .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                            .fixedSize().layoutPriority(1)
                            .help(rest.map(\.name).joined(separator: "\n"))
                            .accessibilityLabel("and \(rest.count) more: "
                                                + rest.map(\.accessibilityDescription).joined(separator: ", "))
                    }
                    Text(commit.summary).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        .frame(minWidth: 80, alignment: .leading)
                }
                HStack(spacing: 6) {
                    Text(commit.author).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(commit.shortSHA).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.brandAlt)
                    Text(commit.date.formatted(.relative(presentation: .numeric)))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}

/// A branch, remote branch, tag, or detached HEAD on a commit, as a small tinted capsule. The
/// checked-out branch gets a stronger outline and bold name.
struct CommitLabelCapsule: View {
    let label: GitCommitLabel
    var maxWidth: CGFloat = 180

    var body: some View {
        WidthCap(maxWidth: maxWidth) {
            HStack(spacing: 3) {
                Image(systemName: label.symbol).font(.system(size: 8, weight: .semibold))
                Text(label.name).font(.system(size: 10, weight: label.isHead ? .bold : .medium))
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6).padding(.vertical, 1.5)
        .background(tint.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(label.isHead ? 0.7 : 0.25), lineWidth: label.isHead ? 1 : 0.5))
        .fixedSize(horizontal: false, vertical: true)
        .help(label.fullName)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.accessibilityDescription)
    }

    private var tint: Color {
        switch label.kind {
        case .head: return Theme.brandAlt
        case .branch: return Theme.brand
        case .remoteBranch: return .secondary
        case .tag: return .orange
        }
    }
}

/// Proposes at most `maxWidth` (the capsule's text and icon, inside its padding) to its content and takes the content's own size, so a short
/// capsule stays short (a `.frame(maxWidth:)` would grow to the cap) and a long one truncates.
private struct WidthCap: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        return content.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? .infinity, maxWidth),
                                                     height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: min(bounds.width, maxWidth),
                                                                           height: bounds.height))
    }
}

/// Lays capsules out left to right, wrapping onto a new line when the next one doesn't fit.
private struct CommitLabelFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews, width: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Lines as measured for the width on offer: `sizeThatFits` reports the widest line, and
        // re-wrapping at that exact width could push a line's last capsule down by a rounding error.
        let width = max(proposal.width ?? bounds.width, bounds.width)
        for (subview, frame) in zip(subviews, arrange(subviews, width: width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}

/// Title-and-icon label for a toolbar button. The stock `.titleAndIcon` style spaces the glyph
/// ~11pt from the title in a toolbar and sits the title ~1pt below it (#77); this keeps them
/// tight and baseline-aligned while staying a real `Label`, so overflow menus and VoiceOver
/// still get the title.
private struct CompactTitleAndIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title
        }
        .padding(.horizontal, 2)
    }
}
