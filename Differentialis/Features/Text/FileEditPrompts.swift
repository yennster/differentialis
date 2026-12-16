import AppKit

/// The save and discard prompts for edited files. They live with the view layer because they run
/// AppKit alerts; `AppModel` uses them when closing a comparison or changeset, and the text diff
/// for Save (⌘S) and Refresh.
@MainActor
extension FileEditStore {
    enum DiscardReason { case reload, close(title: String) }

    /// Asks before an action that would throw away unsaved edits to `buffers`. Returns true when
    /// the action may go ahead: nothing was unsaved, the user saved, or chose not to save (which
    /// drops the edits).
    func confirmDiscarding(_ buffers: [FileEditBuffer], before reason: DiscardReason) -> Bool {
        let unsaved = buffers.filter { $0.isDirty }
        guard let first = unsaved.first else { return true }
        let names = unsaved.count == 1 ? "“\(first.url.lastPathComponent)”" : "\(unsaved.count) edited files"
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch reason {
        case .reload:
            alert.messageText = "Save \(names) before reloading?"
            alert.informativeText = "Reloading reads the files again and discards your copied changes."
        case .close(let title):
            alert.messageText = unsaved.count == 1
                ? "Save changes to \(names) before closing “\(title)”?"
                : "Save \(names) before closing “\(title)”?"
            alert.informativeText = "Your copied changes will be lost if you don’t save them."
        }
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dontSave = alert.addButton(withTitle: "Don’t Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveInteractively(unsaved)
        case .alertThirdButtonReturn:
            self.discard(unsaved)
            return true
        default:
            return false
        }
    }

    /// Saves each edited buffer, asking first about a file that changed on disk since it was read.
    /// Returns true only when every one of them was written.
    @discardableResult
    func saveInteractively(_ buffers: [FileEditBuffer]) -> Bool {
        for buffer in buffers where buffer.isDirty {
            if changedOnDisk(buffer) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "“\(buffer.url.lastPathComponent)” changed on disk"
                alert.informativeText = "It was modified, replaced, or removed after it was opened here. Saving replaces it with your edited version."
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            do {
                try save(buffer)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t save “\(buffer.url.lastPathComponent)”"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return false
            }
        }
        return true
    }
}
