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

/// The changed files of one folder, under its own header in the working copy's list.
struct ChangedFolder: Identifiable {
    /// Relative to the repository; empty for its top level.
    var path: String
    var files: [GitChangedFile]

    /// The most folders a list opens with as sections, whose headers stay in view while scrolling. SwiftUI
    /// goes through every section on each click, so past this a header is a row like the others.
    static let sectionLimit = 500

    /// Whether to show `files` as sections. Changing style loses the place in the list, so a refresh keeps
    /// the one on screen (`current`) unless there are now far too many folders for it.
    static func usesSections(for files: [GitChangedFile], keeping current: Bool? = nil) -> Bool {
        if current == false { return false }
        return Set(files.map(folder)).count <= (current == true ? 2 : 1) * sectionLimit
    }

    var id: String { path }
    var title: String { path.isEmpty ? "/" : path }

    /// Folders in path order, each with its files in path order.
    static func grouping(_ files: [GitChangedFile]) -> [ChangedFolder] {
        let groups = Dictionary(grouping: files, by: folder)
        return groups.map { ChangedFolder(path: String($0.key), files: $0.value.sorted { $0.path < $1.path }) }
            .sorted { $0.path < $1.path }
    }

    /// Swift's own string slicing: NSString's path methods took over a second for 50,000 files.
    private static func folder(of file: GitChangedFile) -> Substring {
        // Git lists a repository inside this one as `folder/`.
        let path = file.path.hasSuffix("/") ? file.path.dropLast() : file.path[...]
        return path.utf8.lastIndex(of: UInt8(ascii: "/")).map { path[..<$0] } ?? ""
    }
}

/// A line of a list that shows folder headers and files as rows of one kind.
enum ChangedFileRow: Identifiable {
    case folder(ChangedFolder)
    case file(GitChangedFile)

    /// A file's ID starts with its status letter and a separator, so a folder's never equals one.
    var id: String {
        switch self {
        case .folder(let folder): return folder.path + "/"
        case .file(let file): return file.id
        }
    }

    var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }

    static func rows(_ folders: [ChangedFolder]) -> [ChangedFileRow] {
        folders.flatMap { folder in [.folder(folder)] + folder.files.map(ChangedFileRow.file) }
    }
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
