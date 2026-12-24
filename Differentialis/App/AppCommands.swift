import SwiftUI
import AppKit

/// Actions the currently-active comparison view publishes to the menu bar so
/// that menu commands (and their keyboard shortcuts) act on the focused window.
struct DiffCommandActions {
    var nextChange: (() -> Void)? = nil
    var prevChange: (() -> Void)? = nil
    var toggleLayout: (() -> Void)? = nil
    /// View ▸ Expand All / Collapse All: unfold or fold every run of unchanged lines.
    var expandAllGaps: (() -> Void)? = nil
    var collapseAllGaps: (() -> Void)? = nil
    var setImageMode: ((Int) -> Void)? = nil
    var swapAB: (() -> Void)? = nil
    var refresh: (() -> Void)? = nil
    /// View ▸ Copy Change to A / B (⌥⌘← / ⌥⌘→): Paste Text's selected change, or a file
    /// diff's current change into an editable file.
    var copyChangeToA: (() -> Void)? = nil
    var copyChangeToB: (() -> Void)? = nil
    /// Find in the focused diff or merge. When nil and `findInTextView` is set, the Find menu goes
    /// to the focused text view's own find bar instead (the pasted-text editors).
    var find: (() -> Void)? = nil
    var findNext: (() -> Void)? = nil
    var findPrevious: (() -> Void)? = nil
    var goToLine: (() -> Void)? = nil
    /// Edit ▸ Copy as Patch: the whole two-way text comparison as a unified diff.
    var copyPatch: (() -> Void)? = nil
    /// Edit ▸ Copy Current Change as Patch: only the hunk holding the change ⌘] / ⌘[ landed on.
    var copyChangeAsPatch: (() -> Void)? = nil
    /// File ▸ Export ▸ Unified Diff…: the whole comparison as a unified diff, through a save panel.
    var exportPatch: (() -> Void)? = nil
    /// The view's Find runs in a text view's own find bar (merge Result, pasted-text editors), so
    /// the text-editor-only Find items (Replace, Use Selection, Jump to Selection) are available.
    /// Views that publish neither this nor `find` (Welcome, images, folders, binary) get the whole
    /// Find menu disabled.
    var findInTextView = false
    /// Runs a text-finder action (Replace, Use Selection) in the view's own text view, so they work
    /// even while focus sits outside it (merge Result: on its toolbar). Nil sends the action to
    /// the first responder instead (the pasted-text editors, where the focused one is meant).
    var textFinder: ((NSTextFinder.Action) -> Void)? = nil
    /// Jump to Selection in the view's own text view; nil sends it to the first responder.
    var jumpToSelection: (() -> Void)? = nil
    /// File ▸ Save (⌘S): the merge's own Save, or a text diff's edited files.
    var save: (() -> Void)? = nil
    /// View ▸ Resolve Conflict (⌃⌘1…⌃⌘5): a choice on the merge stop ⌘] / ⌘[ last moved to.
    var chooseMergeSource: ((MergeResolution) -> Void)? = nil
    /// The choices that stop offers; the others are disabled.
    var mergeSourceChoices: Set<MergeResolution> = []
    /// View ▸ Zoom In / Out / Actual Size for a view with its own zoom (images). Nil keeps ⌘+, ⌘−
    /// and ⌘0 on the code font size.
    var zoomIn: (() -> Void)? = nil
    var zoomOut: (() -> Void)? = nil
    var resetZoom: (() -> Void)? = nil

    /// Find, Find Next, and Find Previous: the view's own Find, or a text view's find bar.
    /// Off with no focused view publishing either (Welcome, images, folders, binary).
    static func findEnabled(_ actions: DiffCommandActions?) -> Bool {
        actions?.find != nil || textFinderItemsEnabled(actions)
    }

    /// Replace, Use Selection, and Jump to Selection need a text view, so they're on only where the
    /// focused view's Find runs in one (merge Result, pasted-text editors, Settings' patterns).
    static func textFinderItemsEnabled(_ actions: DiffCommandActions?) -> Bool {
        actions?.findInTextView == true
    }
}

/// The View menu's zoom items, shared with the hidden ⌘= alias in `RootView`.
@MainActor
enum ZoomCommand {
    static func zoomIn(_ diff: DiffCommandActions?) {
        if let zoomIn = diff?.zoomIn { zoomIn() } else { ThemeManager.shared.adjustFontSize(by: 1) }
    }

    static func zoomOut(_ diff: DiffCommandActions?) {
        if let zoomOut = diff?.zoomOut { zoomOut() } else { ThemeManager.shared.adjustFontSize(by: -1) }
    }

