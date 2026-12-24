import SwiftUI

/// Lays out [A chip] [arrow + B chip] [controls] so the A side fills the bar up to the
/// column boundary and the B group starts exactly there — lining the headings up with the
/// two columns of a split comparison below, including a user-dragged split. Controls sit
/// at the trailing edge of B's side; when they would crowd the B heading, they drop to a
/// second trailing row instead.
private struct PathBarLayout: Layout {
    /// Fraction of the FULL comparison width where the columns split (0.5 = centered).
    var fraction: CGFloat = 0.5
    /// The bar's total horizontal inset from the comparison's edges (card + inner padding),
    /// used to convert `fraction` from window coordinates into this layout's bounds.
    var horizontalInset: CGFloat = 28
    var minimumSideWidth: CGFloat = 160
    var horizontalSpacing: CGFloat = 16
    var rowSpacing: CGFloat = 10
    /// Breathing room between the A side and the boundary where B begins.
    var midGap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                     cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let controlSize = subviews[2].sizeThatFits(.unspecified)

        guard let width = proposal.width.flatMap({ $0.isFinite ? $0 : nil }) else {
            let leftNatural = subviews[0].sizeThatFits(.unspecified)
            let rightNatural = subviews[1].sizeThatFits(.unspecified)
            let naturalWidth = leftNatural.width + midGap + rightNatural.width
                + (hasControls(controlSize) ? horizontalSpacing + controlSize.width : 0)
            return CGSize(width: naturalWidth,
                          height: max(leftNatural.height, rightNatural.height, controlSize.height))
        }

        let boundary = boundary(in: width)
        if shouldStack(width: width, controls: controlSize) {
            let rowHeight = sideRowHeight(boundary: boundary, rightWidth: width - boundary, subviews: subviews)
            let stacked = subviews[2].sizeThatFits(.init(width: width, height: nil))
            return CGSize(width: width, height: rowHeight + rowSpacing + stacked.height)
        }
        let rightWidth = rightSideWidth(boundary: boundary, width: width, controls: controlSize)
        let rowHeight = sideRowHeight(boundary: boundary, rightWidth: rightWidth, subviews: subviews)
        return CGSize(width: width, height: max(rowHeight, controlSize.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                       cache: inout ()) {
        guard subviews.count == 3 else { return }
        let controlSize = subviews[2].sizeThatFits(.unspecified)
        let boundary = boundary(in: bounds.width)

        if shouldStack(width: bounds.width, controls: controlSize) {
            let rightWidth = bounds.width - boundary
            let rowHeight = sideRowHeight(boundary: boundary, rightWidth: rightWidth, subviews: subviews)
            let rowMidY = bounds.minY + rowHeight / 2
            subviews[0].place(at: CGPoint(x: bounds.minX, y: rowMidY), anchor: .leading,
                              proposal: .init(width: leftSideWidth(boundary: boundary), height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX + boundary, y: rowMidY), anchor: .leading,
                              proposal: .init(width: rightWidth, height: nil))
            subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.minY + rowHeight + rowSpacing),
                              anchor: .topTrailing, proposal: .init(width: bounds.width, height: nil))
            return
        }

        let rightWidth = rightSideWidth(boundary: boundary, width: bounds.width, controls: controlSize)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: leftSideWidth(boundary: boundary), height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + boundary, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: rightWidth, height: nil))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: .unspecified)
    }

    /// Where B begins inside the bar: the columns split at `fraction` of the full width
    /// (bar width + insets), shifted back into bar coordinates and kept off the edges.
    private func boundary(in width: CGFloat) -> CGFloat {
        let raw = (width + 2 * horizontalInset) * fraction - horizontalInset
        let minimum = min(minimumSideWidth, width / 2)
        return min(max(raw, minimum), width - minimum)
    }

    private func leftSideWidth(boundary: CGFloat) -> CGFloat {
        max(0, boundary - midGap)
    }

    private func rightSideWidth(boundary: CGFloat, width: CGFloat, controls: CGSize) -> CGFloat {
        max(0, width - boundary - (hasControls(controls) ? horizontalSpacing + controls.width : 0))
    }

    private func sideRowHeight(boundary: CGFloat, rightWidth: CGFloat, subviews: Subviews) -> CGFloat {
        let left = subviews[0].sizeThatFits(.init(width: leftSideWidth(boundary: boundary), height: nil))
        let right = subviews[1].sizeThatFits(.init(width: rightWidth, height: nil))
        return max(left.height, right.height)
    }

    private func shouldStack(width: CGFloat, controls: CGSize) -> Bool {
        hasControls(controls)
            && rightSideWidth(boundary: boundary(in: width), width: width, controls: controls) < minimumSideWidth
    }

    private func hasControls(_ size: CGSize) -> Bool {
        size.width > 0.5 || size.height > 0.5
    }
}

