import SwiftUI

/// Lays a table's cells out in columns as wide as their text wants, wrapping the widest when they
/// don't all fit. Subviews come row by row.
struct MarkdownTableLayout: Layout {
    let columns: Int
    /// The narrowest each column should be.
    let minimum: [Double]

    struct Cache {
        var ideal: [Double] = []
        /// Measured for this width.
        var width: CGFloat?
        var columnWidths: [Double] = []
        var rowHeights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        cache.ideal = Array(repeating: 0, count: columns)
        for (index, subview) in subviews.enumerated() {
            let width = Double(subview.sizeThatFits(.unspecified).width.rounded(.up))
            cache.ideal[index % columns] = max(cache.ideal[index % columns], width)
        }
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = makeCache(subviews: subviews) }

    private func measure(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) {
        guard cache.width != width else { return }
        cache.width = width
        cache.columnWidths = MarkdownExcerpt.columnWidths(ideal: cache.ideal, minimum: minimum, available: Double(width))
        cache.rowHeights = Array(repeating: 0, count: (subviews.count + columns - 1) / columns)
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.init(width: cache.columnWidths[index % columns], height: nil))
            cache.rowHeights[index / columns] = max(cache.rowHeights[index / columns], size.height)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal.width ?? .infinity, subviews, &cache)
        return CGSize(width: cache.columnWidths.reduce(0, +), height: cache.rowHeights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(proposal.width ?? bounds.width, subviews, &cache)
        var y = bounds.minY
        for (row, height) in cache.rowHeights.enumerated() {
            var x = bounds.minX
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                let width = cache.columnWidths[column]
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: height))
                x += width
            }
            y += height
        }
    }
}
