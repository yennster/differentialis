import Foundation
import Observation

/// The folder list on screen, and what's been asked of it since. Filtering, sorting, and building the
/// tree take long enough in a folder of tens of thousands of files to hold up typing, so they run off
/// the main actor while the list stays as it was. Collapsing folders only picks among rows that are
/// already worked out, so that happens at once, on the main actor.
///
/// One request is worked on at a time, and whatever was asked for meanwhile is next, so fast typing
/// never piles up work. A result is shown only if nothing newer was asked for: while typing goes on
/// faster than the list can be worked out, it waits for a pause.
@MainActor
@Observable
final class FolderListing {
    typealias Work = @Sendable (FolderList.Request) async -> FolderList.Contents

    /// What's on screen. Collapsing folders acts on it at once.
    private(set) var shown = FolderList()
    /// What the filter controls say, which `shown` catches up with.
    var filter = FolderList.Filter() {
        didSet { if filter != oldValue { request.filter = filter; update() } }
    }

    @ObservationIgnored private var request = FolderList.Request()
    /// Counts what was asked for, to tell whether a result is still the newest.
    @ObservationIgnored private var revision = 0
    /// Counts how often the entries were replaced.
    @ObservationIgnored private var entriesRevision = 0
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var whenShown: ((FolderList) -> Void)?
    @ObservationIgnored private let work: Work

    init(work: @escaping Work = { request in await offMain { FolderList.Contents(request) } }) {
        self.work = work
    }

    func setLayout(_ layout: FolderList.Layout) {
        guard layout != request.layout else { return }
        request.layout = layout
        update()
    }

    func sort(by order: FolderList.Order) {
        guard order != request.order else { return }
        request.order = order
        update()
    }

    /// `entries` arrive sorted by `order`, and are sorted again if the list's order changed since.
    /// `whenShown` runs as they appear, before anything is drawn, unless other entries replace them first.
    func replace(entries: [FolderEntry], sortedBy order: FolderList.Order, issueCount: Int,
                 whenShown: @escaping (FolderList) -> Void) {
        request.entries = entries
        request.entriesOrder = order
        request.issueCount = issueCount
        entriesRevision += 1
        self.whenShown = whenShown
        update()
    }

    /// Empties the list at once, and drops entries that haven't been shown yet.
    func clear() {
        request.entries = []
        request.issueCount = 0
        entriesRevision += 1
        whenShown = nil
        revision += 1
        shown.show(FolderList.Contents(request))
    }

    /// Collapses or opens folders in the list on screen.
    @discardableResult
    func collapse<T>(_ change: (inout FolderList) -> T) -> T { change(&shown) }

    /// Returns once the list shows everything asked for.
    func settled() async { await worker?.value }

    private func update() {
        revision += 1
        guard worker == nil else { return }
        worker = Task {
            var started: Int
            repeat {
                started = revision
                let entries = entriesRevision
                request.collapsed = shown.collapsed(under: request.filter)
                let contents = await work(request)
                if entries == entriesRevision {   // Sorting them can take the longest, so it's kept.
                    request.entries = contents.request.entries
                    request.entriesOrder = contents.request.entriesOrder
                }
                if started == revision { show(contents) }
            } while started != revision
            worker = nil
        }
    }

    private func show(_ contents: FolderList.Contents) {
        shown.show(contents)
        let whenShown = whenShown
        self.whenShown = nil
        whenShown?(shown)
    }
}
