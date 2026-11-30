import SwiftUI
import AppKit

struct FolderComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource

    @State private var entries: [FolderEntry] = []
    @State private var selection: FolderEntry.ID?
    @State private var changesOnly = true
    @State private var scanning = true
    @State private var query = ""
    @State private var statusFilter: FolderStatus?
    @State private var scanIssues: [String] = []
    @State private var scanRequest: UUID?
    @State private var ignored: [String] = []
    @State private var scannedOptions: FolderScanOptions?
    @State private var scanTask: Task<(FolderScanResult, [FolderEntry]), Never>?
    @AppStorage(FolderScanOptions.ignorePatternsKey)
    private var ignorePatternsText = FolderScanOptions.defaultIgnorePatternsText
    @AppStorage(FolderScanOptions.honorGitignoreKey)
    private var honorGitignore = FolderScanOptions.defaultHonorGitignore
    @AppStorage("folderSortKey") private var sortKey = FolderSortKey.path
    @AppStorage("folderSortAscending") private var sortAscending = true

    private var aRoot: URL? { if case .file(let url) = a { return url }; return nil }
    private var bRoot: URL? { if case .file(let url) = b { return url }; return nil }

    private var scanOptions: FolderScanOptions {
        FolderScanOptions(patternsText: ignorePatternsText, honorGitignore: honorGitignore)
    }

    private var filtered: [FolderEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return entries.filter { entry in
            if changesOnly && !entry.status.isChange { return false }
            if let statusFilter, entry.status != statusFilter { return false }
            return needle.isEmpty || entry.relativePath.localizedLowercase.contains(needle)
        }
    }

    private var stats: (added: Int, removed: Int, modified: Int) {
        (entries.filter { $0.status == .added }.count,
         entries.filter { $0.status == .removed }.count,
         entries.filter { $0.status == .modified }.count)
    }

    private var modeEntryCount: Int {
        changesOnly ? entries.filter { $0.status.isChange }.count : entries.count
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: a, b: b, leftAccent: Theme.brandAlt, rightAccent: Theme.brandAlt) { toolbar }
            Divider().opacity(0.4)
            if scanning {
                ProgressView("Scanning folders…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty, let issue = scanIssues.first {
                ContentUnavailableView("Couldn’t scan folders", systemImage: "folder.badge.questionmark",
                                       description: Text(issue))
            } else {
                HSplitView {
                    fileList
                        .frame(minWidth: 200, idealWidth: 300, maxWidth: 400)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .focusedSceneValue(\.diffCommands, DiffCommandActions(refresh: { Task { await scan() } }))
        .onChange(of: query) { _, _ in keepSelectionVisible() }
        .onChange(of: statusFilter) { _, _ in keepSelectionVisible() }
        .onChange(of: changesOnly) { _, _ in keepSelectionVisible() }
        .task(id: "\(sortKey.rawValue)|\(sortAscending)") { await resort() }
    }

    @ViewBuilder
    private var toolbar: some View {
        if scanning {
            StatChip(text: "Scanning…", color: .secondary, systemImage: "arrow.triangle.2.circlepath")
        } else {
            let s = stats
            HStack(spacing: 6) {
                if s.added > 0 { StatChip(text: "+\(s.added)", color: Theme.added) }
                if s.removed > 0 { StatChip(text: "−\(s.removed)", color: Theme.removed) }
                if s.modified > 0 { StatChip(text: "~\(s.modified)", color: Theme.modified) }
                if s.added == 0 && s.removed == 0 && s.modified == 0 && scanIssues.isEmpty {
                    StatChip(text: "Identical", color: Theme.added)
                }
                if !scanIssues.isEmpty {
                    StatChip(text: "\(scanIssues.count) issue\(scanIssues.count == 1 ? "" : "s")",
                             color: Theme.conflict, systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
        GlassSegmentedControl(
            selection: $changesOnly,
            options: [.init(value: true, title: "Changes"), .init(value: false, title: "All")],
            compact: true)
        .fixedSize()
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered, selection: $selection) { entry in
                    HStack(spacing: 8) {
                        Text(entry.error == nil ? entry.status.letter : "!")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.badgeForeground)
                            .frame(width: 18, height: 18)
                            .background(entry.error == nil ? color(entry.status) : Theme.conflict,
                                        in: RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Image(systemName: entry.isImage ? "photo" : "doc.text")
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                                Text(entry.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            }
                            if !entry.directory.isEmpty {
                                Text(entry.directory).font(.system(size: 10)).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            if let error = entry.error {
                                Text(error).font(.system(size: 9.5)).foregroundStyle(Theme.conflict).lineLimit(1)
                            }
                        }
                        Spacer()
                        if let detail = sortDetail(for: entry) {
                            Text(detail)
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .tag(entry.id)
                    .contextMenu { fileMenu(for: entry) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
            if !ignored.isEmpty { ignoredFooter }
            folderFilterBar
        }
    }

    /// Shows the value being sorted on, so the order is explainable at a glance.
    private func sortDetail(for entry: FolderEntry) -> String? {
        switch sortKey {
        case .size:
            return entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        case .modified:
            return entry.modified?.formatted(date: .numeric, time: .shortened)
        case .path, .name, .status:
            return nil
        }
    }

    private var ignoredFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.slash").font(.system(size: 10.5))
            Text("\(ignored.count) item\(ignored.count == 1 ? "" : "s") ignored")
                .font(.system(size: 11))
            Spacer()
            SettingsLink { Text("Edit…").font(.system(size: 11)) }
                .buttonStyle(.borderless)
                .help("Change ignore patterns in Settings ▸ Folders")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .help(ignoredSummary)
    }

    private var ignoredSummary: String {
        let shown = ignored.prefix(12).joined(separator: "\n")
        let more = ignored.count > 12 ? "\n…and \(ignored.count - 12) more" : ""
        let gitignore = scannedOptions?.honorGitignore == true ? " or .gitignore" : ""
        return "Left out by ignore patterns\(gitignore):\n\(shown)\(more)"
    }

    private var folderFilterBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(.secondary)
            TextField("Filter files", text: $query).textFieldStyle(.plain).font(.system(size: 12))
            Menu {
                Button("All Statuses") { statusFilter = nil }
                Divider()
                ForEach(FolderStatus.allCases, id: \.self) { status in
                    Button {
                        statusFilter = status
                        if status == .identical { changesOnly = false }
                    } label: {
                        Label(status.label, systemImage: statusFilter == status ? "checkmark" : "circle.fill")
                    }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(statusFilter == nil ? Color.gray : color(statusFilter!))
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
            if !query.isEmpty || statusFilter != nil {
                Button {
                    query = ""; statusFilter = nil
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Clear filters")
            }
            Text((query.isEmpty && statusFilter == nil) ? "\(modeEntryCount)" : "\(filtered.count)/\(modeEntryCount)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func fileMenu(for entry: FolderEntry) -> some View {
        // Resolve the absolute path against whichever side actually contains the file.
        let root = entry.status == .removed ? aRoot : (bRoot ?? aRoot)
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

    // ZStack-wrapped so the HSplitView pane keeps one stable view identity while its
    // contents change — otherwise every selection replaces the pane's NSView and resets
    // the divider the user dragged (same fix as RepositoryView's detail panes).
    private var detail: some View {
        ZStack {
            if let entry = filtered.first(where: { $0.id == selection }) ?? filtered.first,
               let comparison = comparison(for: entry) {
                ComparisonDetailView(comparison: comparison)
                    .id(entry.id)
            } else {
                ContentUnavailableView("Select a file", systemImage: "sidebar.left",
                                       description: Text("Choose a file to see its differences."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func comparison(for entry: FolderEntry) -> Comparison? {
        guard let aRoot, let bRoot else { return nil }
        let aURL = aRoot.appendingPathComponent(entry.relativePath)
        let bURL = bRoot.appendingPathComponent(entry.relativePath)
        switch entry.status {
        case .added:
            return Comparison.make(a: .empty(name: entry.name), b: .file(bURL), title: entry.relativePath)
        case .removed:
            return Comparison.make(a: .file(aURL), b: .empty(name: entry.name), title: entry.relativePath)
        case .modified, .identical:
            return Comparison.make(a: .file(aURL), b: .file(bURL), title: entry.relativePath)
        }
    }

    private func color(_ status: FolderStatus) -> Color {
        switch status {
        case .added: return Theme.added
        case .removed: return Theme.removed
        case .modified: return Theme.modified
        case .identical: return .secondary
        }
    }

    private func scan() async {
        let request = UUID()
        scanRequest = request
        scannedOptions = scanOptions
        scanning = true
        entries = []
        scanIssues = []
        ignored = []
        guard let aRoot, let bRoot else {
            guard request == scanRequest else { return }
            selection = nil
            scanning = false
            return
        }
        let options = scanOptions
        let key = sortKey, ascending = sortAscending
        // Only one scan runs at a time: a refresh or a settings edit stops the walk in progress.
        scanTask?.cancel()
        let task = Task.detached {
            let result = FolderScanner.scanDetailed(a: aRoot, b: bRoot, options: options)
            return (result, FolderEntry.sorted(result.entries, by: key, ascending: ascending))
        }
        scanTask = task
        let (result, sortedEntries) = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        // A newer refresh of the same folders is just as authoritative as navigating to a new pair.
        // The task key alone cannot distinguish those overlapping, same-key requests.
        guard !Task.isCancelled, !task.isCancelled, request == scanRequest else { return }
        scanTask = nil
        entries = key == sortKey && ascending == sortAscending ? sortedEntries : result.entries
        scanIssues = result.issues
        ignored = result.ignored
        if selection == nil || !entries.contains(where: { $0.id == selection }) {
            selection = entries.first(where: { $0.status.isChange })?.id
        }
        keepSelectionVisible()
        scanning = false
        // The sort changed while scanning; the resort it triggered skipped the empty list.
        if key != sortKey || ascending != sortAscending { Task { await resort() } }
    }

    /// Re-sorts off the main actor: sorting tens of thousands of entries takes a noticeable moment.
    private func resort() async {
        guard !scanning, entries.count > 1 else { return }
        let request = scanRequest
        let current = entries, key = sortKey, ascending = sortAscending
        let sorted = await Task.detached { FolderEntry.sorted(current, by: key, ascending: ascending) }.value
        guard !Task.isCancelled, request == scanRequest, !scanning,
              key == sortKey, ascending == sortAscending else { return }
        entries = sorted
        keepSelectionVisible()
    }

    private func keepSelectionVisible() {
        guard !filtered.contains(where: { $0.id == selection }) else { return }
        selection = filtered.first?.id
    }
}
