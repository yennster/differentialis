import AppKit
import SwiftUI

/// An item in a row's context menu.
enum RowMenuItem {
    case action(String, () -> Void)
    case separator
}

/// A list of tens of thousands of rows: an `NSTableView` that makes only the rows on screen, each drawn
/// by SwiftUI. `List` makes every row above the one it shows or scrolls to, and goes through them again
/// on each change, which freezes the app for seconds.
///
/// It looks and acts like `List` with the inset style. Place it with `underFloatingBars`.
struct RowTable<Row: Identifiable & Equatable, Content: View>: NSViewRepresentable {
    let rows: [Row]
    let selection: Row.ID?
    var reveal: RevealRequest<Row.ID>?
    /// Counts the times the list was asked to take the keyboard focus.
    var focusCount = 0
    var insets = EdgeInsets()
    var showsSeparators = true
    /// Changes when the same rows are of other kinds than before.
    var kindVersion = 0
    /// Tells rows of different heights apart. Rows of a kind are all as tall as one `sample`.
    let kind: (Row) -> Int
    /// A row to measure in place of the given one, with text of an ordinary height.
    var sample: (Row) -> Row = { $0 }
    /// Nil is a click below the rows. The list goes back to `selection` if that doesn't change.
    let pick: (Row.ID?) -> Void
    /// The left (true) and right arrow keys. False leaves the key to the table.
    var step: (Bool) -> Bool = { _ in false }
    var menu: (Row) -> [RowMenuItem] = { _ in [] }
    /// What typing the start of selects the row.
    var typeSelectText: (Row) -> String? = { _ in nil }
    /// Doesn't inherit this view's environment.
    let content: (Row) -> Content

    func makeCoordinator() -> RowTableCoordinator<Row, Content> { RowTableCoordinator(self) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(to: self) }
}

extension RowTable {
    /// Rows scroll under the floating bars, fading out as they do, and stop clear of them.
    func underFloatingBars() -> some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            inset(by: insets)
                .mask {
                    VStack(spacing: 0) {
                        Self.fade(over: insets.top, from: .top)
                        Color.black
                        Self.fade(over: insets.bottom, from: .bottom)
                    }
                }
                .ignoresSafeArea(edges: .vertical)
        }
    }

    /// `List` gets this from the bars themselves, which an AppKit scroll view can't ask for.
    private static func fade(over height: CGFloat, from edge: UnitPoint) -> some View {
        LinearGradient(stops: [.init(color: .black.opacity(0.1), location: 0),
                               .init(color: .black.opacity(0.1), location: height > 14 ? 1 - 14 / height : 0),
                               .init(color: .black, location: 1)],
                       startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .frame(height: height)
    }

    private func inset(by insets: EdgeInsets) -> Self {
        var table = self
        table.insets = insets
        return table
    }
}

