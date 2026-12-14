import SwiftUI

/// Which items of a diff or merge list are on screen. The list's visibility callback writes it and
/// only the ruler's viewport layer reads it, so scrolling redraws that layer, not the whole list.
@MainActor @Observable
final class OverviewViewport {
    private(set) var visibleIDs: [UUID] = []

    func update(_ ids: [UUID]) {
        // Assigning the same value would still notify the reader.
        if ids != visibleIDs { visibleIDs = ids }
    }
}

extension View {
    /// Reports which list items are on screen to the overview ruler. Put `.scrollTargetLayout()`
    /// on the list's lazy stack so its rows are the targets. A low threshold, so a tall item (a
    /// long merge hunk) that is only partly on screen still counts.
    func reportsOverviewViewport(_ viewport: OverviewViewport) -> some View {
        onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.05) { ids in
            viewport.update(ids)
        }
    }
}

extension ScrollViewProxy {
    /// The overview ruler's scroll: a click glides to the item, a drag follows the pointer.
    @MainActor func overviewScroll(to id: UUID, anchor: UnitPoint, animated: Bool) {
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) { scrollTo(id, anchor: anchor) }
        } else {
            scrollTo(id, anchor: anchor)
        }
    }
}

/// The change overview ruler: a thin strip beside a diff or merge Review with a tick for each
/// change (and each unresolved conflict), a box for the part of the list on screen, and click or
/// drag to scroll there. The position math is `OverviewRuler`.
struct OverviewRulerView: View {
    let ruler: OverviewRuler
    let viewport: OverviewViewport
    /// Scrolls the list to put the item at the anchor; `animated` is false while dragging.
    let scrollTo: @MainActor (_ id: UUID, _ anchor: UnitPoint, _ animated: Bool) -> Void

    static let width: CGFloat = 12

    /// Where the pointer holds the viewport box during a drag, from the box's top.
    @State private var grabOffset: Double?
    /// The item the drag last scrolled to, so a drag within one item doesn't scroll again.
    @State private var lastTarget: UUID?

    var body: some View {
        GeometryReader { geo in
            let height = Double(geo.size.height)
            ZStack(alignment: .top) {
                OverviewMarksLayer(ruler: ruler, height: height)
                OverviewViewportLayer(ruler: ruler, viewport: viewport, height: height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(drag(height: height))
        }
        .frame(width: Self.width)
        .background(Theme.well)
        .overlay(alignment: .leading) {
            Rectangle().fill(.primary.opacity(0.06)).frame(width: 1)
        }
        .help("Change overview: click or drag to scroll")
        // ⌘] / ⌘[ and Go to Line reach the same places from the keyboard.
        .accessibilityHidden(true)
    }

    /// The viewport box now, read when a drag starts or moves (not in `body`, so scrolling doesn't
    /// redraw the marks).
    private func currentViewport(height: Double) -> OverviewRuler.Span? {
        ruler.visibleUnits(visibleIDs: viewport.visibleIDs).map { ruler.viewport($0, height: height) }
    }

    private func drag(height: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let box = currentViewport(height: height)
                let isPress = grabOffset == nil
                if isPress {
                    grabOffset = OverviewRuler.grabOffset(pressAt: Double(value.startLocation.y), viewport: box)
                }
                let index: Int?
                let anchor: UnitPoint
                if let box, let grabOffset {
                    index = ruler.topItem(pointerY: Double(value.location.y), grabOffset: grabOffset,
                                          viewportHeight: box.height, height: height)
                    anchor = .top
                } else {
                    // Nothing known on screen yet: centre the item under the pointer.
                    index = ruler.item(atY: Double(value.location.y), height: height)
                    anchor = .center
                }
                guard let index, let id = ruler.id(at: index), id != lastTarget else { return }
                lastTarget = id
                // A click glides there; a drag follows the pointer.
                scrollTo(id, anchor, isPress)
            }
            .onEnded { _ in
                grabOffset = nil
                lastTarget = nil
            }
    }
}

/// The change ticks. Doesn't read the viewport, so scrolling leaves it alone.
private struct OverviewMarksLayer: View {
    let ruler: OverviewRuler
    let height: Double

    var body: some View {
        // Colors are read here, in `body`, so a theme change redraws the ticks.
        let ticks = ruler.segments(height: height).map { (span: $0.span, color: Self.color(for: $0.mark)) }
        Canvas { context, size in
            for tick in ticks {
                let rect = CGRect(x: 2, y: tick.span.y, width: max(0, size.width - 4), height: tick.span.height)
                context.fill(Path(rect), with: .color(tick.color))
            }
        }
    }

    static func color(for mark: OverviewRuler.Mark) -> Color {
        switch mark {
        case .added: return Theme.added
        case .removed: return Theme.removed
        case .modified: return Theme.modified
        case .conflict: return Theme.conflict
        case .merged: return Theme.modified.opacity(0.45)
        }
    }
}

/// The box marking the part of the list on screen. Reads the viewport, so only this layer redraws
/// while scrolling.
private struct OverviewViewportLayer: View {
    let ruler: OverviewRuler
    let viewport: OverviewViewport
    let height: Double

    var body: some View {
        if let units = ruler.visibleUnits(visibleIDs: viewport.visibleIDs) {
            let box = ruler.viewport(units, height: height)
            RoundedRectangle(cornerRadius: 2)
                .fill(.primary.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.28), lineWidth: 1))
                .frame(height: box.height)
                .offset(y: box.y)
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
        }
    }
}
