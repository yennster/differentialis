import SwiftUI

/// Routes an open comparison to the correct view for its mode: the detected mode, or the one
/// chosen from the header's "View as" menu (`AppModel.modeOverrides`).
struct ComparisonDetailView: View {
    let comparison: Comparison
    @Environment(AppModel.self) private var model
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @State private var fileModes = FileModeStatus()

    var body: some View {
        let mode = model.modeOverrides.mode(for: comparison)
        VStack(spacing: 0) {
            // Up here so it covers the text, image, and binary views alike.
            if showsFileModes, let change = fileModes.change(comparison.a, comparison.b) {
                FileModeBanner(change: fileModes.swapped ? change.reversed : change)
                Divider().opacity(0.4)
            }
            // Mode checks first, so the size lookups only run for a forced view.
            if Comparison.isForcedWholeFileView(detected: comparison.mode, shown: mode),
               !model.modeOverrides.isLargeFileConfirmed(comparison),
               Comparison.needsLargeFileConfirmation(detected: comparison.mode, shown: mode,
                                                     sizes: [Self.byteSize(comparison.a),
                                                             Self.byteSize(comparison.b)]) {
                largeFilePrompt(mode)
            } else {
                content(mode)
            }
        }
        // Set for every mode (nil where nothing can be overridden), so a folder comparison
        // doesn't leak an outer comparison's menu into its own header.
        .environment(\.comparisonViewAs, viewAs(showing: mode))
        .environment(\.fileModeStatus, showsFileModes ? fileModes : nil)
        .task(id: FileModeKey(a: comparison.a, b: comparison.b, revision: changesetRevision,
                              refreshes: fileModes.refreshes, compares: showsFileModes)) {
            if showsFileModes { await fileModes.load(comparison.a, comparison.b) }
        }
    }

    private struct FileModeKey: Equatable {
        let a: ComparisonSource
        let b: ComparisonSource
        let revision: Int
        let refreshes: Int
        let compares: Bool
    }

    /// Whether this compares two versions of one file.
    private var showsFileModes: Bool {
        switch comparison.mode {
        case .text, .markdown, .image, .binary: return true
        case .folder, .merge, .pasted: return false
        }
    }

    @ViewBuilder
    private func content(_ mode: Comparison.Mode) -> some View {
        switch mode {
        case .text:
            TextComparisonView(a: comparison.a, b: comparison.b)
        case .markdown:
            MarkdownPreviewView(a: comparison.a, b: comparison.b)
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

    /// Shown instead of loading a large file into a view it wasn't detected for.
    private func largeFilePrompt(_ mode: Comparison.Mode) -> some View {
        let limit = ByteCountFormatter.string(fromByteCount: Comparison.largeForcedViewBytes, countStyle: .file)
        let view = ComparisonViewAs.label(for: mode)
        return VStack(spacing: 0) {
            PathBar(a: comparison.a, b: comparison.b)
            Divider().opacity(0.4)
            ContentUnavailableView {
                Label("Large File", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("This file is over \(limit) and wasn’t detected as \(view.lowercased()). Viewing it as \(view.lowercased()) reads both sides in full, which can be slow.")
            } actions: {
                Button("View as \(view) Anyway") { model.modeOverrides.confirmLargeFile(for: comparison) }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .focusedSceneValue(\.diffCommands, DiffCommandActions(refresh: changesetRefresh.map { refresh in { refresh() } }))
    }

    /// A source's size when a cheap file-system lookup knows it (no reads, no git), else nil.
    private static func byteSize(_ source: ComparisonSource) -> Int64? {
        let url: URL
        switch source {
        case .file(let fileURL): url = fileURL.resolvingSymlinksInPath()
        case .workingCopy(let repo, let path) where !source.isLinkOrSubmoduleOnDisk:
            url = repo.appendingPathComponent(path)
        case .text(let content, _): return Int64(content.utf8.count)
        default: return nil
        }
        return (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    private func viewAs(showing mode: Comparison.Mode) -> ComparisonViewAs? {
        let options = Comparison.viewAsModes(detected: comparison.mode, isMarkdown: comparison.isMarkdown)
        guard options.count > 1 else { return nil }
        let comparison = comparison
        let model = model
        return ComparisonViewAs(detected: comparison.mode, shown: mode, options: options) { choice in
            model.modeOverrides.set(choice, for: comparison)
        }
    }
}
