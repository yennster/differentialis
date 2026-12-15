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

    @Test("A project listed twice doesn't list its changesets twice")
    func duplicateProjectPath() {
        let items = SidebarOrder.openItems(projectPaths: ["/repo/one", "/repo/one"], comparisons: [],
                                           changesets: [(id: p1, repoPath: "/repo/one")])
        #expect(items == [.changeset(p1)])
    }

    @Test("Closing selects the item below, else the one above, else nothing")
    func neighbor() {
        let order = [1, 2, 3]
        #expect(SidebarOrder.neighbor(afterClosing: 1, in: order) == 2)
        #expect(SidebarOrder.neighbor(afterClosing: 2, in: order) == 3)
        #expect(SidebarOrder.neighbor(afterClosing: 3, in: order) == 2)
        #expect(SidebarOrder.neighbor(afterClosing: 1, in: [1]) == nil)
        #expect(SidebarOrder.neighbor(afterClosing: 4, in: order) == nil)
        #expect(SidebarOrder.neighbor(afterClosing: 1, in: [Int]()) == nil)
    }

    @Test("Closing the last comparison moves up across sections to a project changeset")
    func neighborAcrossSections() {
        let order = SidebarOrder.openItems(projectPaths: ["/repo/one"], comparisons: [c1],
                                           changesets: [(id: p1, repoPath: "/repo/one")])
        #expect(SidebarOrder.neighbor(afterClosing: .comparison(c1), in: order) == .changeset(p1))
        #expect(SidebarOrder.neighbor(afterClosing: .changeset(p1), in: order) == .comparison(c1))
    }
}
