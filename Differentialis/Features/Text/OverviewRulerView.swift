import SwiftUI

/// What part of a diff or merge list is on screen, for the overview ruler's viewport box.
///
/// Each laid-out item reports its frame in the scroll view (`overviewItem`), so a tall item that is
/// only partly on screen counts only that part. Those reports arrive many times a frame while
/// scrolling, so they're kept out of observation and folded into `visible` once per turn of the
/// main loop. Only the ruler reads `visible`, so scrolling doesn't re-render the list itself.
@MainActor @Observable
final class OverviewViewport {
    /// The units on screen, or nil before anything known is laid out.
    private(set) var visible: Range<Double>?

    @ObservationIgnored private var ruler = OverviewRuler(items: [])
    /// By the reporting row's id: the ruler item it belongs to, the part of it the row draws
    /// (nil for all of it), and its frame.
    @ObservationIgnored private var frames: [UUID: (item: UUID, units: Range<Double>?, minY: Double, maxY: Double)] = [:]
    @ObservationIgnored private var viewportHeight = 0.0
    @ObservationIgnored private var updateScheduled = false

    /// The list's items, whenever they change (a new diff, a gap opened, a hunk resolved).
    func setRuler(_ ruler: OverviewRuler) {
        guard ruler != self.ruler else { return }
        self.ruler = ruler
        scheduleUpdate()
    }

    func setViewportHeight(_ height: Double) {
        guard height != viewportHeight else { return }
        viewportHeight = height
        scheduleUpdate()
    }

    /// Records the frame of the row `id`. A row that draws only part of a ruler item (a long
    /// merge card split into rows) names that `item` and the `units` of it the row covers.
    func setFrame(_ frame: CGRect, for id: UUID, item: UUID? = nil, units: Range<Double>? = nil) {
        frames[id] = (item ?? id, units, Double(frame.minY), Double(frame.maxY))
        scheduleUpdate()
    }

    func removeFrame(for id: UUID) {
        guard frames.removeValue(forKey: id) != nil else { return }
        scheduleUpdate()
    }

    /// Whether the lazy list has laid the item out, so ids inside it can be scrolled to directly.
    /// The ruler's last target counts too: its frame report may not have arrived by the next
    /// pointer step, and scrolling back to the card's top first would make the list jitter.
    func isLaidOut(_ id: UUID) -> Bool { frames[id] != nil || id == lastScrollTarget }

    /// Counts scrolls, so a delayed second step of an older ruler scroll can tell it's stale.
    @ObservationIgnored private(set) var scrollGeneration = 0
    @ObservationIgnored private var lastScrollTarget: UUID?

    /// Starts a ruler scroll to `id`; returns its generation.
    @discardableResult
    func beginScroll(to id: UUID) -> Int {
        scrollGeneration &+= 1
        lastScrollTarget = id
        return scrollGeneration
    }

    /// Something else scrolled the list (keyboard navigation, Find): a pending ruler step is stale.
    func cancelPendingScroll() {
        scrollGeneration &+= 1
        lastScrollTarget = nil
    }

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        Task { @MainActor [weak self] in self?.update() }
    }

    private func update() {
        updateScheduled = false
        let items = frames.values.map {
            OverviewRuler.ItemFrame(id: $0.item, minY: $0.minY, maxY: $0.maxY, units: $0.units)
        }
        let units = ruler.visibleUnits(frames: items, viewportHeight: viewportHeight)
        // Assigning the same value would still invalidate the ruler.
        if units != visible { visible = units }
    }
}

extension View {
    /// Reports this list item's on-screen frame to the overview ruler's viewport.
    func overviewItem(_ id: UUID, in viewport: OverviewViewport) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
            viewport.setFrame(frame, for: id)
        }
        .onDisappear { viewport.removeFrame(for: id) }
    }

    /// Reports the frame of a row that draws `units` of the ruler item `item` (a long merge card
    /// split into rows), or all of it when `units` is nil.
    func overviewItem(_ id: UUID, item: UUID, units: Range<Double>?, in viewport: OverviewViewport) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
            viewport.setFrame(frame, for: id, item: item, units: units)
        }
        .onDisappear { viewport.removeFrame(for: id) }
    }
}

/// A scroll the ruler asks for.
struct OverviewScrollRequest {
    let id: UUID
    /// How far into the item the viewport's top should land (0 = its top).
    let fraction: Double
    let anchor: UnitPoint
    /// A click glides there; a drag follows the pointer.
    let animated: Bool
    /// The item is laid out, so lines inside it already have ids to scroll to. Merge Review
    /// checks the target line's own row instead (`MergeReviewLayout`), since a long card is
    /// several rows.
    let isLaidOut: Bool
}

extension ScrollViewProxy {
    /// Scrolls a diff to the item. Diff rows are at most two lines, so the fraction is ignored.
    @MainActor func overviewScroll(_ request: OverviewScrollRequest) {
        scroll(request.animated) { scrollTo(request.id, anchor: request.anchor) }
    }

