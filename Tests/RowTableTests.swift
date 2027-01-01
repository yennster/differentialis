import AppKit
import SwiftUI
import Testing
@testable import Differentialis

@MainActor
@Suite("Row table")
struct RowTableTests {
    private struct Row: Identifiable, Equatable {
        let id: Int
        var isTall = false
    }

    @MainActor
    private final class Log {
        var made = 0
        var picked: [Int?] = []
        var steps: [Bool] = []
        var chosen: [Int] = []
    }

    /// A table in a window that's never shown, 10 or so rows tall.
    @MainActor
    private final class Fixture {
        let log = Log()
        let coordinator: RowTableCoordinator<Row, AnyView>
        let window: NSWindow
        var table: RowTableView { coordinator.table }

        init(_ rows: [Row], selection: Int? = nil) {
            coordinator = RowTableCoordinator(Self.list(rows, selection: selection, log: log))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 320), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = coordinator.scrollView
            layOut()
        }

        func update(_ rows: [Row], selection: Int? = nil, reveal: RevealRequest<Int>? = nil, focusCount: Int = 0,
                    bottom: CGFloat = 40) {
            coordinator.update(to: Self.list(rows, selection: selection, reveal: reveal, focusCount: focusCount,
                                             bottom: bottom, log: log))
            layOut()
        }

        func layOut() {
            window.layoutIfNeeded()
            table.layoutSubtreeIfNeeded()
        }

        /// The row at the top edge of what's in view, below the bar.
        var top: Int { table.row(at: NSPoint(x: 150, y: coordinator.scrollView.contentView.bounds.minY + 42)) }

