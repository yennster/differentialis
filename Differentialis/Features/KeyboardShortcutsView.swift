import SwiftUI

struct KeyboardShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private struct Shortcut: Identifiable {
        let id = UUID()
        let label: String
        let keys: [String]

        /// Written as menus write it: ⇧⌘N. Keys that are pressed on their own (← →) stay apart.
        var keyText: String {
            keys.joined(separator: keys.contains(where: ["⌘", "⌃", "⌥"].contains) ? "" : "  ")
        }
    }

    private struct Group: Identifiable { let id = UUID(); let title: String; let items: [Shortcut] }

    private let groups: [Group] = [
        Group(title: "General", items: [
            Shortcut(label: "New Text Comparison", keys: ["⌘", "N"]),
            Shortcut(label: "New Pasted Text Comparison", keys: ["⌘", "T"]),
            Shortcut(label: "New Image Comparison", keys: ["⇧", "⌘", "N"]),
            Shortcut(label: "New Folder Comparison", keys: ["⌥", "⌘", "N"]),
            Shortcut(label: "Open Repository", keys: ["⌘", "O"]),
            Shortcut(label: "Close comparison (Welcome, repository: close window)", keys: ["⌘", "W"]),
            Shortcut(label: "Close window", keys: ["⇧", "⌘", "W"]),
            Shortcut(label: "Refresh (repository: history and files)", keys: ["⌘", "R"]),
            Shortcut(label: "Keyboard Shortcuts", keys: ["⌘", "/"]),
            Shortcut(label: "Go to Welcome", keys: ["⇧", "⌘", "0"]),
            Shortcut(label: "Settings", keys: ["⌘", ","]),
        ]),
        Group(title: "Text Diff", items: [
            Shortcut(label: "Next change (merge: next conflict)", keys: ["⌘", "]"]),
            Shortcut(label: "Previous change (merge: previous conflict)", keys: ["⌘", "["]),
            Shortcut(label: "Next / previous change (diff focused)", keys: ["]", "["]),
            Shortcut(label: "Toggle Split / Unified", keys: ["⌘", "U"]),
            Shortcut(label: "Show / hide invisibles", keys: ["⇧", "⌘", "I"]),
            Shortcut(label: "Wrap lines on / off", keys: ["⌥", "⌘", "L"]),
            Shortcut(label: "Find", keys: ["⌘", "F"]),
            Shortcut(label: "Find next match", keys: ["⌘", "G"]),
            Shortcut(label: "Find previous match", keys: ["⇧", "⌘", "G"]),
            Shortcut(label: "Go to line (merge: in Result)", keys: ["⌘", "L"]),
            Shortcut(label: "Copy current change to B (editable file)", keys: ["⌥", "⌘", "→"]),
            Shortcut(label: "Copy current change to A (editable file)", keys: ["⌥", "⌘", "←"]),
            Shortcut(label: "Save edited files", keys: ["⌘", "S"]),
            Shortcut(label: "Increase font size (or ⌘=)", keys: ["⌘", "+"]),
            Shortcut(label: "Decrease font size", keys: ["⌘", "−"]),
            Shortcut(label: "Reset font size", keys: ["⌘", "0"]),
        ]),
        Group(title: "Changed Files", items: [
            Shortcut(label: "Mark file as reviewed / not reviewed", keys: ["⌥", "⌘", "R"]),
            Shortcut(label: "Next unreviewed file", keys: ["⌥", "⌘", "]"]),
        ]),
        Group(title: "3-Way Merge", items: [
            Shortcut(label: "Take Left (selected conflict)", keys: ["⌃", "⌘", "1"]),
            Shortcut(label: "Take Right (selected conflict)", keys: ["⌃", "⌘", "2"]),
            Shortcut(label: "Take Both, Left then Right", keys: ["⌃", "⌘", "3"]),
            Shortcut(label: "Take Both, Right then Left", keys: ["⌃", "⌘", "4"]),
            Shortcut(label: "Take Base (selected conflict)", keys: ["⌃", "⌘", "5"]),
            Shortcut(label: "Save merged result", keys: ["⌘", "S"]),
            Shortcut(label: "Find and replace (Result)", keys: ["⌥", "⌘", "F"]),
            Shortcut(label: "Use selection for Find (Result)", keys: ["⌘", "E"]),
            Shortcut(label: "Jump to selection (Result)", keys: ["⌘", "J"]),
        ]),
        Group(title: "Pasted Text", items: [
            Shortcut(label: "Copy change to B", keys: ["⌥", "⌘", "→"]),
            Shortcut(label: "Copy change to A", keys: ["⌥", "⌘", "←"]),
            Shortcut(label: "Swap A / B", keys: ["⇧", "⌘", "S"]),
            Shortcut(label: "Find and replace (editors)", keys: ["⌥", "⌘", "F"]),
            Shortcut(label: "Use selection for Find (editors)", keys: ["⌘", "E"]),
            Shortcut(label: "Jump to selection (editors)", keys: ["⌘", "J"]),
        ]),
        Group(title: "Image Diff", items: [
            Shortcut(label: "Two-Up", keys: ["⌘", "1"]),
            Shortcut(label: "One-Up", keys: ["⌘", "2"]),
            Shortcut(label: "Split", keys: ["⌘", "3"]),
            Shortcut(label: "Difference", keys: ["⌘", "4"]),
            Shortcut(label: "Swap A / B side", keys: ["⇧", "⌘", "S"]),
            Shortcut(label: "Switch A / B (One-Up)", keys: ["Space"]),
            Shortcut(label: "Pick A / B side", keys: ["←", "→"]),
            Shortcut(label: "Zoom in (or ⌘=)", keys: ["⌘", "+"]),
            Shortcut(label: "Zoom out", keys: ["⌘", "−"]),
            Shortcut(label: "Zoom to fit", keys: ["⌘", "0"]),
        ]),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Text("Keyboard Shortcuts")
                .font(.headline)
                .padding(.top, 18).padding(.bottom, 2)
            Form {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            LabeledContent(item.label) {
                                Text(item.keyText).foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 480, height: 600)
    }
}