/// Lays views out in trailing-aligned rows, starting a new one when the next view doesn't fit.
struct TrailingRowsLayout: Layout {
    var spacing: CGFloat = 12
    var rowSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(in: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews: subviews) {
            var x = bounds.maxX - row.width
            for (index, size) in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y + row.height / 2), anchor: .leading,
                                      proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + rowSpacing
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(in width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if var row = rows.last, row.width + spacing + size.width <= width + 0.5 {
                row.items.append((index, size))
                row.width += spacing + size.width
                row.height = max(row.height, size.height)
                rows[rows.count - 1] = row
            } else {
                rows.append(Row(items: [(index, size)], width: size.width, height: size.height))
            }
        }
        return rows
    }
}

/// The A ↔ B header shown above a comparison, styled as floating glass.
struct PathBar<Trailing: View>: View {
    let a: ComparisonSource
    let b: ComparisonSource
    var leftAccent: Color = Theme.removed
    var rightAccent: Color = Theme.modified
    /// Where the comparison's columns split (fraction of the full width); the B heading
    /// tracks it so a dragged split keeps the headings over their columns.
    var splitFraction: CGFloat = 0.5
    @ViewBuilder var trailing: Trailing
    /// A comparison's "View as" menu, drawn after the view's own controls (set by `ComparisonDetailView`).
    @Environment(\.comparisonViewAs) private var viewAs

    var body: some View {
        PathBarLayout(fraction: splitFraction) {
            sideChip(a, accent: leftAccent, label: "A")
            // The arrow leads the B group so the whole B heading starts flush with the
            // right column's left edge instead of the arrow dangling over the left column.
            HStack(spacing: 12) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                sideChip(b, accent: rightAccent, label: "B")
            }
            controls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassCard(cornerRadius: 16)
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    /// In a narrow pane the segmented controls drop their titles, and then the controls wrap onto
    /// more rows, so none is ever cut off.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { controlItems }
                .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 12) { controlItems }
                .fixedSize(horizontal: true, vertical: false)
                .environment(\.showsSegmentTitles, false)
            TrailingRowsLayout { controlItems }
                .environment(\.showsSegmentTitles, false)
        }
    }

    @ViewBuilder
    private var controlItems: some View {
        trailing
        if let viewAs { ComparisonViewAsMenu(viewAs: viewAs) }
    }

    private func sideChip(_ source: ComparisonSource, accent: Color, label: String) -> some View {
        HStack(spacing: 9) {
            Text(label)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 18, height: 18)
                .background(accent, in: RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 1) {
                // Two texts, so a long file name shortens in the middle (keeping its extension)
                // without cutting off which snapshot it is. A short label (Working Copy, Index,
                // Ours) gets its full width first; a long one (a ref with its merge base) shares
                // the space, so it can't squeeze the name out. The tooltip has both in full.
                HStack(spacing: 4) {
                    Text(source.name)
                        .truncationMode(.middle)
                    if let label = source.snapshotLabel {
                        Text("— \(label)")
                            .truncationMode(.middle)
                            .layoutPriority(label.count <= "Working Copy".count ? 1 : 0)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(source.displayName)
                .accessibilityAddTraits(.isStaticText)
                Text(source.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(source.pathTooltip)
        .contextMenu { pathMenu(for: source) }
    }

    /// Empty, so no menu opens, for a side without a file (pasted text, an absent side).
    @ViewBuilder
    private func pathMenu(for source: ComparisonSource) -> some View {
        if let path = source.diskPath {
            Button("Copy Path") { Pasteboard.copy(path) }
            Button("Copy File Name") { Pasteboard.copy(source.name) }
            Divider()
            Button("Reveal in Finder") { FinderReveal.reveal(path: path) }
        } else if let path = source.repositoryPath {
            Button("Copy Relative Path") { Pasteboard.copy(path) }
            Button("Copy File Name") { Pasteboard.copy(source.name) }
        }
    }
}

extension PathBar where Trailing == EmptyView {
    init(a: ComparisonSource, b: ComparisonSource,
         leftAccent: Color = Theme.removed, rightAccent: Color = Theme.modified) {
        self.init(a: a, b: b, leftAccent: leftAccent, rightAccent: rightAccent) { EmptyView() }
    }
}