    /// Scrolls merge Review to the card, and into it to the line `fraction` of the way down, so a
    /// drag through a long unchanged stretch moves line by line instead of a card at a time.
    @MainActor func overviewScroll(_ request: OverviewScrollRequest, hunks: [MergeHunk], showBase: Bool = false,
                                   viewport: OverviewViewport) {
        guard let hunk = hunks.first(where: { $0.id == request.id }),
              let target = OverviewRuler.mergeLine(in: hunk, fraction: request.fraction, showBase: showBase) else {
            viewport.beginScroll(to: request.id)
            overviewScroll(request)
            return
        }
        let lineID = MergeLineID(hunk: hunk.id, part: target.part, line: target.line)
        // A long card is several rows of the lazy list (`MergeReviewLayout`): the line's own row
        // must be laid out, not just the card's first one.
        let rowID = MergeReviewLayout.rowID(hunk: hunk.id, part: target.part, line: target.line)
        let laidOut = viewport.isLaidOut(rowID)
        let generation = viewport.beginScroll(to: rowID)
        if laidOut {
            scroll(request.animated) { scrollTo(lineID, anchor: request.anchor) }
        } else {
            // Bring the line's row into the lazy stack first, so its lines have ids (as Find does).
            scrollTo(rowID, anchor: request.anchor)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                // A newer click or drag step owns the scroll now.
                guard generation == viewport.scrollGeneration else { return }
                scroll(request.animated) { scrollTo(lineID, anchor: request.anchor) }
            }
        }
    }

    @MainActor private func scroll(_ animated: Bool, _ body: () -> Void) {
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) { body() }
        } else {
            body()
        }
    }
}

/// The change overview ruler: a thin strip beside a diff or merge Review with a tick for each
/// change (and each unresolved conflict), a box for the part of the list on screen, and click or
/// drag to scroll there. The position math is `OverviewRuler`.
struct OverviewRulerView: View {
    let ruler: OverviewRuler
    let viewport: OverviewViewport
    let scrollTo: (OverviewScrollRequest) -> Void

    static let width: CGFloat = 12

    private struct DragState {
        /// Where this press started, to tell a new press from a drag whose end was never reported.
        var start: CGPoint
        /// Where the pointer holds the viewport box, from the box's top.
        var grabOffset: Double
        /// The press landed on the box: it only moves the list once the pointer moves.
        var pressedOnBox: Bool
        /// The unit last scrolled to (or on screen at the press), so moving within one unit
        /// doesn't scroll again.
        var lastUnit: Int?
        var hasScrolled = false
    }

    /// Kept in a reference the view doesn't observe: a drag changes it on every pointer event, and
    /// that mustn't re-render the ruler.
    private final class DragBox {
        var state: DragState?
    }

    @State private var drag = DragBox()

    var body: some View {
        GeometryReader { geo in
            let height = Double(geo.size.height)
            ZStack(alignment: .top) {
                OverviewMarksLayer(ruler: ruler, height: height)
                OverviewViewportLayer(ruler: ruler, viewport: viewport, height: height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(dragGesture(height: height))
            // The ruler runs the scroll view's full height, so its height is the viewport's.
            .onChange(of: height, initial: true) { _, height in viewport.setViewportHeight(height) }
        }
        .frame(width: Self.width)
        .background(.primary.opacity(0.025))
        .overlay(alignment: .leading) {
            Rectangle().fill(.primary.opacity(0.06)).frame(width: 1)
        }
        .onChange(of: ruler, initial: true) { _, ruler in viewport.setRuler(ruler) }
        .help("Change overview: click or drag to scroll")
        // ⌘] / ⌘[ and Go to Line reach the same places from the keyboard.
        .accessibilityHidden(true)
    }

    private func dragGesture(height: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                // Read when the pointer moves, not in `body`, so scrolling doesn't redraw the marks.
                let visible = viewport.visible
                let box = visible.map { ruler.viewport($0, height: height) }
                let pressY = Double(value.startLocation.y)
                var state: DragState
                if let current = drag.state, current.start == value.startLocation {
                    state = current
                } else {
                    let onBox = box.map { pressY >= $0.y && pressY <= $0.maxY } ?? false
                    state = DragState(start: value.startLocation,
                                      grabOffset: OverviewRuler.grabOffset(pressAt: pressY, viewport: box),
                                      pressedOnBox: onBox,
                                      // Grabbing the box starts from the row already at the top.
                                      lastUnit: onBox ? visible.map { Int($0.lowerBound.rounded(.down)) } : nil)
                }
                let isFirstScroll = !state.hasScrolled
                defer { drag.state = state }
                if state.pressedOnBox && value.translation == .zero { return }

                let y = Double(value.location.y)
                let target: OverviewRuler.Target?
                let anchor: UnitPoint
                if let box, let visible {
                    target = ruler.dragTarget(pointerY: y, grabOffset: state.grabOffset, viewport: box,
                                              visible: visible, height: height)
                    anchor = .top
                } else {
                    // Nothing known on screen yet: centre the item under the pointer.
                    target = ruler.item(atY: y, height: height).map { OverviewRuler.Target(index: $0, fraction: 0) }
                    anchor = .center
                }
                guard let target, let id = ruler.id(at: target.index) else { return }
                let unit = ruler.starts[target.index]
                    + Int((target.fraction * Double(ruler.weights[target.index])).rounded(.down))
                guard unit != state.lastUnit else { return }
                state.lastUnit = unit
                state.hasScrolled = true
                scrollTo(OverviewScrollRequest(id: id, fraction: target.fraction, anchor: anchor,
                                               animated: isFirstScroll && !state.pressedOnBox,
                                               isLaidOut: viewport.isLaidOut(id)))
            }
            .onEnded { _ in drag.state = nil }
    }
}

/// The change ticks. Doesn't read the viewport, so scrolling leaves it alone.
private struct OverviewMarksLayer: View {
    let ruler: OverviewRuler
    let height: Double

    var body: some View {
        // Colors are read here, in `body`, so a theme change redraws the ticks. Segments come in
        // drawing order, so conflicts draw over everything else.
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
        case .merged: return Theme.modified.opacity(0.45)
        case .conflict: return Theme.conflict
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
        if let units = viewport.visible {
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
