import SwiftUI
import AppKit

/// A git changed-files list beside the selected file's diff. Reused by the
/// repository commit view, custom comparisons, and saved comparisons.
struct GitChangesetView: View {
    let repo: GitRepository
    let files: [GitChangedFile]
    let a: GitSide
    let aLabel: String
    let b: GitSide
    let bLabel: String

    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(AppModel.self) private var model
    @AppStorage(GitFileSort.key) private var sort = GitFileSort.name
    @State private var reviews = ReviewList()
    /// Line counts by path, read only for Largest Change; nil until the first read ends.
    @State private var lineStats: [String: GitLineStat]?
    @State private var selection: GitChangedFile.ID?
    /// The selected row's path. A refresh can change a row's status and so its ID (an untracked
    /// file becomes added once staged); the path keeps the same file selected and shown.
    @State private var selectedPath: String?
    @State private var listCollapsed = false
    @State private var filter = GitFileFilter()

    @State private var reveal: RevealRequest<GitChangedFile.ID>?
    @AppStorage(AutoRefresh.key) private var autoRefresh = AutoRefresh.defaultEnabled
    @State private var ordered = LastResult<ListInput, [GitChangedFile]>()

    private struct ListInput: Equatable {
        var files: [GitChangedFile]
        var filter: GitFileFilter
        var sort: GitFileSort
        var lineStats: [String: GitLineStat]?
    }

    /// In list order.
    private var filteredFiles: [GitChangedFile] {
        ordered(ListInput(files: files, filter: filter, sort: sort, lineStats: sort == .largest ? lineStats : nil)) {
            let shown = $0.filter.apply(to: $0.files)
            return $0.sort.apply(to: $0.lineStats.map { repo.attachingLineStats($0, to: shown) } ?? shown)
        }
    }

    /// Largest Change has no order to show yet. The list waits, rather than reordering under a
    /// selection.
    private var awaitsLineStats: Bool { sort == .largest && lineStats == nil }

    private var review: GitReview {
        GitReview(repo: repo, list: reviews, model: model) { changesetRefresh?() }
    }

    /// The file the detail pane shows.
    private func shownFile(in filteredFiles: [GitChangedFile]) -> GitChangedFile? {
        GitChangedFile.selection(keeping: selection, path: selectedPath, in: filteredFiles)
            .flatMap { id in filteredFiles.first { $0.id == id } }
    }

    private struct LoadKey: Hashable {
        var files: [GitChangedFile]
        var revision: Int
        var countsLines = false
        var watches = false
    }

    var body: some View {
        if files.isEmpty {
            ContentUnavailableView("No changes", systemImage: "checkmark.circle",
                                   description: Text("These two states are identical."))
                .focusedSceneValue(\.diffCommands, placeholderCommands)
        } else {
            HSplitView {
                if listCollapsed {
                    CollapsedRail(title: "Files") { withAnimation(.panel) { listCollapsed = false } }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Files")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary.opacity(0.7))
                            Spacer()
                            Text(ReviewCount.label(shown: filteredFiles.count,
                                                   reviewed: review.reviewedCount(in: files), total: files.count))
                                .lineLimit(1)
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Button { withAnimation(.panel) { listCollapsed = true } } label: {
                                Image(systemName: "sidebar.left")
                                    .frame(width: 24, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless).help("Hide files")
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        Divider().opacity(0.4)
                        fileList
                    }
                    .frame(minWidth: 236, idealWidth: 280, maxWidth: 360)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)   // The list opens narrow, so the diff gets the room.
            }
            .onChange(of: filter) { _, _ in keepSelectionVisible() }
            .onChange(of: files) { _, _ in keepSelectionVisible() }
            .onChange(of: selection) { _, newSelection in
                if let path = files.first(where: { $0.id == newSelection })?.path { selectedPath = path }
                review.recheck(files.first { $0.id == newSelection })
            }
            .onAppear { keepSelectionVisible() }
            .task(id: LoadKey(files: files, revision: changesetRevision)) { await loadReviewSnapshot() }
            .task(id: LoadKey(files: files, revision: changesetRevision, countsLines: sort == .largest)) {
                await loadLineStats()
            }
            .task(id: LoadKey(files: files, revision: changesetRevision, watches: autoRefresh && b == .workingCopy)) {
                await watchMarkedFiles()
            }
            .focusedSceneValue(\.reviewCommands, reviewCommands)
        }
    }

