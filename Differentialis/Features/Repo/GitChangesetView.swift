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
    @State private var selection: GitChangedFile.ID?
    /// The selected row's path. A refresh can change a row's status and so its ID (an untracked
    /// file becomes added once staged); the path keeps the same file selected and shown.
    @State private var selectedPath: String?
    @State private var listCollapsed = false
    @State private var filter = GitFileFilter()

    private var filteredFiles: [GitChangedFile] { filter.apply(to: files) }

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
                            Text("\(filteredFiles.count) file\(filteredFiles.count == 1 ? "" : "s")")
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
                    .frame(minWidth: 180, idealWidth: 280, maxWidth: 360)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: filter) { _, _ in keepSelectionVisible() }
            .onChange(of: files) { _, _ in keepSelectionVisible() }
            .onChange(of: selection) { _, newSelection in
                if let path = files.first(where: { $0.id == newSelection })?.path { selectedPath = path }
            }
            .onAppear { keepSelectionVisible() }
        }
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            if filteredFiles.isEmpty {
                ContentUnavailableView.search(text: filter.query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredFiles, selection: $selection) { file in
                    GitFileRow(file: file, showsLayer: showsLayers)
                        .tag(file.id)
                        .contextMenu {
                            GitFileMenu(repo: repo, file: file,
                                        history: repo.fileHistoryTarget(for: file, a: a, aLabel: aLabel,
                                                                        b: b, bLabel: bLabel)) {
                                repo.makeComparison(file: file, a: a, aLabel: aLabel, b: b, bLabel: bLabel)
                            }
                        }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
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
            if let id = GitChangedFile.selection(keeping: selection, path: selectedPath, in: filteredFiles),
               let file = filteredFiles.first(where: { $0.id == id }) {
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

    private func keepSelectionVisible() {
        let kept = GitChangedFile.selection(keeping: selection, path: selectedPath, in: filteredFiles)
        if kept != selection { selection = kept }
    }
}
