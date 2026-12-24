import Foundation

/// Lets `Comparison` compile on Linux. The real `MergeSession` needs `UndoManager` and the file
/// watcher, so tests that use one run only on a Mac (`#if canImport(AppKit)`).
final class MergeSession: Hashable {
    init(base: ComparisonSource, left: ComparisonSource, right: ComparisonSource, output: URL?) {}

    static func == (lhs: MergeSession, rhs: MergeSession) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