    private var fileList: some View {
        Group {
            if awaitsLineStats {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredFiles.isEmpty {
                ContentUnavailableView.search(text: filter.query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredFiles, selection: $selection) { file in
                    let rowReview = review.row(for: file)
                    GitFileRow(file: file, showsLayer: showsLayers, review: rowReview)
                        .tag(file.id)
                        .contextMenu {
                            GitFileMenu(repo: repo, file: file,
                                        history: repo.fileHistoryTarget(for: file, a: a, aLabel: aLabel,
                                                                        b: b, bLabel: bLabel),
                                        review: rowReview) {
                                repo.makeComparison(file: file, a: a, aLabel: aLabel, b: b, bLabel: bLabel)
                            }
                        }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .scrolls(to: reveal)
            }
        }
        .floatingBottomBar {
            GitFileFilterBar(filter: $filter, files: files, resultCount: filteredFiles.count)
        }
    }

    /// All Changes mixes staged and unstaged rows (A is a reference, B the working copy), so each
    /// row says which it is; a Staged or Unstaged changeset is one layer throughout.
    private var showsLayers: Bool {
        if case .ref = a, b == .workingCopy { return true }
        return false
    }

    // ZStack-wrapped so the HSplitView pane keeps one stable view identity while its
    // contents change — a bare if/else (or .id-keyed) pane is replaced on every file
    // selection, which snaps the divider back to the ideal widths (same fix as
    // RepositoryView's detail panes).
    private var detail: some View {
        ZStack {
            if awaitsLineStats, selectedPath == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, placeholderCommands)
            } else if let file = shownFile(in: filteredFiles) {
                ComparisonDetailView(comparison: repo.makeComparison(file: file, a: a, aLabel: aLabel, b: b, bLabel: bLabel))
                    .id(file.id)
            } else {
                ContentUnavailableView("Select a file", systemImage: "sidebar.left")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, placeholderCommands)
            }
        }
    }

    /// With no file diff on screen (nothing changed, or the filter hides every file), no view
    /// publishes Refresh; this keeps ⌘R refreshing an open changeset's list.
    private var placeholderCommands: DiffCommandActions? {
        changesetRefresh.map { refresh in DiffCommandActions(refresh: { refresh() }) }
    }

    private var reviewCommands: ReviewCommandActions {
        guard !awaitsLineStats else { return ReviewCommandActions() }
        let shown = filteredFiles
        return review.commands(current: shownFile(in: shown), shown: shown) {
            selection = $0
            reveal = RevealRequest($0)
        }
    }

    private func loadReviewSnapshot() async {
        let repo = repo
        let items = files.compactMap(repo.reviewItem)
        let marked = model.reviewed.markedPaths(in: repo.reviewScope)
        let previous = reviews.snapshot
        let snapshot = await offMain { ReviewSnapshot.take(items, reader: repo, marked: marked, reusing: previous) }
        guard !Task.isCancelled else { return }
        reviews.adopt(snapshot)
    }

    /// Clears a check once its file changes on disk. Only the open file's own diff watches files here, and
    /// the list itself reloads on ⌘R.
    private func watchMarkedFiles() async {
        guard autoRefresh, b == .workingCopy else { return }
        let repo = repo
        let root = await offMain { FilePaths.canonical(repo.url.path, followingFinalLink: true) }
        guard !Task.isCancelled else { return }
        for await _ in DirectoryWatcher.batches(watching: [root], quiet: .milliseconds(400)) {
            guard !Task.isCancelled else { return }
            let marked = model.reviewed.markedPaths(in: repo.reviewScope)
            guard !marked.isEmpty else { continue }
            let items = files.filter { marked.contains($0.path) }.compactMap(repo.reviewItem)
            await reviews.recheck(items, reader: repo, marks: model.reviewed)
        }
    }

    /// The counts on screen stay until a refresh's arrive. A failure leaves git's order.
    private func loadLineStats() async {
        guard sort == .largest else { return }
        let repo = repo, files = files, a = a, b = b
        let stats = await offMain { try? repo.lineStats(for: files, a: a, b: b) }
        guard !Task.isCancelled else { return }
        let isFirst = lineStats == nil
        lineStats = stats ?? [:]
        // Sorted for the first time with nothing picked: start at the top.
        if isFirst, selectedPath == nil { selection = filteredFiles.first?.id }
    }

    private func keepSelectionVisible() {
        guard !awaitsLineStats else { return }
        let kept = GitChangedFile.selection(keeping: selection, path: selectedPath, in: filteredFiles)
        if kept != selection { selection = kept }
    }
}
