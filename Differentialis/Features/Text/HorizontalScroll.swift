import SwiftUI
import AppKit

/// Horizontal scrolling for the SwiftUI line lists (text diff rows, merge Review) while View ▸
/// Wrap Lines is off. Each line is laid out at its full length and shifted left by one shared
/// offset, so both halves of a split row, and every row, move together and stay aligned. The lists
/// are vertical lazy stacks, so the offset lives here rather than in a two-way scroll view: a
/// horizontal swipe or Shift-scroll over the list (`HorizontalScrollArea`) or the bar under it
/// (`HorizontalScrollBar`) moves it.
///
/// Widths are learned from the lines as they're laid out, since a lazy list never lays out the
/// rest: the range grows as longer lines scroll into view, like a text view's horizontal scroller.
@MainActor @Observable
final class HorizontalScroll {
    /// How far lines are shifted left, in points, never below 0 (see `clampSoon`).
    private(set) var offset: CGFloat = 0

    /// The widest line and the visible width seen in one kind of column: a split diff's left or
    /// right half, a unified diff's lines, a merge's full-width lines or its conflict columns.
    private struct Column: Equatable {
        var content: CGFloat = 0
        var viewport: CGFloat = 0
        var overflow: CGFloat { max(0, content - viewport) }
    }
    private var columns: [String: Column] = [:]
    /// Bumped by `reset`; lines report again whenever it changes, even at an unchanged width.
    private(set) var generation = 0
    @ObservationIgnored private var clampScheduled = false
    /// Whether any line has reported since the last `reset`; until one has, the range is unknown
    /// and the offset isn't clamped to it.
    @ObservationIgnored private var hasLines = false

    /// How far the offset can go: enough to show the end of the widest line in its column.
    var maxOffset: CGFloat { columns.values.map(\.overflow).max() ?? 0 }

    /// The share of the widest column that's on screen, for the scroll bar's knob.
    var visibleFraction: CGFloat {
        guard let column = columns.values.max(by: { $0.overflow < $1.overflow }),
              column.content > 0 else { return 1 }
        return min(1, column.viewport / column.content)
    }

    func scroll(to newOffset: CGFloat) {
        let clamped = min(max(0, newOffset), maxOffset)
        if clamped != offset { offset = clamped }
    }

    func scroll(by delta: CGFloat) { scroll(to: offset + delta) }

    /// A line laid out at its full `width` in `column`.
    func noteLine(width: CGFloat, column: String) {
        if !hasLines {
            hasLines = true
            clampSoon()
        }
        guard width > (columns[column]?.content ?? 0) else { return }
        columns[column, default: Column()].content = width
    }

    /// Scrolls sideways, if needed, so `x..<x + width` (a Find match or change, in points from the
    /// start of a line in `column`) is on screen, a little in from the left edge. The line may not
    /// have reported its width yet (the list is still scrolling to it), so this may go past the
    /// learned range far enough to show the span, until that line reports.
    func reveal(x: CGFloat, width: CGFloat, column: String) {
        guard let viewport = columns[column]?.viewport, viewport > 0 else { return }
        if x >= offset, x + width <= offset + viewport { return }
        let target = x + min(width, viewport) <= viewport ? 0 : x - viewport / 4
        // Past the learned range only for a span beyond the column's widest line so far.
        let known = (columns[column]?.content ?? 0) >= x + width
        let limit = known ? maxOffset : max(maxOffset, x + width - viewport + 24)
        let newOffset = min(max(0, target), limit)
        if newOffset != offset { offset = newOffset }
    }

    /// `column`'s visible width.
    func noteViewport(width: CGFloat, column: String) {
        guard width != columns[column]?.viewport else { return }
        columns[column, default: Column()].viewport = width
        clampSoon()
    }

    /// Forgets the widths, for when lines may be laid out differently (another diff, font, or tab
    /// width). Every line on screen reports again (`generation`), so a line that kept its width
    /// still counts. The offset is kept, so a reload in place doesn't jump back to the left edge;
    /// it's clamped once the lines have reported.
    func reset() {
        columns = [:]
        hasLines = false
        generation &+= 1
    }

