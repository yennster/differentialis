import AppKit

/// Copy as Patch and Export as Patch… for a whole commit (`GitRepository.patch(forCommit:)`).
@MainActor
enum CommitPatchActions {
    static func copy(_ commit: GitCommit, in repo: GitRepository) async {
        guard let patch = await makePatch(commit, in: repo) else { return }
        // The clipboard holds text: other encodings would be garbled, and a NUL can cut a paste short.
        if !patch.contains(0), let text = UnifiedPatch.text(from: patch) {
            Pasteboard.copy(text)
            return
        }
        let alert = warning("This patch can’t be copied as text",
                            "The commit changes a file that isn’t UTF-8 text. An exported patch keeps it exactly.")
        alert.addButton(withTitle: "Export…")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { save(patch, of: commit) }
    }

    static func export(_ commit: GitCommit, in repo: GitRepository) async {
        guard let patch = await makePatch(commit, in: repo) else { return }
        save(patch, of: commit)
    }

    /// Nil, after an alert, when git fails or the commit changed nothing.
    private static func makePatch(_ commit: GitCommit, in repo: GitRepository) async -> Data? {
        switch await offMain({ Result { try repo.patch(forCommit: commit) } }) {
        case .success(let patch) where patch.isEmpty:
            warning("Nothing to put in a patch", "This commit has no file changes.").runModal()
            return nil
        case .success(let patch):
            return patch
        case .failure(let error):
            warning("Couldn’t make a patch", error.localizedDescription).runModal()
            return nil
        }
    }

    private static func save(_ patch: Data, of commit: GitCommit) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = commit.patchFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try patch.write(to: url, options: .atomic)
        } catch {
            warning("Couldn’t save the patch", error.localizedDescription).runModal()
        }
    }

    private static func warning(_ message: String, _ detail: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        return alert
    }
}
