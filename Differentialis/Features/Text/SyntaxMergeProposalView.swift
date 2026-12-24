import SwiftUI

/// Mergiraf's merge as a proposal: what it would change in the Result, to use or turn down.
struct SyntaxMergeProposalView: View {
    let proposal: SyntaxMergeProposal
    let accept: () -> Void
    @Environment(\.dismiss) private var dismiss
    /// Unchanged stretches the person opened.
    @State private var expandedGaps: Set<UUID> = []
    /// Sideways scrolling while Wrap Lines is off.
    @State private var horizontalScroll = HorizontalScroll()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            changes
            Divider().opacity(0.4)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Use This Result") {
                    accept()
                    dismiss()
                }
                .buttonStyle(.glassProminent).tint(Theme.brand)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(minWidth: 760, idealWidth: 960, minHeight: 420, idealHeight: 620)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Syntax-Aware Merge", systemImage: "curlybraces")
                .font(.system(size: 13, weight: .semibold))
            Text(summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) {
                Text("Result now").frame(maxWidth: .infinity, alignment: .leading)
                Text("Proposed").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }

    private var summary: String {
        let count = proposal.remainingConflicts
        let conflicts = count == 0 ? "No conflicts are left."
            : "\(count) conflict\(count == 1 ? " is" : "s are") left, marked in the text."
        let choices = proposal.replacesChoices ? " It starts from the three files, so your choices in Review aren’t included." : ""
        return "Mergiraf merged the files by their syntax. \(conflicts)\(choices) Check it before you use it: "
            + "it can combine edits that don’t work together. Reset from Review undoes it."
    }

    private var changes: some View {
        let rows = proposal.changes.allRows
        let last = max(rows.last?.leftNumber ?? 0, rows.last?.rightNumber ?? 0, rows.count)
        let gutter = GutterLayout.current(maxLine: last)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(proposal.changes.sections) { section in
                    switch section {
                    case .rows(let rows):
                        lines(rows, gutter: gutter)
                    case .gap(let id, let hiddenCount, let rows):
                        if expandedGaps.contains(id) {
                            lines(rows, gutter: gutter)
                        } else {
                            DiffGapView(count: hiddenCount) { expandedGaps.insert(id) }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .horizontalLineScrolling(horizontalScroll, content: proposal.id)
        .background(Theme.well)
    }

    private func lines(_ rows: [DiffRow], gutter: GutterLayout) -> some View {
        ForEach(rows) { row in
            DiffRowView(row: row, gutter: gutter)
        }
    }
}
