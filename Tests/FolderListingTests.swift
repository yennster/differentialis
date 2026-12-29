import Foundation
import Testing
@testable import Differentialis

/// Works a list out only when told to, so a test decides what happens meanwhile.
@MainActor
private final class HeldWork {
    private(set) var queries: [String] = []
    private(set) var orders: [FolderList.Order] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    func contents(_ request: FolderList.Request) async -> FolderList.Contents {
        queries.append(request.filter.query)
        orders.append(request.entriesOrder)
        await withCheckedContinuation { continuation in
            held.append(continuation)
            arrivals.forEach { $0.resume() }
            arrivals = []
        }
        return FolderList.Contents(request)
    }

    /// Lets the work in progress finish, once it has started.
    func finishOne() async {
        if held.isEmpty { await withCheckedContinuation { arrivals.append($0) } }
        held.removeFirst().resume()
    }

    func waitUntilStarted() async {
        if held.isEmpty { await withCheckedContinuation { arrivals.append($0) } }
    }
}

@Suite("Folder list updates", .timeLimit(.minutes(1)))
@MainActor
struct FolderListingTests {
    private func entry(_ path: String, size: Int64? = nil) -> FolderEntry {
        FolderEntry(relativePath: path, status: .modified, isImage: false, size: size)
    }

    private func listing(_ paths: [String], layout: FolderList.Layout = .flat) async -> (FolderListing, HeldWork) {
        let work = HeldWork()
        let listing = FolderListing { await work.contents($0) }
        listing.setLayout(layout)
        if layout != .flat { await work.finishOne() }
        await listing.settled()
        listing.replace(entries: paths.map { entry($0) }, sortedBy: .init(), issueCount: 0) { _ in }
        await work.finishOne()
        await listing.settled()
        return (listing, work)
    }

    @Test("a result that something newer was asked after is never shown")
    func stale() async {
        let (listing, work) = await listing(["a", "ab", "abc"])
        listing.filter.query = "ab"
        await work.waitUntilStarted()
        #expect(listing.filter.query == "ab" && listing.shown.filter.query.isEmpty && listing.shown.rows.count == 3)
        listing.filter.query = "abc"
        await work.finishOne()
        await work.waitUntilStarted()
        #expect(listing.shown.filter.query.isEmpty && listing.shown.rows.count == 3)
        await work.finishOne()
        await listing.settled()
        #expect(listing.shown.filter.query == "abc" && listing.shown.rows.map(\.id) == ["abc"])
    }

    @Test("requests made while one is worked on become a single next one")
    func coalesced() async {
        let (listing, work) = await listing(["a", "abcd"])
        for query in ["a", "ab", "abc", "abcd"] {
            listing.filter.query = query
            await work.waitUntilStarted()
        }
        await work.finishOne()
        await work.finishOne()
        await listing.settled()
        #expect(work.queries == ["", "a", "abcd"])
        #expect(listing.shown.rows.map(\.id) == ["abcd"])
    }

    @Test("a filter changed while new entries are prepared applies to them, and they're announced once")
    func replaceAndFilter() async {
        let (listing, work) = await listing(["old"])
        var announced: [[String]] = []
        listing.replace(entries: [entry("new"), entry("newer")], sortedBy: .init(), issueCount: 2) {
            announced.append($0.rows.map(\.id))
        }
        await work.waitUntilStarted()
        listing.filter.query = "newer"
        await work.finishOne()
        #expect(announced.isEmpty && listing.shown.rows.map(\.id) == ["old"])
        await work.finishOne()
        await listing.settled()
        listing.filter.query = ""
        await work.finishOne()
        await listing.settled()
        #expect(announced == [["newer"]])
        #expect(listing.shown.rows.count == 2 && listing.shown.issueCount == 2)
    }

    @Test("clearing takes effect at once and drops entries on their way")
    func clear() async {
        let (listing, work) = await listing(["old"])
        listing.replace(entries: [entry("new")], sortedBy: .init(), issueCount: 0) { _ in
            Issue.record("Dropped entries were announced")
        }
        await work.waitUntilStarted()
        listing.clear()
        #expect(listing.shown.entries.isEmpty)
        await work.finishOne()
        await work.finishOne()
        await listing.settled()
        #expect(listing.shown.entries.isEmpty && listing.shown.placeholder == .empty)
    }

    @Test("folders collapsed while a new list is prepared stay collapsed in it")
    func collapseMeanwhile() async {
        let (listing, work) = await listing(["a/x", "b/y"], layout: .tree)
        listing.replace(entries: [entry("a/x"), entry("a/z"), entry("b/y")], sortedBy: .init(), issueCount: 0) { _ in }
        await work.waitUntilStarted()
        listing.collapse { $0.collapseAll() }
        #expect(listing.shown.rows.map(\.id) == ["a/", "b/"])
        await work.finishOne()
        await listing.settled()
        #expect(listing.shown.entries.count == 3 && listing.shown.rows.map(\.id) == ["a/", "b/"])
    }

    @Test("a sort is kept when the filter changes while it runs")
    func sortKept() async {
        let (listing, work) = await listing(["a/z", "b/y", "c/x"])
        listing.sort(by: .init(key: .name))
        await work.waitUntilStarted()
        listing.filter.query = "/"
        await work.finishOne()
        await work.finishOne()
        await listing.settled()
        #expect(work.orders.suffix(2) == [.init(), .init(key: .name)])
        #expect(listing.shown.rows.map(\.id) == ["c/x", "b/y", "a/z"])
    }

    @Test("folders collapsed before a search are collapsed again after it, and those in results are forgotten")
    func collapseAcrossFilters() async {
        let listing = FolderListing()
        listing.setLayout(.tree)
        listing.replace(entries: [entry("a/x"), entry("b/x")], sortedBy: .init(), issueCount: 0) { _ in }
        await listing.settled()
        listing.collapse { $0.collapseAll() }
        listing.filter.query = "x"
        await listing.settled()
        #expect(listing.shown.rows.count == 4)
        listing.collapse { $0.collapseAll() }
        listing.filter.changesOnly = false
        await listing.settled()
        #expect(listing.shown.rows.count == 2)
        listing.filter.query = "/x"
        await listing.settled()
        #expect(listing.shown.rows.count == 4)
        listing.filter.clear()
        await listing.settled()
        #expect(listing.shown.rows.count == 2)
    }

    @Test("entries sorted before the order changed are sorted again")
    func order() async {
        let listing = FolderListing()
        let bySize = FolderList.Order(key: .size, ascending: false)
        listing.sort(by: bySize)
        listing.replace(entries: [entry("a", size: 1), entry("b", size: 3), entry("c", size: 2)],
                        sortedBy: .init(), issueCount: 0) { _ in }
        await listing.settled()
        #expect(listing.shown.rows.map(\.id) == ["b", "c", "a"])
        listing.sort(by: .init())
        listing.filter.query = " "
        await listing.settled()
        #expect(listing.shown.rows.map(\.id) == ["a", "b", "c"])
        #expect(listing.shown.entries.map(\.id) == ["a", "b", "c"])
    }
}