    /// Lines report one at a time during a layout pass, so the range only settles after it:
    /// clamping on the first short line would lose the place of a long one that reports next.
    private func clampSoon() {
        guard !clampScheduled else { return }
        clampScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            clampScheduled = false
            if hasLines, offset > maxOffset { offset = maxOffset }
        }
    }
}

extension View {
    /// One line of code at its column's width. Wrapping, it breaks to fit; otherwise it keeps its
    /// full length on one line, shifted by the list's `HorizontalScroll` and clipped to the column.
    @ViewBuilder
    func codeLineLayout(wraps: Bool, column: String) -> some View {
        if wraps {
            frame(maxWidth: .infinity, alignment: .leading)
        } else {
            modifier(HorizontallyScrolledLine(column: column))
        }
    }
}

extension HorizontalScroll {
    /// Reveals `range` (Character offsets) of `text` drawn with the code font, tab width, and
    /// invisibles setting, as `highlightedLine` draws it. A no-op while lines wrap.
    func reveal(_ range: Range<Int>, in text: String, column: String, invisibles: Bool = true) {
        guard !Theme.wrapLines else { return }
        let display = DisplayLine(text, tabWidth: Theme.tabWidth, showInvisibles: invisibles && Theme.showInvisibles)
        let shown = display.map(range)
        // A monospaced font: one advance per Character (wide glyphs make this an estimate).
        // The font `Theme.codeFont` draws with: a custom family only while it's still installed.
        var font = NSFont.monospacedSystemFont(ofSize: Theme.codeFontSize, weight: .regular)
        if let name = ThemeManager.shared.codeFontName, ThemeManager.monospaceFontFamilies.contains(name) {
            font = DiffEditorStyle.codeFont(Theme.codeFontSize)
        }
        let advance = ("M" as NSString).size(withAttributes: [.font: font]).width
        reveal(x: CGFloat(shown.lowerBound) * advance, width: CGFloat(shown.count) * advance, column: column)
    }
}

extension View {
    /// Gives a line list (a vertical scroll view of `codeLineLayout` lines) its shared sideways
    /// scrolling while Wrap Lines is off: the offset, the swipe handling over the list, and the bar
    /// under it. The learned widths are forgotten when `content` changes (another diff or layout)
    /// or when the font, tab width, invisibles, or wrapping change, since every line is laid out
    /// again then.
    func horizontalLineScrolling(_ scroll: HorizontalScroll, content: some Equatable) -> some View {
        modifier(HorizontalLineScrolling(scroll: scroll, content: AnyEquatable(content)))
    }
}

private struct AnyEquatable: Equatable {
    let value: Any
    private let equals: (Any) -> Bool
    init<Value: Equatable>(_ value: Value) {
        self.value = value
        equals = { ($0 as? Value) == value }
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.equals(rhs.value) }
}

private struct HorizontalLineScrolling: ViewModifier {
    let scroll: HorizontalScroll
    let content: AnyEquatable

    /// Everything a line's laid-out width depends on besides its text.
    private struct LayoutKey: Equatable {
        var content: AnyEquatable
        var fontSize: CGFloat
        var fontName: String?
        var tabWidth: Int
        var invisibles: Bool
        var wraps: Bool
    }

    func body(content view: Content) -> some View {
        let theme = ThemeManager.shared
        let wraps = theme.wrapLines
        let key = LayoutKey(content: content, fontSize: theme.codeFontSize, fontName: theme.codeFontName,
                            tabWidth: theme.tabWidth, invisibles: theme.showInvisibles, wraps: wraps)
        view
            .background {
                if !wraps { HorizontalScrollArea(scroll: scroll) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !wraps { HorizontalScrollBar(scroll: scroll) }
            }
            .environment(scroll)
            .onChange(of: key) { _, _ in scroll.reset() }
    }
}

/// See `codeLineLayout`. Its own modifier so only it, not the line's text, redraws as the offset
/// moves.
private struct HorizontallyScrolledLine: ViewModifier {
    let column: String
    @Environment(HorizontalScroll.self) private var scroll: HorizontalScroll?

    /// A width, tagged with the scroll's generation so a reset makes it report again.
    private struct Report: Equatable {
        var width: CGFloat
        var generation: Int
    }

