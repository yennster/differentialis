import SwiftUI

/// A folder in the folder list's tree. Clicking anywhere on it opens or collapses it.
struct FolderTreeRow: View {
    let folder: FolderTree.Folder
    let isCollapsed: Bool
    let toggle: () -> Void

    static let disclosureWidth: CGFloat = 16

    /// Smaller steps in very deep folders, which would otherwise leave no room for names.
    static func indent(_ depth: Int) -> CGFloat { CGFloat(min(depth, 8) * 14 + min(max(depth - 8, 0), 16) * 4) }

    private var title: AttributedString {
        var slash = AttributedString(" / ")
        slash.foregroundColor = .secondary
        var result = AttributedString()
        for (index, part) in folder.names.enumerated() {
            if index > 0 { result += slash }
            result += AttributedString(part)
        }
        return result
    }

    private var counts: [(text: String, label: String, color: Color)] {
        let counts = folder.counts
        return [("+", "added", counts.added, Theme.added), ("−", "removed", counts.removed, Theme.removed),
                ("~", "modified", counts.modified, Theme.modified),
                ("!", "not compared", counts.problems, Theme.conflict)]
            .filter { $0.2 > 0 }
            .map { ("\($0.0)\($0.2)", "\($0.2) \($0.1)", $0.3) }
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: Self.disclosureWidth, alignment: .leading)
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .medium))
                    .modifier(RowTint(color: Theme.brand))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.leading, 8)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    ForEach(counts, id: \.label) { count in
                        Text(count.text).modifier(RowTint(color: count.color))
                    }
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .fixedSize()
            }
            .frame(minHeight: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(folder.relativePath)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([folder.relativePath] + counts.map(\.label)).joined(separator: ", "))
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
    }
}

/// A color that turns white on the selection color a focused list has, where it couldn't be read.
private struct RowTint: ViewModifier {
    let color: Color
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? .white : color)
    }
}
