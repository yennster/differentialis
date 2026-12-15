import SwiftUI

/// Routes an open comparison to the correct view for its mode: the detected mode, or the one
/// chosen from the header's "View as" menu (`AppModel.modeOverrides`).
struct ComparisonDetailView: View {
    let comparison: Comparison
    @Environment(AppModel.self) private var model

    var body: some View {
        let mode = model.modeOverrides.mode(for: comparison)
        content(mode)
            // Set for every mode (nil where nothing can be overridden), so a folder comparison
            // doesn't leak an outer comparison's menu into its own header.
            .environment(\.comparisonViewAs, viewAs(showing: mode))
    }

    @ViewBuilder
    private func content(_ mode: Comparison.Mode) -> some View {
        switch mode {
        case .text:
            TextComparisonView(a: comparison.a, b: comparison.b)
        case .image:
            ImageComparisonView(a: comparison.a, b: comparison.b)
        case .folder:
            FolderComparisonView(a: comparison.a, b: comparison.b)
        case .merge:
            if let session = comparison.mergeSession {
                MergeView(session: session)
            }
        case .binary:
            BinaryComparisonView(a: comparison.a, b: comparison.b)
        case .pasted:
            if let document = comparison.pasted {
                PastedTextComparisonView(document: document)
            }
        }
    }

    private func viewAs(showing mode: Comparison.Mode) -> ComparisonViewAs? {
        let options = Comparison.viewAsModes(detected: comparison.mode)
        guard options.count > 1 else { return nil }
        let comparison = comparison
        let model = model
        return ComparisonViewAs(detected: comparison.mode, shown: mode, options: options) { choice in
            model.modeOverrides.set(choice, for: comparison)
        }
    }
}
