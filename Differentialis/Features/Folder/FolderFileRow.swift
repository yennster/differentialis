import SwiftUI
import AppKit

/// A file in a folder comparison's list.
struct FolderFileRow: View {
    let entry: FolderEntry
    let layout: FolderList.Layout
    let sortKey: FolderSortKey
    let aRoot: URL?
    let bRoot: URL?
    let item: ReviewItem?
    let review: FolderReview?

    var body: some View {
        let review = item.flatMap { self.review?.row(for: $0) }
        HStack(spacing: 8) {
            content.dimmed(whenReviewed: review)
            if let review { ReviewToggle(review: review) }
        }
        .padding(.leading, layout == .tree ? FolderTreeRow.disclosureWidth : 0)
        .contextMenu { menu(review) }
    }

    private var content: some View {
        HStack(spacing: 8) {
            // Unknown rows always carry a note, but keep their own "?" badge so they
            // read differently from files that couldn't be compared.
            Text(entry.error == nil || entry.status == .unknown ? entry.status.letter : "!")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 18, height: 18)
                .background(entry.error == nil ? entry.status.color : Theme.conflict,
                            in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if layout == .flat || entry.opensLinkPath {
                        Image(systemName: entry.opensLinkPath ? "link" : entry.isImage ? "photo" : "doc.text")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .help(entry.opensLinkPath ? "Symbolic link" : "")
                    }
                    Text(entry.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        .help(layout == .tree ? entry.relativePath : "")
                        .accessibilityLabel(layout == .tree ? entry.relativePath : entry.name)
                }
                if layout == .flat, !entry.directory.isEmpty {
                    Text(entry.directory).font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let error = entry.error {
                    Text(error).font(.system(size: 9.5)).foregroundStyle(Theme.conflict).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let detail = sortDetail {
                Text(detail)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Shows the value being sorted on, so the order is explainable at a glance.
    private var sortDetail: String? {
        switch sortKey {
        case .size:
            return entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        case .modified:
            return entry.modified?.formatted(date: .numeric, time: .shortened)
        case .path, .name, .status, .tests:
            return nil
        }
    }

    @ViewBuilder
    private func menu(_ review: RowReview?) -> some View {
        if let review {
            Button(review.menuTitle) { review.toggle() }
            Divider()
        }
        // Resolve the absolute path against whichever side actually contains the file.
        let root = entry.bURL == nil && entry.aURL != nil ? aRoot : (bRoot ?? aRoot)
        Button("Copy Name") { copyToPasteboard(entry.name) }
        Button("Copy Path") { copyToPasteboard(entry.relativePath) }
        if let root {
            Button("Copy Full Path") {
                copyToPasteboard(root.appendingPathComponent(entry.relativePath).path)
            }
        }
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}

/// Reviewed marks for one folder comparison: what each row shows and what the menu commands do.
@MainActor
struct FolderReview {
    let reader: FolderReviewReader
    let list: ReviewList
    let model: AppModel
    let refreshRequests: RefreshRequests

    func isReviewed(_ item: ReviewItem) -> Bool {
        guard !model.reviewed.changes.isEmpty else { return false }
        return list.isReviewed(item, scope: reader.reviewScope, marks: model.reviewed)
    }

    func row(for item: ReviewItem) -> RowReview {
        let reviewed = isReviewed(item)
        return RowReview(isReviewed: reviewed) {
            Task {
                let outcome = await list.setReviewed(!reviewed, item, reader: reader, marks: model.reviewed)
                // Show its new content first.
                if outcome == .changedOnDisk { refreshRequests.request() }
                if let message = outcome.message(for: item.path) { model.errorMessage = message }
            }
        }
    }
}

extension FolderStatus {
    @MainActor var color: Color {
        switch self {
        case .added: return Theme.added
        case .removed: return Theme.removed
        case .modified: return Theme.modified
        case .unknown: return Theme.conflict
        case .identical: return .secondary
        }
    }
}