    static func reset(_ diff: DiffCommandActions?) {
        if let reset = diff?.resetZoom { reset() } else { ThemeManager.shared.resetFontSize() }
    }
}

/// File ▸ Close Comparison (⌘W) and Close Window (⇧⌘W). The app is one window whose sidebar rows
/// act as tabs, so ⌘W closes the selected comparison or changeset, as it would a tab, and only
/// closes the window where there is nothing to close (Welcome, a repository) or when another
/// window (Settings, a Sparkle update window) is in front.
@MainActor
enum CloseCommand {
    static func closeItem(_ model: AppModel) {
        // A popover's window (a picker with a text field) is key but isn't the one to close.
        guard let window = NSApp.keyWindow.map({ $0.parent ?? $0 }) else { return }
        // A sheet (Keyboard Shortcuts, a rename) isn't closed with ⌘W, and nothing behind it should be.
        guard window.sheetParent == nil else {
            NSSound.beep()
            return
        }
        if window === model.mainWindow {
            switch model.closeCurrentItem() {
            case .closed, .cancelled: return
            case .nothingToClose: break
            }
        }
        window.performClose(nil)
    }

    static func closeWindow() {
        guard let window = NSApp.keyWindow.map({ $0.parent ?? $0 }) else { return }
        guard window.sheetParent == nil else {
            NSSound.beep()
            return
        }
        window.performClose(nil)
    }
}

/// Refreshes the open changeset, repository or folder comparison a diff sits in, so ⌘R there
/// re-reads the file list (and, for a repository, its history) rather than only the open file. Equatable by target,
/// so passing it down the environment doesn't invalidate the open diff on every body pass.
struct ChangesetRefreshAction: Equatable {
    private enum Target {
        case changeset(UUID, AppModel)
        case repository(RefreshRequests)
        case folder(RefreshRequests)
    }

    private let target: Target

    /// One open changeset's file list (`ChangesetDetailView`).
    init(changesetID: UUID, model: AppModel) {
        target = .changeset(changesetID, model)
    }

    /// A repository's history and working files (`RepositoryView`, which watches `requests`).
    init(repository requests: RefreshRequests) {
        target = .repository(requests)
    }

    /// A folder comparison's file list (`FolderComparisonView`, which watches `requests`).
    init(folder requests: RefreshRequests) {
        target = .folder(requests)
    }

    /// Whether a change to the open file on disk (another app's, or a save here) goes through this
    /// refresh too. A folder comparison watches its folders itself, so there the open file only
    /// reloads itself; asking for a refresh as well would scan both folders twice.
    var coversDiskChanges: Bool {
        if case .folder = target { return false }
        return true
    }

    /// Whether a save here goes through this refresh. With Refresh Automatically off a folder
    /// comparison isn't watching either, and its row and reviewed mark would still describe the file
    /// as it was.
    func coversSaves(autoRefresh: Bool) -> Bool { coversDiskChanges || !autoRefresh }

    @MainActor func callAsFunction() {
        switch target {
        case .changeset(let id, let model): Task { await model.refreshChangeset(id) }
        case .repository(let requests), .folder(let requests): requests.request()
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.target, rhs.target) {
        case let (.changeset(lhsID, lhsModel), .changeset(rhsID, rhsModel)):
            return lhsID == rhsID && lhsModel === rhsModel
        case let (.repository(lhsRequests), .repository(rhsRequests)),
             let (.folder(lhsRequests), .folder(rhsRequests)):
            return lhsRequests === rhsRequests
        default:
            return false
        }
    }
}

/// Counts refresh requests for a view that owns the refresh (`RepositoryView`,
/// `FolderComparisonView`), so views deep
/// inside it can ask for one through `ChangesetRefreshAction` without holding a closure.
@MainActor @Observable
final class RefreshRequests {
    private(set) var count = 0

    func request() { count &+= 1 }
}

extension EnvironmentValues {
    /// Set by an open changeset (`ChangesetDetailView`), repository (`RepositoryView`), file history
    /// (`FileHistoryView`), or folder comparison (`FolderComparisonView`). Views inside it route Refresh (⌘R) here, so ⌘R re-reads the file list too, not just the open file.
    @Entry var changesetRefresh: ChangesetRefreshAction? = nil
    /// Counts an open changeset's refreshes. Comparison views fold it into their load key, so each
    /// refresh also reloads the open file in place (as its own ⌘R would). Set by `ChangesetDetailView`,
    /// `RepositoryView`, `FileHistoryView`, and `FolderComparisonView`.
    @Entry var changesetRevision = 0
}

/// Reviewed marks in the changed-file list on screen. Published by the view that owns the list, apart
/// from `DiffCommandActions`, which the open file's diff publishes.
struct ReviewCommandActions {
    /// The open file; nil when it can't be marked.
    var current: RowReview?
    /// Nil when no other file is left to review.
    var selectNextUnreviewed: (() -> Void)?
}