    func body(content: Content) -> some View {
        let generation = scroll?.generation ?? 0
        content
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: Report.self) { Report(width: $0.size.width, generation: generation) } action: {
                scroll?.noteLine(width: $0.width, column: column)
            }
            .offset(x: -(scroll?.offset ?? 0))
            // minWidth 0: without it a frame is never narrower than a line wider than the column.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Report.self) { Report(width: $0.size.width, generation: generation) } action: {
                scroll?.noteViewport(width: $0.width, column: column)
            }
            .clipped()
    }
}

/// The bar under an unwrapped line list: a knob to drag, and a click either side of it pages.
/// Hidden while every line fits.
struct HorizontalScrollBar: View {
    let scroll: HorizontalScroll
    @State private var dragStart: CGFloat?

    static let height: CGFloat = 12

    var body: some View {
        let maxOffset = scroll.maxOffset
        if maxOffset > 0 {
            GeometryReader { geo in
                let track = max(1, geo.size.width - 8)
                let knob = min(track, max(28, track * scroll.visibleFraction))
                let travel = max(1, track - knob)
                let knobX = 4 + travel * min(1, scroll.offset / maxOffset)
                ZStack(alignment: .leading) {
                    // The track: a click beside the knob moves a page toward the click.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            let page = max(40, track * scroll.visibleFraction * 0.9)
                            scroll.scroll(by: location.x < knobX ? -page : page)
                        }
                    Capsule()
                        .fill(Color.secondary.opacity(dragStart == nil ? 0.4 : 0.6))
                        .frame(width: knob, height: 6)
                        .offset(x: knobX)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let start = dragStart ?? scroll.offset
                                    dragStart = start
                                    scroll.scroll(to: start + value.translation.width * maxOffset / travel)
                                }
                                .onEnded { _ in dragStart = nil }
                        )
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: Self.height)
            // Opaque: the rows scroll on under the bar.
            .background(Theme.well)
            .background(.bar)
            .overlay(alignment: .top) { Rectangle().fill(.primary.opacity(0.06)).frame(height: 1) }
            .accessibilityElement()
            .accessibilityLabel("Horizontal scroll")
            .accessibilityValue("\(Int((scroll.offset / maxOffset * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                let step = max(40, maxOffset / 10)
                switch direction {
                case .increment: scroll.scroll(by: step)
                case .decrement: scroll.scroll(by: -step)
                @unknown default: break
                }
            }
        }
    }
}

/// Put behind an unwrapped line list: sideways trackpad swipes and Shift-scrolls over it move the
/// list's `HorizontalScroll`. The list's own scroll view is vertical only and would drop them.
struct HorizontalScrollArea: NSViewRepresentable {
    let scroll: HorizontalScroll

    func makeNSView(context: Context) -> HorizontalScrollAreaView {
        let view = HorizontalScrollAreaView()
        view.scroll = scroll
        return view
    }

    func updateNSView(_ view: HorizontalScrollAreaView, context: Context) {
        view.scroll = scroll
    }

    static func dismantleNSView(_ view: HorizontalScrollAreaView, coordinator: ()) {
        view.stopMonitoring()
    }
}

/// See `HorizontalScrollArea`. A local event monitor rather than `scrollWheel(with:)`, because the
/// list's scroll view sits on top and receives the events first.
final class HorizontalScrollAreaView: NSView {
    weak var scroll: HorizontalScroll?
    private var monitor: Any?

    /// Never the target of a click: the list on top takes every mouse event.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopMonitoring() } else { startMonitoring() }
    }

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // Local monitors run on the main thread.
            let taken = MainActor.assumeIsolated { self?.takes(event) ?? false }
            return taken ? nil : event
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Moves the offset for a mostly sideways scroll over this view; vertical scrolls, and any
    /// scroll while every line fits, go on to the list.
    private func takes(_ event: NSEvent) -> Bool {
        guard let scroll, let window, event.window === window, !isHiddenOrHasHiddenAncestor,
              scroll.maxOffset > 0 else { return false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard abs(dx) > abs(dy), bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        // A mouse wheel reports lines, a trackpad points.
        scroll.scroll(by: -(event.hasPreciseScrollingDeltas ? dx : dx * 10))
        return true
    }
}
