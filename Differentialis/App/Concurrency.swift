import Foundation

/// Runs blocking work — git subprocesses (`Process.waitUntilExit`), file I/O, image decoding,
/// large diffs — off the main actor and delivers the result back on the caller's actor.
///
/// None of that work may run on the main thread: it freezes the UI, and worse, `waitUntilExit`
/// pumps the run loop, which re-enters SwiftUI's update cycle and crashes with EXC_BAD_ACCESS.
/// Wrap the blocking call in `await offMain { … }` and assign the result afterwards (back on the
/// main actor) — see RepositoryView / AppModel / TextComparisonView for the pattern.
func offMain<T: Sendable>(_ work: @Sendable @escaping () -> T) async -> T {
    await Task.detached(priority: .userInitiated, operation: work).value
}

/// `offMain` for work whose result the caller drops once it is cancelled: cancelling the caller
/// cancels the work too, and diffs inside it stop early (`DiffCancellation`). A cancelled call's
/// result is unreliable, so check `Task.isCancelled` after the await and discard it.
func offMainCancellable<T: Sendable>(_ work: @Sendable @escaping () -> T) async -> T {
    let task = Task.detached(priority: .userInitiated) {
        DiffCancellation.$enabled.withValue(true) { work() }
    }
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
}

/// `offMain` for work that can take gigabytes: runs one call at a time in the whole app, so calls that
/// were superseded but haven't noticed yet, or other windows, can't add up. Waiting calls don't hold a
/// thread. Work should check for cancellation first, since it may have waited, and shouldn't wait for
/// git or a disk, which would hold up everyone else.
final class LargeWork: Sendable {
    static let decoding = LargeWork("differentialis.image-decoding")
    static let copying = LargeWork("differentialis.image-copying")
    static let rendering = LargeWork("differentialis.image-rendering")

    private let queue: DispatchQueue

    init(_ label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated, autoreleaseFrequency: .workItem)
    }

    func run<T: Sendable>(_ work: @Sendable @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

/// Carries a value that isn't `Sendable` (e.g. AppKit `NSImage`) across an actor hop. Safe only
/// when the value isn't mutated concurrently — here we just hand a freshly-decoded image back.
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Tracks the newest request for each key, so async work that a newer request (or a cancel)
/// superseded can tell its result is stale and drop it.
struct LatestRequests<Key: Hashable> {
    private var pending: [Key: UUID] = [:]

    func isPending(_ key: Key) -> Bool { pending[key] != nil }

    /// Starts a request for `key`, superseding any earlier one.
    mutating func begin(_ key: Key) -> UUID {
        let request = UUID()
        pending[key] = request
        return request
    }

    /// True when `request` is still the newest for `key`; it is then no longer pending.
    mutating func finish(_ key: Key, _ request: UUID) -> Bool {
        guard pending[key] == request else { return false }
        pending[key] = nil
        return true
    }

    /// Drops the pending request for `key`, so its result is ignored when it finishes.
    mutating func cancel(_ key: Key) { pending[key] = nil }
}
