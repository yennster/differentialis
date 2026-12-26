import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RootView: View {
    static let windowID = "main"

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var sidebarVisible = true

    var body: some View {
        @Bindable var model = model
        // A plain fixed-width sidebar instead of NavigationSplitView. NavigationSplitView's
        // balanced/prominent styles squeeze the sidebar below its minimum width (clipping its
        // content off the window's left edge) when the multi-pane repository detail competes
        // for width — and no column-width setting overrides that. A fixed HStack pane can never
        // be squeezed. The detail is wrapped in a NavigationStack so its `.toolbar` items still
        // populate the window toolbar; that toolbar also hosts the sidebar toggle.
        HStack(spacing: 0) {
            if sidebarVisible {
                SidebarView()
                    .frame(width: 272)
                    .transition(.move(edge: .leading))
                Divider().ignoresSafeArea(edges: .top)
            }
            NavigationStack {
                detail
                    .diffCanvasBackground()
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button {
                                withAnimation(.snappy) { sidebarVisible.toggle() }
                            } label: {
                                Image(systemName: "sidebar.left")
                            }
                            .help("Toggle Sidebar")
                        }
                        // The system title would sit at the leading edge, across the sidebar's
                        // divider (the toolbar doesn't know about the sidebar pane), so the scene
                        // hides it and this one is centered. Welcome shows the app's name itself.
                        if model.route != .welcome {
                            ToolbarItem(placement: .principal) {
                                Text(windowTitle)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 320)
                                    .help(windowTitle)
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Files dropped anywhere in the window open like command-line paths (see `FileDrop.swift`):
        // one repository, two items to compare, or three files to merge. Text editors inside take
        // file drops themselves and route them here through `appFileDrop`.
        .onDrop(of: [.fileURL], isTargeted: Binding(get: { model.isFileDropTargeted },
                                                    set: { AppFileDrop(model: model).setTargeted($0) })) { providers in
            model.openDropped(providers)
        }
        .environment(\.appFileDrop, AppFileDrop(model: model))
        .overlay {
            // The animation is scoped to the highlight so it can't animate the rest of the window.
            ZStack {
                if model.isFileDropTargeted {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .padding(16)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.15), value: model.isFileDropTargeted)
        }
        .background { ZoomInEqualsShortcut().frame(width: 0, height: 0).allowsHitTesting(false) }
        .focusedSceneValue(\.mainWindowFocused, true)
        .background { HostingWindowReader { model.mainWindow = $0 } }
        .onAppear {
            model.showMainWindow = { [openWindow] in
                if NSApp.isHidden {
                    NSApp.unhide(nil)
                }
                // The Settings window (SwiftUI's "com_apple_SwiftUI_Settings_window") doesn't count.
                let mainWindows = NSApp.windows.filter {
                    $0.canBecomeMain && $0.identifier?.rawValue.contains("Settings") != true
                }
                if let visible = mainWindows.first(where: \.isVisible) {
                    visible.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                    return
                }
                if let minimized = mainWindows.first(where: \.isMiniaturized) {
                    minimized.deminiaturize(nil)
                    minimized.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                } else {
                    openWindow(id: RootView.windowID)
                    NSApp.activate()
                }
            }
        }
        .task {
            await model.openFromLaunchArguments()
            await model.restoreOpenChangesets()
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { model.errorMessage != nil },
                                    set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: Binding(get: { model.showShortcuts },
                                    set: { model.showShortcuts = $0 })) {
            KeyboardShortcutsView()
        }
        // One at a time: a sheet asked for while another sheet or alert is up may never show.
        .sheet(item: Binding(get: { model.showShortcuts || model.errorMessage != nil ? nil : model.trustRequests.first },
                             set: { _ in })) { request in
            RepositoryTrustView(request: request) { model.answer(request, trust: $0) }
                .interactiveDismissDisabled()
        }
        .overlay(alignment: .bottom) {
            if let update = model.updater.available {
                UpdateBanner(update: update)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.updater.available)
        .navigationTitle(windowTitle)
    }

    private var windowTitle: String {
        switch model.route {
        case .welcome:
            return "Differentialis"
        case .repository:
            return model.repoName.isEmpty ? "Differentialis" : model.repoName
        case .comparison(let id):
            return model.comparison(id)?.title ?? "Differentialis"
        case .changeset(let id):
            return model.changeset(id)?.title ?? "Differentialis"
        case .fileHistory(let id):
            return model.fileHistory(id)?.title ?? "Differentialis"
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.route {
        case .welcome:
            WelcomeView()
        case .repository:
            if let repo = model.repo {
                // Keyed to the repository path so switching repos resets view-local commit/file
                // lists and filters instead of showing the previous repo's files against the new one.
                RepositoryView(repo: repo)
                    .id(repo.url.path)
            } else {
                WelcomeView()
            }
        case .comparison(let id):
            if let comparison = model.comparison(id) {
                // .id keys the subtree to the comparison so switching tabs fully resets child state
                // (scroll position, selection, stale content) instead of reusing the prior view.
                ComparisonDetailView(comparison: comparison)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if comparison.waitToken != nil {
                            CommandLineWaitBanner(comparison: comparison)
                        }
                    }
                    .environment(\.changesetRevision, model.trustRevision)
                    .id(comparison.id)
            } else {
                WelcomeView()
            }
        case .changeset(let id):
            if let changeset = model.changeset(id) {
                ChangesetDetailView(changeset: changeset)
                    .id(changeset.id)
            } else {
                WelcomeView()
            }
        case .fileHistory(let id):
            if let history = model.fileHistory(id) {
                FileHistoryView(history: history)
                    .id(history.id)
            } else {
                WelcomeView()
            }
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.route }, set: { if let r = $0 { model.route = r } })) {
            Label("Welcome", systemImage: "sparkles")
                .tag(AppModel.Route.welcome)

            Section {
                ForEach(model.projects.projects) { project in
                    ProjectRow(project: project)
                    ForEach(openChangesets(for: project)) { changeset in
                        changesetRow(changeset)
                            .padding(.leading, 14)
                    }
                    ForEach(openFileHistories(for: project)) { history in
                        fileHistoryRow(history)
                            .padding(.leading, 14)
                    }
                    ForEach(savedComparisons(for: project)) { saved in
                        SavedComparisonRow(saved: saved)
                            .padding(.leading, 14)
                    }
                }
                Button {
                    model.chooseFiles(mode: .repository)
                } label: {
                    Label("Open Repository…", systemImage: "plus.circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } header: {
                Text("Projects")
            }

            if !model.comparisons.isEmpty || !model.orphanChangesets.isEmpty || !model.orphanFileHistories.isEmpty {
                Section {
                    ForEach(model.comparisons) { comparison in
                        Label(comparison.title, systemImage: comparison.symbol)
                            .lineLimit(1)
                            .closableSidebarRow { model.closeComparison(comparison.id) }
                            .tag(AppModel.Route.comparison(comparison.id))
                            .contextMenu {
                                Button("Close", role: .destructive) { model.closeComparison(comparison.id) }
                                closeAllButton
                            }
                    }
                    ForEach(model.orphanChangesets) { changeset in
                        changesetRow(changeset, inOpenSection: true)
                    }
                    ForEach(model.orphanFileHistories) { history in
                        fileHistoryRow(history, inOpenSection: true)
                    }
                } header: {
                    Text("Open")
                        .contextMenu { closeAllButton }
                }
            }

            if !orphanedSaved.isEmpty {
                Section("Saved Comparisons") {
                    ForEach(orphanedSaved) { saved in
                        SavedComparisonRow(saved: saved)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.canvasTop)
    }

    private func changesetRow(_ changeset: OpenChangeset, inOpenSection: Bool = false) -> some View {
        Label {
            Text(changeset.title).lineLimit(1)
        } icon: {
            Image(systemName: "square.stack.3d.up")
        }
        .closableSidebarRow { model.closeChangeset(changeset.id) }
        .tag(AppModel.Route.changeset(changeset.id))
        .contextMenu {
            Button("Close", role: .destructive) { model.closeChangeset(changeset.id) }
            if inOpenSection { closeAllButton }
        }
    }

    private func fileHistoryRow(_ history: OpenFileHistory, inOpenSection: Bool = false) -> some View {
        Label {
            Text(history.title).lineLimit(1)
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .help(history.target.path)
        .closableSidebarRow { model.closeFileHistory(history.id) }
        .tag(AppModel.Route.fileHistory(history.id))
        .contextMenu {
            Button("Close", role: .destructive) { model.closeFileHistory(history.id) }
            if inOpenSection { closeAllButton }
        }
    }

    /// Closes everything in the Open section. An unsaved merge still asks first.
    private var closeAllButton: some View {
        Button("Close All", role: .destructive) { model.closeAllOpenItems() }
    }

    /// Open changesets nested under the project they belong to.
    private func openChangesets(for project: RecentProject) -> [OpenChangeset] {
        model.changesets.filter { $0.repoPath == project.path }
    }

    /// Open file histories nested under the project they belong to, after its changesets.
    private func openFileHistories(for project: RecentProject) -> [OpenFileHistory] {
        model.fileHistories.filter { $0.repoPath == project.path }
    }

    /// Saved comparisons that belong to a project in the Projects list, shown nested
    /// under that project's row.
    private func savedComparisons(for project: RecentProject) -> [SavedComparison] {
        model.store.saved.filter { $0.repoPath == project.path }
    }

    /// Saved comparisons whose repository is no longer in the Projects list.
    private var orphanedSaved: [SavedComparison] {
        let projectPaths = Set(model.projects.projects.map(\.path))
        return model.store.saved.filter { !projectPaths.contains($0.repoPath) }
    }
}

struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: RecentProject

    private var isOpen: Bool { model.route == .repository && model.openRepoPath == project.path }

    var body: some View {
        Button {
            model.openProject(project)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(project.parentPath).font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            } icon: {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(isOpen ? Theme.brand : .secondary)
            }
        }
        .buttonStyle(.plain)
        .listRowBackground(isOpen ? Theme.brand.opacity(0.16) : Color.clear)
        .contextMenu {
            Button("Open") { model.openProject(project) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
            Button("Remove from List", role: .destructive) { model.projects.remove(project) }
        }
    }
}

struct SavedComparisonRow: View {
    @Environment(AppModel.self) private var model
    let saved: SavedComparison
    @State private var renaming = false
    @State private var draftName = ""

    var body: some View {
        Button {
            model.openSaved(saved)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(saved.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(saved.sidesLabel(refs: saved.repoPath == model.openRepoPath ? model.repoRefs : []))
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            } icon: {
                Image(systemName: "bookmark.fill").foregroundStyle(Theme.brand)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open") { model.openSaved(saved) }
            Button("Rename…") { draftName = saved.name; renaming = true }
            Button("Delete", role: .destructive) { model.store.remove(saved) }
        }
        .alert("Rename comparison", isPresented: $renaming) {
            TextField("Name", text: $draftName)
            Button("Save") { model.store.rename(saved, to: draftName) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

extension View {
    /// Adds a ✕ button that appears while the pointer is over an open sidebar row, plus a
    /// VoiceOver Close action (the button itself is hidden from it). ⌘W closes the selected row.
    func closableSidebarRow(close: @escaping () -> Void) -> some View {
        modifier(ClosableSidebarRow(close: close))
    }
}

private struct ClosableSidebarRow: ViewModifier {
    let close: () -> Void
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            // An overlay, laid out only while hovering, so titles use the full row width otherwise.
            .overlay(alignment: .trailing) {
                if hovering {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                            .background(.regularMaterial, in: .circle)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                    // Keyboard users have ⌘W and the context menu; VoiceOver the Close action.
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Close", close)
    }
}

/// Reports the NSWindow this view is hosted in once it is attached to one.
private struct HostingWindowReader: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowReportingView(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowReportingView: NSView {
        let onWindow: @MainActor (NSWindow) -> Void

        init(onWindow: @escaping @MainActor (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}

/// ⌘= as a second Zoom In / Increase Font Size shortcut. The View menu item is ⌘+, which on
/// keyboards where + needs Shift (US) only matches ⇧⌘=, and a menu item holds one shortcut. This
/// invisible view carries the unshifted one for its window. It isn't a hidden SwiftUI button: that
/// one's shortcut kept running the action from when the window opened, before any comparison had
/// published its commands, so ⌘= over an image sized the code font.
private struct ZoomInEqualsShortcut: NSViewRepresentable {
    @FocusedValue(\.diffCommands) private var diff

    func makeNSView(context: Context) -> ZoomInEqualsView { ZoomInEqualsView() }
    func updateNSView(_ nsView: ZoomInEqualsView, context: Context) { nsView.commands = diff }
}

final class ZoomInEqualsView: NSView {
    var commands: DiffCommandActions?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // `characters` is what the layout types with ⌘ held, which is what menus match too.
        guard event.type == .keyDown, event.characters == "=",
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        ZoomCommand.zoomIn(commands)
        return true
    }
}