        func press(_ key: NSEvent.SpecialKey, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let text = String(Character(key.unicodeScalar))
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      characters: text, charactersIgnoringModifiers: text,
                                                      isARepeat: false, keyCode: code))
            table.keyDown(with: event)
        }

        private static func list(_ rows: [Row], selection: Int?, reveal: RevealRequest<Int>? = nil, focusCount: Int = 0,
                                 bottom: CGFloat = 40, log: Log) -> RowTable<Row, AnyView> {
            RowTable(rows: rows, selection: selection, reveal: reveal, focusCount: focusCount,
                     insets: EdgeInsets(top: 30, leading: 0, bottom: bottom, trailing: 0),
                     kind: { $0.isTall ? 1 : 0 },
                     pick: { log.picked.append($0) },
                     step: { log.steps.append($0); return true },
                     menu: { row in row.id == 0 ? [] : [.action("Choose") { log.chosen.append(row.id) }, .separator] },
                     typeSelectText: { "name \($0.id)" }) { row in
                log.made += 1
                return AnyView(Text("\(row.id)").frame(height: row.isTall ? 40 : 20))
            }
        }
    }

    private func rows(_ ids: some Sequence<Int>) -> [Row] { ids.map { Row(id: $0) } }

    @Test("Going to the last of 50,000 rows, and clicking there, makes only the rows on screen")
    func farRows() {
        let all = rows(0..<50_000), fixture = Fixture(all)
        fixture.log.made = 0
        fixture.update(all, selection: 49_999, reveal: RevealRequest(49_999))
        let clip = fixture.coordinator.scrollView.contentView.bounds
        #expect(fixture.table.rect(ofRow: 49_999).maxY <= clip.maxY - 40)   // Clear of the bottom bar.
        #expect(fixture.table.selectedRow == 49_999)
        fixture.table.selectRowIndexes(IndexSet(integer: 49_995), byExtendingSelection: false)
        fixture.update(all, selection: 49_995)
        #expect(fixture.log.picked == [49_995])
        #expect(fixture.log.made < 200)
    }

    @Test("Rows can go in the same change as the bar below them, without leaving a blank or wrong row")
    func fewerWithoutBar() {
        let all = (0..<1_000).map { Row(id: $0, isTall: $0 % 3 == 0) }
        for left in [[], Array(all[..<5]), Array(all[..<900]), Array(all[..<100] + all[200...])] {
            let fixture = Fixture(all)
            fixture.update(all, reveal: RevealRequest(999))
            #expect(fixture.top > 900)
            fixture.update(left, bottom: 0)
            let table = fixture.table
            #expect(table.numberOfRows == left.count)
            let visible = Range(table.rows(in: table.visibleRect)) ?? 0..<0
            #expect(visible.isEmpty == left.isEmpty)
            for row in visible {
                #expect(table.view(atColumn: 0, row: row, makeIfNecessary: false) != nil)
                #expect(table.rect(ofRow: row).height == fixture.coordinator.tableView(table, heightOfRow: row))
            }
            #expect(fixture.coordinator.tableView(table, viewFor: nil, row: left.count) == nil)
        }
    }

    @Test("Rows above and below a change keep their place, and the selection isn't picked again")
    func changes() {
        let fixture = Fixture(rows(0..<1_000), selection: 500)
        fixture.update(rows(0..<1_000), selection: 500, reveal: RevealRequest(500))
        let top = fixture.top
        #expect(top > 400)
        for ids in [Array(0..<100) + Array(200..<1_000), Array(-5_000..<1_000), Array(300..<1_000), Array(0..<1_000)] {
            fixture.update(rows(ids), selection: 500)
            #expect(fixture.table.numberOfRows == ids.count)
            #expect(ids[fixture.top] == top)
            #expect(ids[fixture.table.selectedRow] == 500)
        }
        #expect(fixture.log.picked.isEmpty)
        // The topmost row in view goes, and the next one stays where it was.
        let next = fixture.table.rect(ofRow: top + 3).minY - fixture.coordinator.scrollView.contentView.bounds.minY
        let ids = Array(0..<50) + Array((top + 3)..<1_000)
        fixture.update(rows(ids), selection: 500)
        #expect(fixture.table.rect(ofRow: 50).minY - fixture.coordinator.scrollView.contentView.bounds.minY == next)
    }

    @Test("A row's menu has its items and runs them, and a row without items has none")
    func menu() throws {
        let fixture = Fixture(rows(0..<20), selection: 4)
        let menu = try #require(fixture.table.menu)
        let coordinator = fixture.coordinator
        coordinator.fill(menu, for: 4)
        #expect(menu.items.map(\.title) == ["Choose", ""])
        menu.performActionForItem(at: 0)
        #expect(fixture.log.chosen == [4])
        for row in [0, -1, 20] {
            coordinator.fill(menu, for: row)
            #expect(menu.items.isEmpty)
        }
        #expect(coordinator.tableView(fixture.table, typeSelectStringFor: nil, row: 7) == "name 7")
    }

    @Test("A folder comparison's rows are as tall as their kind")
    func folderRows() {
        func height(_ row: FolderTree.Row, _ layout: FolderList.Layout) -> CGFloat {
            let view = FolderListRow(row: row, layout: layout, sortKey: .path, aRoot: nil, bRoot: nil, item: nil,
                                     review: nil) { _, _ in }
            return NSHostingView(rootView: view).fittingSize.height
        }
        for layout in [FolderList.Layout.flat, .tree] {
            var heights: [Int: CGFloat] = [:]
            for path in ["file.swift", "Sources/App/file.png"] {
                for error in [nil, "Couldn’t compare"] {
                    let entry = FolderEntry(relativePath: path, status: .modified, isImage: path.hasSuffix("png"), error: error)
                    let row = FolderTree.Row(content: .file(entry), depth: 1), kind = FolderListRow.kind(of: row, in: layout)
                    let sample = FolderListRow.sample(of: row)
                    #expect(FolderListRow.kind(of: sample, in: layout) == kind)
                    #expect(height(sample, layout) == height(row, layout))
                    #expect(heights[kind, default: height(row, layout)] == height(row, layout))
                    heights[kind] = height(row, layout)
                }
            }
            #expect(heights.count == (layout == .flat ? 4 : 2))
        }
    }

    @Test("A list scrolled to its top stays there")
    func top() {
        let fixture = Fixture(rows(0..<1_000))
        #expect(fixture.top == 0)
        fixture.update(rows(-50..<1_000))
        #expect(fixture.top == 0)
        fixture.update(rows(0..<3))
        fixture.update(rows(-9_000..<1_000))
        #expect(fixture.top == 0)
    }

    @Test("Each kind of row has its own height, also when a row changes kind")
    func heights() {
        var list = rows(0..<20)
        list[3].isTall = true
        let fixture = Fixture(list)
        #expect(fixture.table.rect(ofRow: 2).height == 28)
        #expect(fixture.table.rect(ofRow: 3).height == 48)
        list[2].isTall = true
        list[3].isTall = false
        fixture.update(list)
        #expect(fixture.table.rect(ofRow: 2).height == 48)
        #expect(fixture.table.rect(ofRow: 3).height == 28)
    }

    @Test("Deselecting reports nothing picked, then shows the selection again")
    func deselecting() async throws {
        let fixture = Fixture(rows(0..<20), selection: 4)
        fixture.table.deselectAll(nil)
        #expect(fixture.log.picked == [nil])
        for _ in 0..<100 where fixture.table.selectedRow != 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.table.selectedRow == 4)
        #expect(fixture.log.picked == [nil])
    }

    @Test("The table handles the mouse without macOS 27's gesture recognizers, whose clicks don't take the focus")
    func overridesMouseDown() {
        let click = #selector(NSView.mouseDown(with:))
        #expect(RowTableView.instanceMethod(for: click) != NSTableView.instanceMethod(for: click))
    }

    @Test("Only a left click with the Control key goes to the table for its menu")
    func controlClick() throws {
        func goesToTable(_ type: NSEvent.EventType, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            RowTableView.isControlClick(try #require(NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        #expect(try goesToTable(.leftMouseDown, .control))
        #expect(try !goesToTable(.leftMouseDown))
        #expect(try !goesToTable(.leftMouseDown, .command))
        #expect(try !goesToTable(.leftMouseUp, .control))
        #expect(try !goesToTable(.rightMouseDown, .control))
        #expect(!RowTableView.isControlClick(nil))
    }

    @Test("The left and right arrow keys step, but not with a modifier; asking for the focus takes it")
    func keyboard() async throws {
        let fixture = Fixture(rows(0..<20), selection: 4)
        try fixture.press(.leftArrow, code: 123)
        try fixture.press(.rightArrow, code: 124)
        try fixture.press(.rightArrow, code: 124, .command)
        #expect(fixture.log.steps == [true, false])
        #expect(fixture.window.firstResponder !== fixture.table)
        fixture.update(rows(0..<20), selection: 4, focusCount: 1)
        for _ in 0..<100 where fixture.window.firstResponder !== fixture.table { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.window.firstResponder === fixture.table)
    }
}
