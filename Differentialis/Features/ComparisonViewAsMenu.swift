import SwiftUI

/// What a comparison's "View as" menu offers: set by `ComparisonDetailView` through the
/// environment and drawn by `PathBar`, so each comparison view gets the menu without wiring it in.
struct ComparisonViewAs {
    /// The mode detected from the sources.
    let detected: Comparison.Mode
    /// The mode currently shown (the detected one unless overridden).
    let shown: Comparison.Mode
    /// The modes to offer, in menu order (`Comparison.viewAsModes(detected:)`).
    let options: [Comparison.Mode]
    let choose: (Comparison.Mode) -> Void

    var isOverridden: Bool { shown != detected }

    static func label(for mode: Comparison.Mode) -> String {
        switch mode {
        case .text: return "Text"
        case .markdown: return "Preview"
        case .image: return "Image"
        case .binary: return "Binary"
        case .folder: return "Folder"
        case .merge: return "Merge"
        case .pasted: return "Pasted Text"
        }
    }
}

extension EnvironmentValues {
    /// Set by `ComparisonDetailView` for text, Markdown, image, and binary comparisons; `PathBar` shows it.
    @Entry var comparisonViewAs: ComparisonViewAs? = nil
}

/// The header's "View as" menu: Text / Preview / Image / Binary, with the detected mode marked.
struct ComparisonViewAsMenu: View {
    let viewAs: ComparisonViewAs
    @Environment(\.showsSegmentTitles) private var showsTitles

    var body: some View {
        Menu {
            Picker("View As", selection: Binding(get: { viewAs.shown }, set: { viewAs.choose($0) })) {
                ForEach(viewAs.options, id: \.self) { mode in
                    Label(title(for: mode), systemImage: Comparison.symbol(for: mode))
                        .tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: Comparison.symbol(for: viewAs.shown))
                if viewAs.shown == .markdown, showsTitles { Text(ComparisonViewAs.label(for: viewAs.shown)) }
            }
            .foregroundStyle(viewAs.isOverridden ? Theme.brandAlt : Color.gray)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(help)
        .accessibilityLabel("View As")
        .accessibilityValue(ComparisonViewAs.label(for: viewAs.shown))
    }

    private func title(for mode: Comparison.Mode) -> String {
        let label = ComparisonViewAs.label(for: mode)
        return mode == viewAs.detected ? "\(label) (Detected)" : label
    }

    private var help: String {
        let shown = ComparisonViewAs.label(for: viewAs.shown)
        guard viewAs.isOverridden else { return "Viewing as \(shown)" }
        return "Viewing as \(shown) (detected as \(ComparisonViewAs.label(for: viewAs.detected)))"
    }
}