struct ReviewCommandsKey: FocusedValueKey {
    typealias Value = ReviewCommandActions
}

struct DiffCommandsKey: FocusedValueKey {
    typealias Value = DiffCommandActions
}

/// True while the main window's scene is focused (set by `RootView`); nil while Settings is.
struct MainWindowFocusedKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var diffCommands: DiffCommandActions? {
        get { self[DiffCommandsKey.self] }
        set { self[DiffCommandsKey.self] = newValue }
    }

    var reviewCommands: ReviewCommandActions? {
        get { self[ReviewCommandsKey.self] }
        set { self[ReviewCommandsKey.self] = newValue }
    }

    var mainWindowFocused: Bool? {
        get { self[MainWindowFocusedKey.self] }
        set { self[MainWindowFocusedKey.self] = newValue }
    }
}

/// The app's View and Help menus. Navigation/mode items are enabled only when
/// the focused comparison exposes the matching action.
struct AppMenuCommands: Commands {
    let model: AppModel
    @FocusedValue(\.diffCommands) private var diff
    @FocusedValue(\.reviewCommands) private var review
    @FocusedValue(\.mainWindowFocused) private var mainWindowFocused
    @AppStorage(MergeNavigation.autoAdvanceKey) private var mergeAutoAdvance = false
    @AppStorage(MergeNavigation.showBaseKey) private var mergeShowBase = false

    private var textFinderItemsEnabled: Bool { DiffCommandActions.textFinderItemsEnabled(diff) }
    private var findEnabled: Bool { DiffCommandActions.findEnabled(diff) }

    private func sendTextFinder(_ action: NSTextFinder.Action) {
        if let textFinder = diff?.textFinder { textFinder(action) } else { TextFinderCommand.send(action) }
    }

    private var closeTitle: String {
        guard closesItem else { return "Close" }
        if case .changeset = model.route { return "Close Changeset" }
        if case .fileHistory = model.route { return "Close File History" }
        return "Close Comparison"
    }

    /// Whether ⌘W closes a sidebar item (the routed comparison or changeset) rather than a window.
    private var closesItem: Bool {
        guard mainWindowFocused == true else { return false }
        return switch model.route {
        case .comparison(let id): model.comparison(id) != nil
        case .changeset(let id): model.changeset(id) != nil
        case .fileHistory(let id): model.fileHistory(id) != nil
        case .welcome, .repository: false
        }
    }

