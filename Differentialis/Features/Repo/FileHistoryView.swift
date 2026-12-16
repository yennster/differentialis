import SwiftUI
import AppKit

/// One file's history (Show File History): the commits that changed it, newest first and followed
/// back through renames, beside a diff. Selecting a revision compares it with its previous version;
/// selecting two (⌘-click) compares those two revisions.
struct FileHistoryView: View {
    let history: OpenFileHistory
    @Environment(AppModel.self) private var model

    @State private var revisions: [GitFileRevision] = []
    @State private var selection: Set<GitFileRevision.ID> = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var loadToken: UUID?
    /// The commit the loaded pages start from (`history.target.start` resolved when the list
    /// loaded), so Load More keeps paging the same history after new commits land.
    @State private var start: String?
    /// The file's name at `start` that the loaded pages follow (`target.path`, or for a staged
    /// rename the name it had at HEAD).
    @State private var startPath: String?
    @State private var hasMore = false
    @State private var loadingMore = false
    @State private var moreError: String?
    @State private var moreToken: UUID?
    @State private var listCollapsed = false
    /// ⌘R from the diff asks here, through the `changesetRefresh` environment.
    @State private var refreshRequests = RefreshRequests()
    /// Bumped after each refresh: the open diff folds it into its load key and reloads in place.
    @State private var revision = 0
    @State private var refreshesRunning = 0

    /// Revisions per page.
    private static let pageSize = 300

