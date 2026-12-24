import Foundation

/// The order a git changed-file list is shown in.
enum GitFileSort: String, CaseIterable, Identifiable, Sendable {
    case name, largest, testsFirst

    static let key = "gitFileSort"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .name: return "Name"
        case .largest: return "Largest Change"
        case .testsFirst: return "Tests First"
        }
    }

    /// `files` arrive in git's order (by path), which Name keeps and the others fall back to.
    /// Largest Change goes by added plus deleted lines; files without counts (binary files,
    /// conflicts) come last.
    func apply(to files: [GitChangedFile]) -> [GitChangedFile] {
        func stable(_ precedes: (GitChangedFile, GitChangedFile) -> Bool) -> [GitChangedFile] {
            files.enumerated().sorted { lhs, rhs in
                if precedes(lhs.element, rhs.element) { return true }
                if precedes(rhs.element, lhs.element) { return false }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
        switch self {
        case .name: return files
        case .largest: return stable { ($0.lineStat?.changedLines ?? -1) > ($1.lineStat?.changedLines ?? -1) }
        case .testsFirst:
            var tests: [GitChangedFile] = [], others: [GitChangedFile] = []
            for file in files {
                if TestFile.isTest(file.path) { tests.append(file) } else { others.append(file) }
            }
            return tests + others
        }
    }
}

extension GitLineStat {
    /// Nil for a binary file.
    var changedLines: Int? { isBinary ? nil : (added ?? 0) + (deleted ?? 0) }
}

/// Tells test files from production code by the naming conventions of common languages.
enum TestFile {
    private static let folders: Set<String> = [
        "test", "tests", "__tests__", "spec", "specs", "testdata", "__snapshots__",
    ]
    /// Whole words that end or start a file's base name, after `.`, `_`, or `-`: `a.test.ts`,
    /// `a_test.go`, `test_a.py`, `a_spec.rb`.
    private static let words: Set<String> = ["test", "tests", "spec", "specs"]

    static func isTest(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let name = parts.last else { return false }
        for folder in parts.dropLast() where folders.contains(folder.lowercased()) || hasTestSuffix(folder) {
            return true
        }
        if name == "conftest.py" { return true }
        // Without the extension; a dotfile (`.test`) has none.
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return hasTestSuffix(name) }
        let base = name[..<dot]
        let pieces = base.split { $0 == "." || $0 == "_" || $0 == "-" }.map { $0.lowercased() }
        if pieces.count > 1, let first = pieces.first, let last = pieces.last,
           words.contains(last) || first == "test" { return true }
        return base.lowercased() == "test" || base.lowercased() == "tests" || hasTestSuffix(base)
    }

    /// `DiffTests`, `UserServiceTest`, `LoginSpec`: a capitalized last word, so not `latest`.
    private static func hasTestSuffix(_ name: Substring) -> Bool {
        ["Test", "Tests", "Spec", "Specs"].contains { name.hasSuffix($0) }
    }
}

/// Keeps the last result of a list computation, so a view body that reads its list several times, or
/// runs again for another reason, computes it once.
@MainActor
final class LastResult<Input: Equatable, Output> {
    private var last: (input: Input, output: Output)?

    func callAsFunction(_ input: Input, _ compute: (Input) -> Output) -> Output {
        // Comparing arrays that share storage, the usual case, is immediate.
        if let last, last.input == input { return last.output }
        let output = compute(input)
        last = (input, output)
        return output
    }
}