    var body: some Commands {
        // Replaces the standard File ▸ Close (⌘W), which would close the whole window: ⌘W closes the
        // selected comparison instead, like a tab, and Close Window moves to ⇧⌘W.
        CommandGroup(replacing: .saveItem) {
            Button(closeTitle) { CloseCommand.closeItem(model) }
                .keyboardShortcut("w", modifiers: .command)
            Button("Close Window") { CloseCommand.closeWindow() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
        }

        // A non-document app has no Save of its own; this one saves the focused merge, or the files
        // a text diff has edited. After the Close items above, which come first on macOS.
        CommandGroup(after: .saveItem) {
            Button("Save") { diff?.save?() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(diff?.save == nil)
        }

        CommandGroup(after: .saveItem) {
            Menu("Export") {
                Button("Unified Diff…") { diff?.exportPatch?() }
                    .disabled(diff?.exportPatch == nil)
            }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy as Patch") { diff?.copyPatch?() }
                .disabled(diff?.copyPatch == nil)
            Button("Copy Current Change as Patch") { diff?.copyChangeAsPatch?() }
                .disabled(diff?.copyChangeAsPatch == nil)
        }

        CommandGroup(after: .sidebar) {
            Button("Go to Welcome") { model.route = .welcome }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Button("Refresh") { diff?.refresh?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(diff?.refresh == nil)
            Divider()
            Button("Next Change") { diff?.nextChange?() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(diff?.nextChange == nil)
            Button("Previous Change") { diff?.prevChange?() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(diff?.prevChange == nil)
            Button("Next Unreviewed File") { review?.selectNextUnreviewed?() }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(review?.selectNextUnreviewed == nil)
            Button(review?.current?.menuTitle ?? "Mark as Reviewed") { review?.current?.toggle() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(review?.current == nil)
            Button("Go to Line…") { diff?.goToLine?() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(diff?.goToLine == nil)
            // ⌃⌘, not bare digits: menu key equivalents would take the keys from text fields.
            Menu("Resolve Conflict") {
                ForEach(Array(MergeResolution.choices.enumerated()), id: \.element) { index, source in
                    Button("Take \(source.choiceTitle)") { diff?.chooseMergeSource?(source) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))),
                                          modifiers: [.control, .command])
                        .disabled(diff?.chooseMergeSource == nil
                                  || diff?.mergeSourceChoices.contains(source) != true)
                }
                Divider()
                Toggle("Advance to Next Conflict After Choosing", isOn: $mergeAutoAdvance)
                Toggle("Show Base", isOn: $mergeShowBase)
            }
            Button("Copy Change to B") { diff?.copyChangeToB?() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(diff?.copyChangeToB == nil)
            Button("Copy Change to A") { diff?.copyChangeToA?() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(diff?.copyChangeToA == nil)
            Button("Toggle Split / Unified") { diff?.toggleLayout?() }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(diff?.toggleLayout == nil)
            // App-wide, like the Tab Width setting: it applies to every text diff and paste editor.
            Toggle("Show Invisibles", isOn: Bindable(ThemeManager.shared).showInvisibles)
                .keyboardShortcut("i", modifiers: [.command, .shift])
            // ⌥⌘L, not ⌥⌘W: that is macOS's Close All.
            Toggle("Wrap Lines", isOn: Bindable(ThemeManager.shared).wrapLines)
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Expand All Unchanged Lines") { diff?.expandAllGaps?() }
                .disabled(diff?.expandAllGaps == nil)
            Button("Collapse All Unchanged Lines") { diff?.collapseAllGaps?() }
                .disabled(diff?.collapseAllGaps == nil)
            Divider()
            Button("Image: Two-Up") { diff?.setImageMode?(1) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(diff?.setImageMode == nil)
            Button("Image: One-Up") { diff?.setImageMode?(2) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(diff?.setImageMode == nil)
            Button("Image: Split") { diff?.setImageMode?(3) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(diff?.setImageMode == nil)
            Button("Image: Difference") { diff?.setImageMode?(4) }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(diff?.setImageMode == nil)
            Button("Swap A / B Side") { diff?.swapAB?() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(diff?.swapAB == nil)
            Divider()
            // An image zooms itself; everywhere else these size the code font. ⌘= (unshifted, on
            // keyboards where + needs Shift) is a hidden alias in RootView.
            let zoomsView = diff?.zoomIn != nil
            Button(zoomsView ? "Zoom In" : "Increase Font Size") { ZoomCommand.zoomIn(diff) }
                .keyboardShortcut("+", modifiers: .command)
            Button(zoomsView ? "Zoom Out" : "Decrease Font Size") { ZoomCommand.zoomOut(diff) }
                .keyboardShortcut("-", modifiers: .command)
            Button(zoomsView ? "Zoom to Fit" : "Reset Font Size") { ZoomCommand.reset(diff) }
                .keyboardShortcut("0", modifiers: .command)
        }

        // Replaces the standard Find submenu so ⌘F, ⌘G, and ⇧⌘G reach the diff and merge views,
        // which aren't text views. Without a Find of their own, each item goes to the focused text
        // view's find bar, as the standard menu would.
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                Button("Find…") {
                    if let find = diff?.find { find() } else { TextFinderCommand.send(.showFindInterface) }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!findEnabled)
                Button("Find and Replace…") { sendTextFinder(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(!textFinderItemsEnabled)
                Button("Find Next") {
                    if let next = diff?.findNext { next() } else { TextFinderCommand.send(.nextMatch) }
                }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!findEnabled)
                Button("Find Previous") {
                    if let previous = diff?.findPrevious { previous() } else { TextFinderCommand.send(.previousMatch) }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!findEnabled)
                // Diff rows are SwiftUI text, whose selection can't be read, so this is for the
                // text editors; the diff Find bar shares the system find pasteboard instead.
                Button("Use Selection for Find") { sendTextFinder(.setSearchString) }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!textFinderItemsEnabled)
                Button("Jump to Selection") {
                    if let jump = diff?.jumpToSelection {
                        jump()
                    } else {
                        _ = NSApp.sendAction(#selector(NSTextView.centerSelectionInVisibleArea(_:)), to: nil, from: nil)
                    }
                }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(!textFinderItemsEnabled)
            }
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { model.showShortcuts = true }
                .keyboardShortcut("/", modifiers: .command)
            Divider()
            Button("Changelog") {
                NSWorkspace.shared.open(URL(string: "https://github.com/yennster/differentialis/blob/main/CHANGELOG.md")!)
            }
            Button("Differentialis on GitHub") {
                NSWorkspace.shared.open(URL(string: "https://github.com/yennster/differentialis")!)
            }
            Button("Visit differentialis.app") {
                NSWorkspace.shared.open(URL(string: "https://www.differentialis.app")!)
            }
        }
    }
}
