import Foundation
import Testing
@testable import Differentialis

@Suite("Sidebar order and close selection")
struct SidebarOrderTests {
    private let p1 = UUID(), p2 = UUID(), orphan = UUID(), c1 = UUID(), c2 = UUID()

    @Test("Project changesets come first in project order, then comparisons, then orphan changesets")
    func openItemsOrder() {
        let items = SidebarOrder.openItems(
            projectPaths: ["/repo/one", "/repo/two"],
            comparisons: [c1, c2],
            changesets: [(id: orphan, repoPath: "/elsewhere"),
                         (id: p2, repoPath: "/repo/two"),
                         (id: p1, repoPath: "/repo/one")])
        #expect(items == [.changeset(p1), .changeset(p2), .comparison(c1), .comparison(c2),
                          .changeset(orphan)])
    }

    @Test("File histories follow their project's changesets, and orphans follow orphan changesets")
    func fileHistoryOrder() {
        let h1 = UUID(), hOrphan = UUID()
        let items = SidebarOrder.openItems(
            projectPaths: ["/repo/one", "/repo/two"],
            comparisons: [c1],
            changesets: [(id: orphan, repoPath: "/elsewhere"), (id: p1, repoPath: "/repo/one")],
            fileHistories: [(id: hOrphan, repoPath: "/elsewhere"), (id: h1, repoPath: "/repo/one")])
        #expect(items == [.changeset(p1), .fileHistory(h1), .comparison(c1), .changeset(orphan),
                          .fileHistory(hOrphan)])
        #expect(SidebarOrder.neighbor(of: .fileHistory(h1), afterClosing: [.fileHistory(h1)], in: items)
                == .comparison(c1))
    }

    @Test("A project listed twice doesn't list its changesets twice")
    func duplicateProjectPath() {
        let items = SidebarOrder.openItems(projectPaths: ["/repo/one", "/repo/one"], comparisons: [],
                                           changesets: [(id: p1, repoPath: "/repo/one")])
        #expect(items == [.changeset(p1)])
    }

    @Test("Closing selects the item below, else the one above, else nothing")
    func neighbor() {
        let order = [1, 2, 3]
        #expect(SidebarOrder.neighbor(of: 1, afterClosing: [1], in: order) == 2)
        #expect(SidebarOrder.neighbor(of: 2, afterClosing: [2], in: order) == 3)
        #expect(SidebarOrder.neighbor(of: 3, afterClosing: [3], in: order) == 2)
        #expect(SidebarOrder.neighbor(of: 1, afterClosing: [1], in: [1]) == nil)
        #expect(SidebarOrder.neighbor(of: 4, afterClosing: [4], in: order) == nil)
        #expect(SidebarOrder.neighbor(of: 1, afterClosing: [1], in: [Int]()) == nil)
    }

    @Test("Closing several skips the others being closed, below first, then above")
    func neighborSkipsClosing() {
        let order = [1, 2, 3, 4, 5]
        #expect(SidebarOrder.neighbor(of: 2, afterClosing: [2, 3, 4], in: order) == 5)
        #expect(SidebarOrder.neighbor(of: 3, afterClosing: [2, 3, 4, 5], in: order) == 1)
        #expect(SidebarOrder.neighbor(of: 3, afterClosing: Set(order), in: order) == nil)
    }

    @Test("Closing the last comparison moves up across sections to a project changeset")
    func neighborAcrossSections() {
        let order = SidebarOrder.openItems(projectPaths: ["/repo/one"], comparisons: [c1],
                                           changesets: [(id: p1, repoPath: "/repo/one")])
        #expect(SidebarOrder.neighbor(of: .comparison(c1), afterClosing: [.comparison(c1)], in: order)
                == .changeset(p1))
        #expect(SidebarOrder.neighbor(of: .changeset(p1), afterClosing: [.changeset(p1)], in: order)
                == .comparison(c1))
    }

    @Test("Close All of the Open section falls back to a project changeset left open")
    func closeAllOpenSection() {
        let order = SidebarOrder.openItems(projectPaths: ["/repo/one"], comparisons: [c1, c2],
                                           changesets: [(id: p1, repoPath: "/repo/one"),
                                                        (id: orphan, repoPath: "/elsewhere")])
        let closing: Set<SidebarOrder.Item> = [.comparison(c1), .comparison(c2), .changeset(orphan)]
        #expect(SidebarOrder.neighbor(of: .comparison(c2), afterClosing: closing, in: order) == .changeset(p1))
    }
}