    private var repo: GitRepository { history.repo }
    private var target: FileHistoryTarget { history.target }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            HSplitView {
                if listCollapsed {
                    CollapsedRail(title: "Revisions") { withAnimation(.panel) { listCollapsed = false } }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    revisionColumn
                        .frame(minWidth: 240, idealWidth: 320, maxWidth: 460, maxHeight: .infinity)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            // Trailing, like the other detail views' toolbars.
            ToolbarItem(placement: .automatic) {
                Button { refreshRequests.request() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh file history (⌘R)")
                    .disabled(refreshesRunning > 0)
            }
        }
        .environment(\.changesetRefresh, ChangesetRefreshAction(repository: refreshRequests))
        .environment(\.changesetRevision, revision)
        .onChange(of: refreshRequests.count) { _, _ in Task { await refresh() } }
        .task(id: history.id) { await load() }
    }

    // MARK: - Header and list

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.brandAlt)
            VStack(alignment: .leading, spacing: 1) {
                Text(history.title).font(.system(size: 14, weight: .semibold))
                Text("\(history.repoName) · \(target.path) · from \(target.startLabel)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(target.path)
            }
            Spacer()
            StatChip(text: revisionCountLabel, color: .primary, systemImage: "clock")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// "300+ revisions" while older history is still unloaded.
    private var revisionCountLabel: String {
        let count = revisions.count
        return "\(count)\(hasMore ? "+" : "") revision\(count == 1 && !hasMore ? "" : "s")"
    }

    private var revisionColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Revisions")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.7))
                Spacer()
                Button { withAnimation(.panel) { listCollapsed = true } } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless).help("Hide revisions")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            Divider().opacity(0.4)
            revisionList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var revisionList: some View {
        if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError {
            ContentUnavailableView("Couldn’t load history", systemImage: "exclamationmark.triangle",
                                   description: Text(loadError))
        } else if revisions.isEmpty {
            ContentUnavailableView("No history", systemImage: "clock.badge.questionmark",
                                   description: Text("No commit up to \(target.startLabel) changed “\(target.path)”. It may not be committed yet."))
        } else {
            List(selection: $selection) {
                ForEach(revisions) { revision in
                    FileRevisionRow(revision: revision, historyPath: startPath ?? target.path)
                        .tag(revision.id)
                        .contextMenu { revisionMenu(revision) }
                }
                if hasMore { loadMoreRow }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    /// The last row while older revisions remain. Scrolling it into view loads the next page;
    /// after a failure it waits for Try Again, so a broken repository doesn't retry in a loop.
    private var loadMoreRow: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if loadingMore {
                ProgressView().controlSize(.small)
                Text("Loading older revisions…").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if let moreError {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                Text(moreError).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                Button("Try Again") { Task { await loadMore() } }
                    .controlSize(.small)
            } else {
                Button("Load More Revisions") { Task { await loadMore() } }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .selectionDisabled()
        .onAppear {
            guard moreError == nil else { return }
            Task { await loadMore() }
        }
    }

    @ViewBuilder
    private func revisionMenu(_ revision: GitFileRevision) -> some View {
        Button("Open in New Tab") { model.open(repo.makeComparison(previousVersionOf: revision)) }
        // Only a history opened from the working changes knows the file's name on disk.
        if let workingPath = target.workingPath {
            Button("Compare with Working Copy") {
                model.open(repo.makeComparison(revision, withWorkingCopyAt: workingPath))
            }
        }
        Divider()
        Button("Copy Full SHA") { Pasteboard.copy(revision.commit.id) }
        Button("Copy Short SHA") { Pasteboard.copy(revision.commit.shortSHA) }
        Button("Copy Path at This Revision") { Pasteboard.copy(revision.path) }
    }

    // MARK: - Detail

    /// The selected revisions, newest first (list order).
    private var selectedRevisions: [GitFileRevision] {
        revisions.filter { selection.contains($0.id) }
    }

    /// ⌘R for a detail pane with no diff in it (loading, an error, nothing selected).
    private var refreshCommands: DiffCommandActions {
        DiffCommandActions(refresh: { refreshRequests.request() })
    }

    // ZStack-wrapped so the HSplitView pane keeps one stable view identity while its contents
    // change, which keeps the divider where it was dragged (as in RepositoryView).
    private var detail: some View {
        ZStack {
            let picked = selectedRevisions
            if loading {
                ProgressView("Loading history…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else if loadError != nil || revisions.isEmpty {
                Color.clear
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            } else if picked.count == 1, let only = picked.first {
                VStack(spacing: 0) {
                    revisionHeader(only)
                    Divider().opacity(0.4)
                    ComparisonDetailView(comparison: repo.makeComparison(previousVersionOf: only))
                }
                .id("previous\u{1f}\(only.id)")
            } else if picked.count == 2 {
                // List order is newest first, so the second is the older one.
                let newer = picked[0]
                let older = picked[1]
                VStack(spacing: 0) {
                    pairHeader(older: older, newer: newer)
                    Divider().opacity(0.4)
                    ComparisonDetailView(comparison: repo.makeComparison(from: older, to: newer))
                }
                .id("pair\u{1f}\(older.id)\u{1f}\(newer.id)")
            } else {
                let title: String = picked.isEmpty ? "Select a revision" : "Select one or two revisions"
                ContentUnavailableView(
                    title,
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Select a revision to compare it with its previous version, or ⌘-click two revisions to compare them with each other."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusedSceneValue(\.diffCommands, refreshCommands)
            }
        }
    }

    private func revisionHeader(_ revision: GitFileRevision) -> some View {
        let commit = revision.commit
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(commit.summary).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                Text("\(commit.author) · \(commit.shortSHA) · \(commit.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text(changeDescription(revision))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// What the diff below a single revision shows.
    private func changeDescription(_ revision: GitFileRevision) -> String {
        let parent = revision.commit.firstParent.map { String($0.prefix(7)) }
        switch revision.status {
        case .added:
            return "Added \(revision.path) in this commit."
        case .deleted:
            return "Deleted \(revision.path) in this commit."
        case .renamed where revision.oldPath != nil:
            return "Renamed from \(revision.parentPath), compared with \(parent ?? "its parent")."
        default:
            if revision.commit.parents.count > 1 {
                return "Merge: \(revision.path) compared with the first parent, \(parent ?? "—")."
            }
            return "\(revision.path) compared with its previous version, \(parent ?? "—")."
        }
    }

    private func pairHeader(older: GitFileRevision, newer: GitFileRevision) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(older.commit.shortSHA) → \(newer.commit.shortSHA)")
                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                Text("“\(older.commit.summary)” → “\(newer.commit.summary)”")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if older.path != newer.path {
                    Text("\(older.path) → \(newer.path)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Button("Open in New Tab") { model.open(repo.makeComparison(from: older, to: newer)) }
                .controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    // MARK: - Loading

    // Git runs synchronously (`Process.waitUntilExit` pumps the run loop), so every call below is
    // hopped off the main actor and only its result lands back here (see RepositoryView).

    /// `inPlace` (a refresh) keeps the list and the open diff on screen while git runs, and reloads
    /// as many revisions as were already loaded, so the selection survives.
    private func load(inPlace: Bool = false) async {
        let token = UUID()
        loadToken = token
        // Any page still loading belongs to the history being replaced.
        moreToken = nil
        loadingMore = false
        moreError = nil
        if !inPlace {
            loading = true
            loadError = nil
        }
        let repo = repo
        let target = target
        let count = inPlace ? max(Self.pageSize, revisions.count) : Self.pageSize
        let outcome = await Task.detached { () -> Result<(start: String?, path: String, page: GitFileHistoryPage), Error> in
            do {
                // A working row may carry a staged rename's new name, which HEAD doesn't have yet.
                var path = target.path
                if target.workingPath != nil, let headPath = try repo.headPath(forIndexPath: path) { path = headPath }
                guard let start = try repo.historyStart(target.start) else {
                    return .success((start: nil, path: path, page: GitFileHistoryPage(revisions: [], hasMore: false)))
                }
                return .success((start: start, path: path,
                                 page: try repo.fileHistoryPage(path: path, from: start, limit: count)))
            } catch {
                return .failure(error)
            }
        }.value
        guard !Task.isCancelled, token == loadToken else { return }
        switch outcome {
        case .success(let loaded):
            loadError = nil
            start = loaded.start
            startPath = loaded.path
            revisions = loaded.page.revisions
            hasMore = loaded.page.hasMore
            let kept = selection.intersection(revisions.map(\.id))
            selection = kept.isEmpty ? Set(revisions.prefix(1).map(\.id)) : kept
        case .failure(let error):
            revisions = []
            start = nil
            startPath = nil
            hasMore = false
            selection = []
            loadError = error.localizedDescription
        }
        loading = false
    }

    /// Appends the next page, paging from the commit the list started at.
    private func loadMore() async {
        guard hasMore, !loadingMore, let pageStart = start, let path = startPath,
              let generation = loadToken else { return }
        let token = UUID()
        moreToken = token
        loadingMore = true
        moreError = nil
        let repo = repo
        let skip = revisions.count
        let pageSize = Self.pageSize
        let outcome = await Task.detached { () -> Result<GitFileHistoryPage, Error> in
            do { return .success(try repo.fileHistoryPage(path: path, from: pageStart, skip: skip, limit: pageSize)) }
            catch { return .failure(error) }
        }.value
        // A newer Load More, or a reload that began after this one, owns the row's state now.
        guard token == moreToken else { return }
        moreToken = nil
        loadingMore = false
        // A reload since then replaced the list this page continues.
        guard !Task.isCancelled, generation == loadToken, pageStart == start,
              revisions.count == skip else { return }
        switch outcome {
        case .success(let page):
            let known = Set(revisions.map(\.id))
            revisions.append(contentsOf: page.revisions.filter { !known.contains($0.id) })
            hasMore = page.hasMore
        case .failure(let error):
            moreError = error.localizedDescription
        }
    }

    private func refresh() async {
        refreshesRunning += 1
        defer { refreshesRunning -= 1 }
        await load(inPlace: true)
        revision &+= 1
    }
}

/// One revision in a file's history: what the commit did to the file, its subject, author, short
/// SHA and date, and the file's name at that commit when it differs from the name being followed.
struct FileRevisionRow: View {
    let revision: GitFileRevision
    /// The name the history was opened for; a revision under another name says which.
    let historyPath: String

    var body: some View {
        HStack(spacing: 8) {
            Text(revision.status.letter)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 18, height: 18)
                .background(revision.status.tint, in: RoundedRectangle(cornerRadius: 4))
                .help(revision.status.label)
            VStack(alignment: .leading, spacing: 2) {
                Text(revision.commit.summary).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(revision.commit.author).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(revision.commit.shortSHA).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.brandAlt)
                    Text(revision.commit.date.formatted(.relative(presentation: .numeric)))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                if let pathNote {
                    Text(pathNote)
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(pathNote)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// `old → new` for a rename; otherwise the file's name here when it isn't the followed name.
    private var pathNote: String? {
        if let oldPath = revision.oldPath, oldPath != revision.path {
            return "\(oldPath) → \(revision.path)"
        }
        return revision.path == historyPath ? nil : revision.path
    }
}
