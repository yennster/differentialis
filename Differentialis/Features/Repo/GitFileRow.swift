import SwiftUI
import AppKit

/// One changed file in a git file list: status badge, name, a subtitle with its folder (or, for a
/// rename or copy, where it came from), and on the trailing edge its working-tree layer and line
/// counts when known. Shared by the Repository view's lists and open changesets.
struct GitFileRow: View {
    let file: GitChangedFile
    /// Off where the list is already grouped under folder headers.
    var showsDirectory = true
    /// Shows the Staged / Unstaged pill. Off where every row is in the same layer; a conflict's
    /// pill shows regardless.
    var showsLayer = false
    /// Nil hides the reviewed check.
    var review: RowReview? = nil

    var body: some View {
        HStack(spacing: 8) {
            details.dimmed(whenReviewed: review)
            if let review { ReviewToggle(review: review) }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: some View {
        HStack(spacing: 8) {
            Text(file.status.letter)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 18, height: 18)
                .background(file.status.tint, in: RoundedRectangle(cornerRadius: 4))
                .help(file.status.label)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(subtitle)
                }
            }
            Spacer(minLength: 4)
            if let layer = file.layer, showsLayer || layer == .conflict {
                layerPill(layer)
            }
            if let stat = file.lineStat {
                lineStatLabel(stat)
            }
        }
    }

    private var name: String { (file.path as NSString).lastPathComponent }

    /// For a rename or copy, `old → new` (full paths, so a move between folders reads plainly);
    /// otherwise the folder, when shown.
    private var subtitle: String? {
        if let oldPath = file.oldPath, oldPath != file.path {
            return "\(oldPath) → \(file.path)"
        }
        guard showsDirectory else { return nil }
        let directory = (file.path as NSString).deletingLastPathComponent
        return directory.isEmpty ? nil : directory
    }

    private func layerPill(_ layer: GitWorkingLayer) -> some View {
        let color: Color = layer == .conflict ? Theme.conflict : .secondary
        return Text(layer.label)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
            .help(file.comparison.map { "\(layer.label): \($0.endpointsLabel)" } ?? layer.label)
    }

    @ViewBuilder
    private func lineStatLabel(_ stat: GitLineStat) -> some View {
        if stat.isBinary {
            Text("binary")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                .fixedSize()
        } else {
            HStack(spacing: 4) {
                Text("+\(stat.added ?? 0)").foregroundStyle(Theme.added)
                Text("−\(stat.deleted ?? 0)").foregroundStyle(Theme.removed)
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .fixedSize()
            .help("\(stat.added ?? 0) line\(stat.added == 1 ? "" : "s") added, \(stat.deleted ?? 0) deleted")
        }
    }
}

/// A changed file in the working copy's `List`: its row and context menu. The list's closure passes plain
/// values and leaves the work to the body, which runs only for the rows on screen (see AGENTS.md).
struct GitFileListRow: View {
    let file: GitChangedFile
    let repo: GitRepository
    let review: GitReview
    /// What the row compares when it doesn't carry endpoints of its own.
    let sides: GitSides
    var showsDirectory = true
    var showsLayer = false

    var body: some View {
        let review = review.row(for: file)
        GitFileRow(file: file, showsDirectory: showsDirectory, showsLayer: showsLayer, review: review)
            .contextMenu {
                GitFileMenu(repo: repo, file: file,
                            history: repo.fileHistoryTarget(for: file, a: sides.a, aLabel: sides.aLabel,
                                                            b: sides.b, bLabel: sides.bLabel),
                            review: review) {
                    repo.makeComparison(file: file, a: sides.a, aLabel: sides.aLabel, b: sides.b, bLabel: sides.bLabel)
                }
            }
    }
}

/// A folder above its files, looking like a section's header.
struct ChangedFolderHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
            .padding(.top, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The snapshots a file list compares.
struct GitSides {
    var a: GitSide
    var aLabel: String
    var b: GitSide
    var bLabel: String
}

/// The context menu for a changed file. Building it runs no git: the comparison and the merge are
/// made only when their item is chosen.
struct GitFileMenu: View {
    let repo: GitRepository
    let file: GitChangedFile
    /// Where Show File History starts (see `GitRepository.fileHistoryTarget`); nil hides it.
    var history: FileHistoryTarget? = nil
    var review: RowReview? = nil
    /// The file's diff, as shown beside the list, for Open in New Tab.
    let comparison: () -> Comparison
    @Environment(AppModel.self) private var model

    var body: some View {
        if let merge = repo.conflictMerge(for: file) {
            Button("Open in 3-Way Merge") { model.openMerge(merge) }
            Divider()
        }
        Button("Open in New Tab") { model.open(comparison()) }
        if let history {
            Button("Show File History") { model.showFileHistory(repo: repo, target: history) }
        }
        if let review {
            Divider()
            Button(review.menuTitle) { review.toggle() }
        }
        Divider()
        Button("Copy Name") { Pasteboard.copy((file.path as NSString).lastPathComponent) }
        Button("Copy Relative Path") { Pasteboard.copy(file.path) }
        Button("Copy Full Path") { Pasteboard.copy(fullURL.path) }
        Divider()
        // A deleted file has nothing to select, so its closest remaining folder is shown instead.
        Button("Reveal in Finder") { FinderReveal.reveal(path: fullURL.path) }
    }

    private var fullURL: URL { repo.url.appendingPathComponent(file.path) }
}

enum Pasteboard {
    @MainActor static func copy(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