@MainActor
final class RowTableCoordinator<Row: Identifiable & Equatable, Content: View>: NSObject, NSTableViewDataSource,
                                                                               NSTableViewDelegate, NSMenuDelegate {
    let scrollView = NSScrollView()
    let table = RowTableView()
    private(set) var list: RowTable<Row, Content>
    /// Each row's kind, worked out once per change.
    private var kinds: [Int]
    private var heights: [Int: CGFloat] = [:]
    private var isUpdating = false

    /// More rows than this are replaced by loading the table again.
    private static var reloadLimit: Int { 2_000 }

    init(_ list: RowTable<Row, Content>) {
        self.list = list
        kinds = list.rows.map(list.kind)
        super.init()

        let column = NSTableColumn(identifier: .row)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .inset
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.step = { [weak self] in self?.list.step($0) ?? false }
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.dataSource = self
        table.delegate = self

        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        setInsets(list.insets)
        setSeparators()
        table.reloadData()
        scrollToTop()
        syncSelection()
    }

    func update(to new: RowTable<Row, Content>) {
        let old = list
        list = new
        isUpdating = true
        defer { isUpdating = false }

        let wasAtTop = isAtTop
        let changesRows = new.rows != old.rows || new.kindVersion != old.kindVersion
        let places = changesRows && !wasAtTop ? placesInView(of: old.rows) : [:]
        // The rows first: the rest can make the table ask for rows, which it must not do by their old places.
        if changesRows { changeRows(from: old.rows, kinds: new.rows.map(new.kind)) }
        if new.insets != old.insets { setInsets(new.insets) }
        if new.showsSeparators != old.showsSeparators { setSeparators() }
        if wasAtTop {
            if changesRows || new.insets != old.insets { scrollToTop() }
        } else {
            scroll(toFirstOf: places)
        }
        table.enumerateAvailableRowViews { rowView, index in
            rowView.needsDisplay = true   // The last row has no separator.
            guard new.rows.indices.contains(index),
                  let cell = self.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RowTableCell<Content>
            else { return }
            cell.show(self.hosted(new.rows[index]))
        }
        syncSelection()
        if let reveal = new.reveal, reveal != old.reveal, let index = index(of: reveal.id) {
            table.scrollRowToVisible(index)
        }
        // Later, because it ends any editing, which can change state while the views update.
        if new.focusCount != old.focusCount { Task { table.window?.makeFirstResponder(table) } }
    }

    // MARK: - Rows

    /// Replaces only the stretch that differs, so the rows around it keep their views and VoiceOver its place.
    private func changeRows(from old: [Row], kinds newKinds: [Int]) {
        let new = list.rows, oldKinds = kinds
        kinds = newKinds
        func isSame(_ a: Int, _ b: Int) -> Bool { oldKinds[a] == newKinds[b] && old[a].id == new[b].id }
        let shared = min(old.count, new.count)
        var start = 0
        while start < shared, isSame(start, start) { start += 1 }
        var end = 0
        while end < shared - start, isSame(old.count - 1 - end, new.count - 1 - end) { end += 1 }
        let removed = start..<(old.count - end), inserted = start..<(new.count - end)
        guard !removed.isEmpty || !inserted.isEmpty else { return }
        guard removed.count + inserted.count <= Self.reloadLimit else { return table.reloadData() }
        table.beginUpdates()
        table.removeRows(at: IndexSet(integersIn: removed))
        table.insertRows(at: IndexSet(integersIn: inserted))
        table.endUpdates()
    }

    private func index(of id: Row.ID?) -> Int? {
        guard let id else { return nil }
        return list.rows.firstIndex { $0.id == id }
    }

    private func height(ofKind kind: Int, like row: Row) -> CGFloat {
        if let height = heights[kind] { return height }
        let content = NSHostingView(rootView: hosted(list.sample(row)))
        content.safeAreaRegions = []
        let height = max(content.fittingSize.height, 20) + 8   // As `List` spaces them.
        heights[kind] = height
        return height
    }

    func numberOfRows(in tableView: NSTableView) -> Int { list.rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard kinds.indices.contains(row), list.rows.indices.contains(row) else { return tableView.rowHeight }
        return height(ofKind: kinds[row], like: list.rows[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard list.rows.indices.contains(row) else { return nil }
        let hosted = hosted(list.rows[row])
        if let cell = tableView.makeView(withIdentifier: .cell, owner: nil) as? RowTableCell<Content> {
            cell.show(hosted)
            return cell
        }
        let cell = RowTableCell(hosted)
        cell.identifier = .cell
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if let view = tableView.makeView(withIdentifier: .row, owner: nil) as? RowTableRowView { return view }
        let view = RowTableRowView()
        view.identifier = .row
        return view
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        list.rows.indices.contains(row) ? list.typeSelectText(list.rows[row]) : nil
    }

    private func hosted(_ row: Row) -> HostedRow<Content> {
        HostedRow(content: list.content(row),
                  showMenu: list.menu(row).isEmpty ? nil : { [weak self] in self?.showMenu(for: row.id) })
    }

    // MARK: - Selection

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        let row = table.selectedRow
        list.pick(list.rows.indices.contains(row) ? list.rows[row].id : nil)
        guard row < 0 else { return }
        Task { syncSelection() }
    }

    private func syncSelection() {
        let row = table.selectedRow
        if list.rows.indices.contains(row), list.rows[row].id == list.selection { return }
        let wasUpdating = isUpdating
        isUpdating = true
        defer { isUpdating = wasUpdating }
        if let index = index(of: list.selection) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // The keyboard's menu key clicks no row.
        fill(menu, for: NSApp.currentEvent?.type == .keyDown ? table.selectedRow : table.clickedRow)
    }

    func fill(_ menu: NSMenu, for row: Int) {
        menu.removeAllItems()
        guard list.rows.indices.contains(row) else { return }
        for item in list.menu(list.rows[row]) {
            switch item {
            case .action(let title, let action): menu.addItem(ActionMenuItem(title: title, handler: action))
            case .separator: menu.addItem(.separator())
            }
        }
    }

    /// For VoiceOver, which clicks no row either.
    private func showMenu(for id: Row.ID) {
        guard let row = index(of: id) else { return }
        let menu = NSMenu(), frame = table.rect(ofRow: row)
        fill(menu, for: row)
        guard menu.numberOfItems > 0 else { return }
        table.open(menu, at: NSPoint(x: frame.midX, y: frame.midY))
    }

    // MARK: - Scrolling

    private var clip: NSClipView { scrollView.contentView }

    private var isAtTop: Bool { clip.bounds.minY <= -scrollView.contentInsets.top + 0.5 }

    private func setInsets(_ insets: EdgeInsets) {
        scrollView.contentInsets = NSEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
    }

    private func setSeparators() { table.gridStyleMask = list.showsSeparators ? .solidHorizontalGridLineMask : [] }

    private func scrollToTop() { scroll(toY: -scrollView.contentInsets.top) }

    private func scroll(toY y: CGFloat) {
        var bounds = clip.bounds
        bounds.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// The rows in view, and how far each one's top is above the edge.
    private func placesInView(of rows: [Row]) -> [Row.ID: CGFloat] {
        let top = clip.bounds.minY + scrollView.contentInsets.top
        let height = clip.bounds.height - scrollView.contentInsets.top - scrollView.contentInsets.bottom
        let inView = table.rows(in: NSRect(x: 0, y: top, width: table.bounds.width, height: max(height, 1)))
        guard let range = Range(inView), range.upperBound <= rows.count else { return [:] }
        return Dictionary(range.map { (rows[$0].id, top - table.rect(ofRow: $0).minY) }) { first, _ in first }
    }

    /// Puts the topmost of these rows that's still listed back in its place.
    private func scroll(toFirstOf places: [Row.ID: CGFloat]) {
        guard !places.isEmpty else { return }
        var best: (index: Int, offset: CGFloat)?
        for (index, row) in list.rows.enumerated() {
            guard let offset = places[row.id] else { continue }
            if offset > best?.offset ?? -.infinity { best = (index, offset) }
        }
        guard let best else { return }
        scroll(toY: table.rect(ofRow: best.index).minY + best.offset - scrollView.contentInsets.top)
    }
}

private extension NSUserInterfaceItemIdentifier {
    static let row = Self("row")
    static let cell = Self("cell")
}

final class RowTableView: NSTableView {
    var step: (Bool) -> Bool = { _ in false }

    private var menuPoint = NSPoint.zero

    /// Later, because the menu is open until something is picked, and VoiceOver waits for an answer. From the run
    /// loop, because a `Task` would hold up the main actor's other work until then.
    func open(_ menu: NSMenu, at point: NSPoint) {
        menuPoint = point
        perform(#selector(popUp), with: menu, afterDelay: 0)
    }

    @objc private func popUp(_ menu: NSMenu) { menu.popUp(positioning: nil, at: menuPoint, in: self) }

    /// A control-click opens the menu of the view it hits, without asking the ones around it as a right-click does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let view = super.hitTest(point) else { return nil }
        return Self.isControlClick(NSApp.currentEvent) ? self : view
    }

    static func isControlClick(_ event: NSEvent?) -> Bool {
        event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true
    }

    /// On macOS 27 the table's gesture recognizers select a row but don't take the keyboard, so the arrow keys do
    /// nothing. Overriding this at all makes AppKit handle the mouse as it did before them, which does. Direct touches
    /// should then reach the table as a mouse.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let isBare = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if isBare, let key = event.specialKey, key == .leftArrow || key == .rightArrow, step(key == .leftArrow) { return }
        super.keyDown(with: event)
    }
}

private final class RowTableRowView: NSTableRowView {
    override func drawSeparator(in dirtyRect: NSRect) {
        guard !isSelected, !isNextRowSelected, let table = superview as? NSTableView,
              table.row(for: self) < table.numberOfRows - 1 else { return }
        let leading: CGFloat = 22, trailing: CGFloat = 16
        NSColor.separatorColor.setFill()
        NSRect(x: userInterfaceLayoutDirection == .rightToLeft ? trailing : leading, y: isFlipped ? bounds.maxY - 1 : bounds.minY,
               width: max(bounds.width - leading - trailing, 0), height: 1)
            .intersection(dirtyRect).fill(using: .sourceOver)
    }
}

private struct HostedRow<Content: View>: View {
    let content: Content
    var isProminent = false
    let showMenu: (() -> Void)?

    var body: some View {
        Group {
            if let showMenu { content.accessibilityAction(.showMenu, showMenu) } else { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .environment(\.backgroundProminence, isProminent ? .increased : .standard)
    }
}

private final class RowTableCell<Content: View>: NSTableCellView {
    private let host: NSHostingView<HostedRow<Content>>

    /// The row sets this as it's selected, and as the list gains or loses the focus.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { show(host.rootView) } }
    }

    init(_ row: HostedRow<Content>) {
        host = NSHostingView(rootView: row)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ row: HostedRow<Content>) {
        var row = row
        row.isProminent = backgroundStyle == .emphasized
        host.rootView = row
    }
}

private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Not used") }

    @objc private func run() { handler() }
}
