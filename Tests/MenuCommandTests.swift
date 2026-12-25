import Testing
import AppKit
@testable import Differentialis

@Suite("Menu command routing")
@MainActor
struct MenuCommandTests {
    /// ⌘+ / ⌘− / ⌘0 on a view with its own zoom (images) run that zoom and leave the code font alone.
    @Test func zoomCommandsUseTheViewsZoom() {
        let manager = ThemeManager.shared
        let originalFont = manager.codeFontSize
        defer { manager.codeFontSize = originalFont }
        manager.setFontSize(14)

        let zoom = ZoomPanState()
        let actions = DiffCommandActions(zoomIn: { zoom.zoom(by: 1.25) },
                                         zoomOut: { zoom.zoom(by: 0.8) },
                                         resetZoom: { zoom.reset() })
        ZoomCommand.zoomIn(actions)
        #expect(zoom.scale == 1.25)
        ZoomCommand.zoomIn(actions)
        ZoomCommand.zoomOut(actions)
        #expect(abs(zoom.scale - 1.25) < 0.0001)
        zoom.offset = CGSize(width: 10, height: 4)
        ZoomCommand.reset(actions)
        #expect(zoom.scale == 1)
        #expect(zoom.offset == .zero)
        #expect(manager.codeFontSize == 14)
    }

    /// Without a view zoom (text, merge, or nothing focused) the same commands size the code font.
    @Test func zoomCommandsFallBackToFontSize() {
        let manager = ThemeManager.shared
        let originalFont = manager.codeFontSize
        defer { manager.codeFontSize = originalFont }
        manager.setFontSize(14)

        ZoomCommand.zoomIn(DiffCommandActions(refresh: {}))
        #expect(manager.codeFontSize == 15)
        ZoomCommand.zoomOut(nil)
        ZoomCommand.zoomOut(nil)
        #expect(manager.codeFontSize == 13)
        ZoomCommand.reset(nil)
        #expect(manager.codeFontSize == ThemeManager.defaultFontSize)
    }

    private func keyDown(_ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 24))
    }

    /// ⌘= runs the commands the view holds when it's pressed, not its first ones (#204). SwiftUI
    /// handing them over (`updateNSView`) isn't covered here; it was checked in the running app.
    @Test func zoomInEqualsFollowsTheCurrentCommands() throws {
        let manager = ThemeManager.shared
        let originalFont = manager.codeFontSize
        defer { manager.codeFontSize = originalFont }
        manager.setFontSize(14)
        let equals = try keyDown("=", .command)
        let content = NSView()
        let view = ZoomInEqualsView()
        content.addSubview(view)

        #expect(content.performKeyEquivalent(with: equals))
        #expect(manager.codeFontSize == 15)

        let zoom = ZoomPanState()
        view.commands = DiffCommandActions(zoomIn: { zoom.zoom(by: 1.25) })
        #expect(content.performKeyEquivalent(with: equals))
        #expect(zoom.scale == 1.25)
        #expect(manager.codeFontSize == 15)

        view.commands = DiffCommandActions(refresh: {})
        #expect(content.performKeyEquivalent(with: equals))
        #expect(zoom.scale == 1.25)
        #expect(manager.codeFontSize == 16)
    }

    /// Only ⌘= itself (Caps Lock or not): ⇧⌘= is the menu's ⌘+, and other keys pass through.
    @Test func zoomInEqualsIgnoresOtherKeys() throws {
        var count = 0
        let view = ZoomInEqualsView()
        view.commands = DiffCommandActions(zoomIn: { count += 1 })
        #expect(view.performKeyEquivalent(with: try keyDown("=", [.command, .capsLock])))
        #expect(count == 1)
        #expect(!view.performKeyEquivalent(with: try keyDown("+", [.command, .shift])))
        #expect(!view.performKeyEquivalent(with: try keyDown("=", [.command, .shift])))
        #expect(!view.performKeyEquivalent(with: try keyDown("=", [.command, .option])))
        #expect(!view.performKeyEquivalent(with: try keyDown("=", [])))
        #expect(!view.performKeyEquivalent(with: try keyDown("-", .command)))
        #expect(count == 1)
    }

    /// A diff inside a repository routes ⌘R to the repository, which watches the request count.
    @Test func repositoryRefreshActionRequestsARefresh() {
        let requests = RefreshRequests()
        let action = ChangesetRefreshAction(repository: requests)
        #expect(requests.count == 0)
        action()
        action()
        #expect(requests.count == 2)
    }

    /// Equal by target, so the environment value doesn't change (and invalidate the open diff) on
    /// every body pass.
    @Test func repositoryRefreshActionEquality() {
        let requests = RefreshRequests()
        #expect(ChangesetRefreshAction(repository: requests) == ChangesetRefreshAction(repository: requests))
        #expect(ChangesetRefreshAction(repository: requests) != ChangesetRefreshAction(repository: RefreshRequests()))
    }

    /// ⌘R in a folder comparison's open file rescans the folders; a change on disk doesn't ask for
    /// that, since the folder comparison is already watching.
    @Test func folderRefreshActionRequestsAScan() {
        let requests = RefreshRequests()
        let action = ChangesetRefreshAction(folder: requests)
        action()
        #expect(requests.count == 1)
        #expect(!action.coversDiskChanges)
        #expect(ChangesetRefreshAction(repository: requests).coversDiskChanges)
        #expect(action == ChangesetRefreshAction(folder: requests))
        #expect(action != ChangesetRefreshAction(repository: requests))
    }

    /// Welcome publishes nothing; images, folders, and binary publish actions without Find. The
    /// Find menu was enabled (and did nothing) on all of them.
    @Test func findMenuIsOffWithoutFind() {
        #expect(!DiffCommandActions.findEnabled(nil))
        #expect(!DiffCommandActions.textFinderItemsEnabled(nil))
        let image = DiffCommandActions(setImageMode: { _ in }, refresh: {}, zoomIn: {})
        #expect(!DiffCommandActions.findEnabled(image))
        #expect(!DiffCommandActions.textFinderItemsEnabled(image))
    }

    /// A diff or merge Review has its own Find bar: Find is on, the text-editor items aren't.
    @Test func findMenuInADiff() {
        let diff = DiffCommandActions(find: {}, findNext: {}, findPrevious: {})
        #expect(DiffCommandActions.findEnabled(diff))
        #expect(!DiffCommandActions.textFinderItemsEnabled(diff))
    }

    /// Text editors (pasted text, merge Result): every Find item is on.
    @Test func findMenuInATextEditor() {
        let editor = DiffCommandActions(findInTextView: true)
        #expect(DiffCommandActions.findEnabled(editor))
        #expect(DiffCommandActions.textFinderItemsEnabled(editor))
    }
}
