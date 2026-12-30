import SwiftUI

/// A list row's reviewed state and what clicking its check does.
struct RowReview {
    var isReviewed: Bool
    var toggle: () -> Void

    var menuTitle: String { isReviewed ? "Mark as Not Reviewed" : "Mark as Reviewed" }
}

/// The check at the end of a changed file's row.
struct ReviewToggle: View {
    let review: RowReview
    /// Increased on a selected row, whose background is the color the check normally has.
    @Environment(\.backgroundProminence) private var prominence

    private var tint: Color {
        if prominence == .increased { return .white }
        return review.isReviewed ? Theme.brand : Color.secondary.opacity(0.6)
    }

    var body: some View {
        Button(action: review.toggle) {
            Image(systemName: review.isReviewed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("\(review.menuTitle) (⌥⌘R)")
        .accessibilityLabel(review.menuTitle)
        .accessibilityValue(review.isReviewed ? "Reviewed" : "Not reviewed")
    }
}

extension View {
    /// Quiets a reviewed row, so what's left stands out.
    func dimmed(whenReviewed review: RowReview?) -> some View {
        modifier(ReviewedDimming(isReviewed: review?.isReviewed == true))
    }
}

private struct ReviewedDimming: ViewModifier {
    let isReviewed: Bool
    @Environment(\.backgroundProminence) private var prominence

    /// Dimmed text would be hard to read on the selection color a list has while it's focused.
    func body(content: Content) -> some View {
        content.opacity(isReviewed && prominence != .increased ? 0.5 : 1)
    }
}

/// A row to bring into view; each request is new, so asking for the same row again works.
struct RevealRequest<ID: Hashable>: Equatable {
    let id: ID
    private let token = UUID()

    init(_ id: ID) { self.id = id }
}

extension View {
    /// Scrolls a `List` to a row selected from the menu: changing a list's selection in code doesn't.
    func scrolls<ID: Hashable>(to request: RevealRequest<ID>?) -> some View {
        ScrollViewReader { proxy in
            self.onChange(of: request) { _, request in
                if let request { proxy.scrollTo(request.id) }
            }
        }
    }
}

/// A file list's header count: how many files, or how far along the review is once one is marked.
enum ReviewCount {
    static func label(shown: Int, reviewed: Int, total: Int) -> String {
        reviewed > 0 ? "\(reviewed) of \(total) reviewed" : "\(shown) file\(shown == 1 ? "" : "s")"
    }
}

/// Reviewed marks for one list of git rows: what each row shows and what the menu commands do.
@MainActor
struct GitReview {
    let repo: GitRepository
    let list: ReviewList
    let model: AppModel
    /// Reloads the list. Asked for when a file changed on disk since it loaded, so the person sees
    /// the content before they can mark it.
    let refresh: () -> Void
    private let scope: String

    init(repo: GitRepository, list: ReviewList, model: AppModel, refresh: @escaping () -> Void) {
        self.repo = repo
        self.list = list
        self.model = model
        self.refresh = refresh
        scope = repo.reviewScope
    }

    private var marks: ReviewMarks { model.reviewed }

    func isReviewed(_ file: GitChangedFile) -> Bool {
        guard !marks.changes.isEmpty, let item = repo.reviewItem(for: file) else { return false }
        return list.isReviewed(item, scope: scope, marks: marks)
    }

    /// Looks again at a file that was just opened (see `ReviewList.recheck`).
    func recheck(_ file: GitChangedFile?) {
        guard let item = file.flatMap({ repo.reviewItem(for: $0) }) else { return }
        Task { await list.recheck([item], reader: repo, marks: marks) }
    }

    func row(for file: GitChangedFile) -> RowReview? {
        guard let item = repo.reviewItem(for: file) else { return nil }
        let reviewed = isReviewed(file)
        return RowReview(isReviewed: reviewed) {
            Task {
                let outcome = await list.setReviewed(!reviewed, item, reader: repo, marks: marks)
                if outcome == .changedOnDisk { refresh() }
                if let message = outcome.message(for: item.path) { model.errorMessage = message }
            }
        }
    }

    func reviewedCount(in files: [GitChangedFile]) -> Int { reviewed(in: files).count }

    /// Checks only the files whose path has a mark: working out what a row compares takes too long to
    /// do for every file of a very large list each time the view is drawn.
    private func reviewed(in files: [GitChangedFile]) -> [GitChangedFile] {
        guard !marks.changes.isEmpty else { return [] }
        let marked = marks.markedPaths(in: scope)
        return files.filter { marked.contains($0.path) && isReviewed($0) }
    }

    /// `shown` is the list top to bottom, as filtered and sorted.
    func commands(current: GitChangedFile?, shown: [GitChangedFile],
                  select: @escaping (GitChangedFile.ID) -> Void) -> ReviewCommandActions {
        let done = Set(reviewed(in: shown).map(\.id))
        let next = ReviewOrder.nextUnreviewed(after: current?.id, in: shown.map(\.id), isReviewed: done.contains)
        return ReviewCommandActions(current: current.flatMap { row(for: $0) }, selectNextUnreviewed: next.map { id in { select(id) } })
    }
}
