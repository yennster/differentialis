import SwiftUI
import AppKit

@main
struct DifferentialisApp: App {
    @State private var model = AppModel()
    @State private var commandLineTool = CommandLineToolMenuState()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // Paths given as launch arguments are the app's to open (`AppModel.openFromLaunchArguments`).
        // AppKit otherwise takes them for documents to open and skips the main window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        // Applies the persisted appearance (via NSApp.appearance) before any window appears,
        // so AppKit-hosted chrome — popovers, menus, alerts — matches from the first frame.
        _ = ThemeManager.shared
    }

    var body: some Scene {
        // Single-window scene: AppModel owns one active route, alerts, and sheets, so a second
        // window would mirror the same state and duplicate dialogs.
        Window("Differentialis", id: RootView.windowID) {
            RootView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    model.updater.checkForUpdates()
                }
                .disabled(!model.updater.canCheckForUpdates)

                switch commandLineTool.status {
                case .notInstalled, .foreign:
                    // A foreign file at the path is never offered for removal; installing over it
                    // asks first.
                    Button("Install Command Line Tool…") { commandLineTool.install() }
                case .outdated:
                    Button("Update Command Line Tool…") { commandLineTool.install() }
                    Button("Uninstall Command Line Tool…") { commandLineTool.uninstall() }
                case .current:
                    Button("Uninstall Command Line Tool…") { commandLineTool.uninstall() }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Text Comparison…") { model.chooseFiles(mode: .text) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Pasted Text Comparison") { model.newPastedTextComparison() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Image Comparison…") { model.chooseFiles(mode: .image) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Folder Comparison…") { model.chooseFiles(mode: .folder) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("New 3-Way Merge…") { model.chooseFiles(mode: .merge) }
                Divider()
                Button("Open Repository…") { model.chooseFiles(mode: .repository) }
                    .keyboardShortcut("o", modifiers: .command)
            }
            AppMenuCommands(model: model)
        }

        // Adds "Settings…" (⌘,) to the application menu.
        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Handles the `open` Apple Event delivered by `open -a Differentialis <path>` and by Finder
/// "Open With…". LaunchServices only routes document types the app claims (see Info.plist
/// `CFBundleDocumentTypes`); without that, folder/repo args against an already-running app are
/// rejected before reaching here. Routes the URLs into the shared `AppModel.open(urls:)`.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { await AppModel.shared?.open(urls: urls) }
    }

    /// Reopen the main window from the Dock even when the Settings window is open (otherwise
    /// AppKit sees `hasVisibleWindows == true` and does nothing while `--wait` stays open).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let hasVisibleMain = sender.windows.contains {
            $0.isVisible && $0.canBecomeMain && $0.identifier?.rawValue.contains("Settings") != true
        }
        // Before any RootView has appeared there is no `showMainWindow` yet: let AppKit/SwiftUI
        // do its default reopen instead of swallowing the Dock click.
        guard !hasVisibleMain, let show = AppModel.shared?.showMainWindow else { return true }
        show()
        return false
    }

    /// Unsaved 3-way merge work and file edits live only in memory, so ask before quitting
    /// throws them away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModel.shared else { return .terminateNow }
        let merges = model.mergesWithUnsavedChanges
        let files = model.fileEdits.dirtyBuffers
        let count = merges.count + files.count
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if count == 1 {
            let name = merges.first?.title ?? files.first?.url.lastPathComponent ?? ""
            alert.messageText = "“\(name)” has unsaved changes"
        } else if files.isEmpty {
            alert.messageText = "\(count) merges have unsaved changes"
        } else if merges.isEmpty {
            alert.messageText = "\(count) files have unsaved changes"
        } else {
            alert.messageText = "\(count) merges and files have unsaved changes"
        }
        switch (merges.isEmpty, files.isEmpty) {
        case (false, true):
            alert.informativeText = "If you quit now, your conflict choices and Result edits will be lost."
        case (true, false):
            alert.informativeText = "If you quit now, the changes you copied into these files will be lost."
        default:
            alert.informativeText = "If you quit now, your conflict choices, Result edits, and copied changes will be lost."
        }
        // Edited files may not be on screen anywhere (another repository, a file gone from a
        // changeset's list), so offer to save them here. Merges have their own save flow.
        let offersSave = merges.isEmpty
        if offersSave { alert.addButton(withTitle: files.count == 1 ? "Save and Quit" : "Save All and Quit") }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        let response = alert.runModal()
        let save = NSApplication.ModalResponse.alertFirstButtonReturn
        let quit: NSApplication.ModalResponse = offersSave ? .alertThirdButtonReturn : .alertSecondButtonReturn
        if offersSave && response == save {
            return model.fileEdits.saveInteractively(files) ? .terminateNow : .terminateCancel
        }
        guard response == quit else {
            if let first = merges.first { model.route = .comparison(first.id) }
            return .terminateCancel
        }
        return .terminateNow
    }

    /// Closing the single main window leaves the app running (menu bar, Dock reopen, and pending
    /// `--wait` launchers all rely on it), rather than depending on the Settings scene to keep a
    /// lone `Window` scene from quitting the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A launcher still waiting on `--wait` would otherwise block git until it noticed the app is gone.
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared?.finishAllWaits()
        GitRuns.shared.end()
    }
}
