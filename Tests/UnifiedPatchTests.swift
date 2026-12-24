import Foundation
import Testing
@testable import Differentialis

@Suite("Unified patch export")
struct UnifiedPatchTests {
    private let plain = UnifiedPatch.Header.plain(oldLabel: "A", newLabel: "B")

    @Test("a one-line change gets standard headers, hunk ranges, and three lines of context")
    func singleChange() {
        let old = (1...9).map { "line \($0)\n" }.joined()
        let new = old.replacingOccurrences(of: "line 5\n", with: "line five\n")
        let patch = UnifiedPatch.format(old, new, header: .git(oldPath: "src/a.txt", newPath: "src/a.txt"))
        #expect(patch == """
            diff --git a/src/a.txt b/src/a.txt
            --- a/src/a.txt
            +++ b/src/a.txt
            @@ -2,7 +2,7 @@
             line 2
             line 3
             line 4
            -line 5
            +line five
             line 6
             line 7
             line 8

            """)
    }

    @Test("identical texts give an empty patch")
    func identical() {
        #expect(UnifiedPatch.format("a\nb\n", "a\nb\n", header: plain) == "")
        #expect(UnifiedPatch.format("", "", header: plain) == "")
    }

    @Test("changes within twice the context share a hunk; farther apart they split")
    func hunkGrouping() {
        let old = (1...30).map { "\($0)\n" }.joined()
        var lines = (1...30).map { "\($0)" }
        lines[4] = "five"     // line 5
        lines[10] = "eleven"  // line 11: 5 unchanged lines between, under 2 × 3, so joined
        lines[24] = "x"       // line 25: far away, its own hunk
        let new = lines.map { $0 + "\n" }.joined()
        let hunks = UnifiedPatch.hunks(old, new)
        #expect(hunks.map(\.header) == ["@@ -2,13 +2,13 @@", "@@ -22,7 +22,7 @@"])

        // Exactly 2 × context unchanged lines still join (their context would touch).
        var touching = (1...20).map { "\($0)" }
        touching[4] = "a"   // line 5
        touching[11] = "b"  // line 12: 6 unchanged lines between
        #expect(UnifiedPatch.hunks(old, touching.map { $0 + "\n" }.joined() + (21...30).map { "\($0)\n" }.joined()).count == 1)
        touching[11] = "12"
        touching[12] = "b"  // line 13: 7 unchanged lines between
        #expect(UnifiedPatch.hunks(old, touching.map { $0 + "\n" }.joined() + (21...30).map { "\($0)\n" }.joined()).count == 2)
    }

    @Test("context is configurable, including zero")
    func configurableContext() {
        let old = "1\n2\n3\n4\n5\n"
        let new = "1\n2\nthree\n4\n5\n"
        #expect(UnifiedPatch.hunks(old, new, context: 0).map(\.header) == ["@@ -3 +3 @@"])
        #expect(UnifiedPatch.hunks(old, new, context: 1).map(\.header) == ["@@ -2,3 +2,3 @@"])
        #expect(UnifiedPatch.hunks(old, new, context: 10).map(\.header) == ["@@ -1,5 +1,5 @@"])
    }

    @Test("pure insertions and deletions name the line before an empty range")
    func emptyRanges() {
        #expect(UnifiedPatch.hunks("a\nb\n", "a\nnew\nb\n", context: 0).map(\.header) == ["@@ -1,0 +2 @@"])
        #expect(UnifiedPatch.hunks("a\nold\nb\n", "a\nb\n", context: 0).map(\.header) == ["@@ -2 +1,0 @@"])
        #expect(UnifiedPatch.hunks("", "a\nb\n").map(\.header) == ["@@ -0,0 +1,2 @@"])
        #expect(UnifiedPatch.hunks("a\n", "").map(\.header) == ["@@ -1 +0,0 @@"])
    }

    @Test("a missing final newline is marked on the side that lacks it")
    func noNewlineAtEnd() {
        #expect(UnifiedPatch.format("a\nb", "a\nb\n", header: plain) == """
            --- A
            +++ B
            @@ -1,2 +1,2 @@
             a
            -b
            \\ No newline at end of file
            +b

            """)
        #expect(UnifiedPatch.format("a\n", "a\nb", header: plain) == """
            --- A
            +++ B
            @@ -1 +1,2 @@
             a
            +b
            \\ No newline at end of file

            """)
        // Both sides lack it: the unchanged last line is context, marked once.
        #expect(UnifiedPatch.format("x\nend", "y\nend", header: plain) == """
            --- A
            +++ B
            @@ -1,2 +1,2 @@
            -x
            +y
             end
            \\ No newline at end of file

            """)
    }

    @Test("CRLF line endings stay in the patch lines")
    func crlf() {
        let patch = UnifiedPatch.format("a\r\nb\r\n", "a\r\nc\r\n", header: plain)
        #expect(patch == "--- A\n+++ B\n@@ -1,2 +1,2 @@\n a\r\n-b\r\n+c\r\n")
        // A line-ending-only change is a change.
        #expect(UnifiedPatch.hunks("a\r\n", "a\n").count == 1)
    }

    @Test("line-matching options don't apply: whitespace and case changes are in the patch")
    func alwaysExact() {
        #expect(UnifiedPatch.hunks("Hello\n", "hello  \n").count == 1)
    }

    @Test("git headers for added, deleted, and renamed files")
    func gitHeaders() {
        #expect(UnifiedPatch.format("", "hi\n", header: .git(oldPath: nil, newPath: "new.txt")) == """
            diff --git a/new.txt b/new.txt
            new file mode 100644
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1 @@
            +hi

            """)
        #expect(UnifiedPatch.format("bye\n", "", header: .git(oldPath: "old.txt", newPath: nil)) == """
            diff --git a/old.txt b/old.txt
            deleted file mode 100644
            --- a/old.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye

            """)
        #expect(UnifiedPatch.format("x\n", "y\n", header: .git(oldPath: "old.txt", newPath: "dir/new.txt")) == """
            diff --git a/old.txt b/dir/new.txt
            rename from old.txt
            rename to dir/new.txt
            --- a/old.txt
            +++ b/dir/new.txt
            @@ -1 +1 @@
            -x
            +y

            """)
        // No content change: the extended header alone still describes it.
        #expect(UnifiedPatch.format("same\n", "same\n", header: .git(oldPath: "a.txt", newPath: "b.txt"))
                == "diff --git a/a.txt b/b.txt\nrename from a.txt\nrename to b.txt\n")
        #expect(UnifiedPatch.format("", "", header: .git(oldPath: nil, newPath: "empty.txt"))
                == "diff --git a/empty.txt b/empty.txt\nnew file mode 100644\n")
        #expect(UnifiedPatch.format("same\n", "same\n", header: .git(oldPath: "a.txt", newPath: "a.txt")) == "")
    }

    @Test("git headers carry file modes: executables, links, permission changes, and type changes")
    func gitModes() {
        #expect(UnifiedPatch.format("", "x\n", header: .git(oldPath: nil, newPath: "run", newMode: "100755"))
                .contains("\nnew file mode 100755\n"))
        #expect(UnifiedPatch.format("x\n", "", header: .git(oldPath: "run", newPath: nil, oldMode: "100755"))
                .contains("\ndeleted file mode 100755\n"))
        let chmod = UnifiedPatch.Header.git(oldPath: "run", newPath: "run", oldMode: "100644", newMode: "100755")
        let chmodLines = "diff --git a/run b/run\nold mode 100644\nnew mode 100755\n"
        #expect(UnifiedPatch.format("x\n", "x\n", header: chmod) == chmodLines)
        #expect(UnifiedPatch.format("x\n", "y\n", header: chmod).hasPrefix(chmodLines + "--- a/run\n"))
        // One change alone leaves the permissions out.
        #expect(UnifiedPatch.format("x\n", "y\n", header: chmod, onlyHunkCovering: (old: 1, new: 1))
                .hasPrefix("diff --git a/run b/run\n--- a/run\n"))
        #expect(UnifiedPatch.format("x\n", "x\n", header: .git(oldPath: "run", newPath: "run",
                                                             oldMode: "100755", newMode: "100755")) == "")
        // A file that became a link is deleted and added.
        let retyped = UnifiedPatch.format("x\n", "target", header: .git(oldPath: "a", newPath: "a",
                                                                      oldMode: "100644", newMode: "120000"))
        #expect(retyped.contains("deleted file mode 100644\n--- a/a\n+++ /dev/null\n"))
        #expect(retyped.contains("new file mode 120000\n--- /dev/null\n+++ b/a\n"))
    }

    @Test("paths with quotes, backslashes, or control characters are C-quoted like git's")
    func quoting() {
        #expect(UnifiedPatch.quoted("plain/path name.txt") == "plain/path name.txt")
        #expect(UnifiedPatch.quoted("café.txt") == "café.txt")
        #expect(UnifiedPatch.quoted("a\"b") == "\"a\\\"b\"")
        #expect(UnifiedPatch.quoted("a\\b") == "\"a\\\\b\"")
        #expect(UnifiedPatch.quoted("tab\there") == "\"tab\\there\"")
        #expect(UnifiedPatch.quoted("bell\u{1}é") == "\"bell\\001é\"")
    }

    @Test("only the hunk covering the current change's line is kept when asked")
    func singleHunk() {
        let old = (1...30).map { "\($0)\n" }.joined()
        var lines = (1...30).map { "\($0)" }
        lines[2] = "three"
        lines[24] = "twenty-five"
        let new = lines.map { $0 + "\n" }.joined()
        let second = UnifiedPatch.format(old, new, header: plain, onlyHunkCovering: (old: 25, new: 25))
        #expect(second.contains("+twenty-five") && !second.contains("+three"))
        #expect(second.hasPrefix("--- A\n+++ B\n@@ -22,7 +22,7 @@\n"))
        // An inserted row has only a B line number.
        let inserted = UnifiedPatch.format("a\nb\n", "a\nnew\nb\n", header: plain, onlyHunkCovering: (old: nil, new: 2))
        #expect(inserted.contains("+new"))
        // A deleted row has only an A line number.
        let deleted = UnifiedPatch.format("a\nold\nb\n", "a\nb\n", header: plain, onlyHunkCovering: (old: 2, new: nil))
        #expect(deleted.contains("-old"))
        #expect(UnifiedPatch.format(old, new, header: plain, onlyHunkCovering: (old: 14, new: 14)) == "")
    }

    @Test("decoding for a patch keeps a UTF-8 byte order mark and refuses other encodings")
    func decoding() {
        let data = Data([0xEF, 0xBB, 0xBF] + Array("x\n".utf8))
        #expect(UnifiedPatch.text(from: data)?.unicodeScalars.first == "\u{FEFF}")
        #expect(UnifiedPatch.text(from: Data([0xFF, 0xFE, 0x41, 0x00])) == nil)   // UTF-16
        #expect(UnifiedPatch.text(from: Data([0x63, 0x61, 0x66, 0xE9])) == nil)   // Latin-1 "café"
    }

    @Test("lines that differ only in Unicode normalization are a change")
    func unicodeNormalization() {
        let composed = "caf\u{E9}\n", decomposed = "cafe\u{301}\n"
        #expect(UnifiedPatch.hunks(composed, decomposed).count == 1)
        #expect(UnifiedPatch.hunks(composed + "x\n", decomposed + "y\n").first?.body
                == ["-caf\u{E9}", "-x", "+cafe\u{301}", "+y"])
    }

    @Test("view line numbers, where a lone CR ends a line, map to the patch's LF lines")
    func viewLineMapping() {
        let text = "a\rb\rc\nd\r\ne\n"   // view lines: a b c d e; patch lines: "a\rb\rc", "d\r", "e"
        #expect((1...5).map { UnifiedPatch.patchLine(forViewLine: $0, in: text) } == [1, 1, 1, 2, 3])
        #expect(UnifiedPatch.patchLine(forViewLine: 2, in: "x\ny\n") == 2)
        #expect(UnifiedPatch.patchLine(forViewLine: 1, in: "") == 1)
    }

    @Test("a name with a space ends with a tab on the ---/+++ lines, as git writes it")
    func spacesInNames() {
        let patch = UnifiedPatch.format("a\n", "b\n", header: .git(oldPath: "dir x/a b.txt", newPath: "dir x/a b.txt"))
        #expect(patch.hasPrefix("diff --git a/dir x/a b.txt b/dir x/a b.txt\n--- a/dir x/a b.txt\t\n+++ b/dir x/a b.txt\t\n@@"))
        #expect(UnifiedPatch.format("a\n", "b\n", header: .plain(oldLabel: "/My Files/a", newLabel: "B"))
                .hasPrefix("--- /My Files/a\t\n+++ B\n"))
    }

    // MARK: - Round trips through git apply

    @Test("patches apply with git apply and reproduce B exactly", arguments: RoundTrip.cases)
    func roundTrip(_ trip: RoundTrip) throws {
        let repo = try ScratchRepository()
        if let oldPath = trip.oldPath { try repo.write(trip.old, to: oldPath) }
        let patch = UnifiedPatch.format(trip.old, trip.new,
                                        header: .git(oldPath: trip.oldPath, newPath: trip.newPath),
                                        context: trip.context)
        try repo.write(patch, to: "../change.patch")
        try repo.git(["apply", "--check", "../change.patch"])
        try repo.git(["apply", "../change.patch"])
        if let newPath = trip.newPath {
            #expect(try repo.read(newPath) == Data(trip.new.utf8))
        }
        if let oldPath = trip.oldPath, oldPath != trip.newPath {
            #expect(!repo.exists(oldPath))
        }
    }

    @Test("a patch applies in reverse to turn B back into A")
    func reverse() throws {
        let trip = RoundTrip.cases[0]
        let repo = try ScratchRepository()
        try repo.write(trip.new, to: "file.txt")
        let patch = UnifiedPatch.format(trip.old, trip.new, header: .git(oldPath: "file.txt", newPath: "file.txt"))
        try repo.write(patch, to: "../change.patch")
        try repo.git(["apply", "--check", "--reverse", "../change.patch"])
        try repo.git(["apply", "--reverse", "../change.patch"])
        #expect(try repo.read("file.txt") == Data(trip.old.utf8))
    }

    @Test("randomized edits round-trip through git apply")
    func randomizedRoundTrips() throws {
        var generator = SeededGenerator(seed: 0x5EED_D1FF)
        let vocabulary = ["alpha", "beta", "gamma", "delta", "", "  indented", "tail\r", "épsilon"]
        for _ in 0..<40 {
            let oldLines = (0..<Int.random(in: 0...40, using: &generator)).map { _ in vocabulary.randomElement(using: &generator)! }
            var newLines = oldLines
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                let index = Int.random(in: 0...newLines.count, using: &generator)
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: newLines.insert(vocabulary.randomElement(using: &generator)!, at: index)
                case 1: if index < newLines.count { newLines.remove(at: index) }
                default: if index < newLines.count { newLines[index] += "!" }
                }
            }
            let oldText = oldLines.joined(separator: "\n") + (Bool.random(using: &generator) && !oldLines.isEmpty ? "\n" : "")
            let newText = newLines.joined(separator: "\n") + (Bool.random(using: &generator) && !newLines.isEmpty ? "\n" : "")
            let context = Int.random(in: 0...4, using: &generator)
            let patch = UnifiedPatch.format(oldText, newText, header: .git(oldPath: "f.txt", newPath: "f.txt"),
                                            context: context)
            guard !patch.isEmpty else {
                #expect(oldText == newText)
                continue
            }
            let repo = try ScratchRepository()
            try repo.write(oldText, to: "f.txt")
            try repo.write(patch, to: "../change.patch")
            // Zero context needs --unidiff-zero, as with any zero-context patch.
            let zero = context == 0 ? ["--unidiff-zero"] : []
            try repo.git(["apply"] + zero + ["../change.patch"])
            #expect(try repo.read("f.txt") == Data(newText.utf8), "patch:\n\(patch)")
        }
    }
}

struct RoundTrip: CustomTestStringConvertible, Sendable {
    var name: String
    var old: String
    var new: String
    var oldPath: String? = "file.txt"
    var newPath: String? = "file.txt"
    var context = UnifiedPatch.defaultContext

    var testDescription: String { name }

    static let cases: [RoundTrip] = [
        RoundTrip(name: "several hunks",
                  old: (1...60).map { "line \($0)\n" }.joined(),
                  new: (1...60).map { $0 % 17 == 0 ? "changed \($0)\n" : "line \($0)\n" }.joined()
                    .replacingOccurrences(of: "line 40\n", with: "")
                    + "appended\n"),
        RoundTrip(name: "edit at the first and last lines", old: "first\nmiddle\nlast\n", new: "FIRST\nmiddle\nLAST\n"),
        RoundTrip(name: "add a final newline", old: "a\nb", new: "a\nb\n"),
        RoundTrip(name: "remove the final newline", old: "a\nb\n", new: "a\nb"),
        RoundTrip(name: "both sides without a final newline", old: "1\n2\nend", new: "1\ntwo\nend"),
        RoundTrip(name: "CRLF file", old: "a\r\nb\r\nc\r\n", new: "a\r\nB\r\nc\r\n"),
        RoundTrip(name: "LF to CRLF", old: "a\nb\n", new: "a\r\nb\r\n"),
        RoundTrip(name: "UTF-8 BOM, first line edited", old: "\u{FEFF}one\ntwo\n", new: "\u{FEFF}uno\ntwo\n"),
        RoundTrip(name: "lines that look like patch syntax", old: "--- x\n+++ y\n@@ z\n", new: "--- x\n+++ Y\n@@ z\n\\ hi\n"),
        RoundTrip(name: "whitespace-only edits", old: "a\n  b\n\nc\n", new: "a\n\tb\n \nc\n"),
        RoundTrip(name: "new file", old: "", new: "hello\nworld\n", oldPath: nil),
        RoundTrip(name: "deleted file", old: "bye\n", new: "", newPath: nil),
        RoundTrip(name: "new empty file", old: "", new: "", oldPath: nil),
        RoundTrip(name: "rename with an edit", old: "x\ny\n", new: "x\nz\n", newPath: "moved/file.txt"),
        RoundTrip(name: "path with spaces and accents", old: "a\n", new: "b\n",
                  oldPath: "dir name/café.txt", newPath: "dir name/café.txt"),
        RoundTrip(name: "Unicode normalization change", old: "caf\u{E9}\nx\n", new: "cafe\u{301}\nx\n"),
        RoundTrip(name: "lone CR line endings", old: "a\rb\rc\n", new: "a\rB\rc\n"),
        RoundTrip(name: "path with a quote", old: "a\n", new: "b\n", oldPath: "say \"hi\".txt", newPath: "say \"hi\".txt"),
        RoundTrip(name: "one line of context", old: (1...20).map { "\($0)\n" }.joined(),
                  new: (1...20).map { $0 == 10 ? "ten\n" : "\($0)\n" }.joined(), context: 1),
    ]
}

/// A throwaway git repository for `git apply`; never the developer's checkout.
private final class ScratchRepository {
    let root: URL
    let directory: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisPatchTests-\(UUID().uuidString)", isDirectory: true)
        directory = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try git(["init", "--quiet"])
        try git(["config", "core.autocrlf", "false"])
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ text: String, to path: String) throws {
        let url = directory.appendingPathComponent(path).standardizedFileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ path: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(path))
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path)
    }

    struct GitFailure: Error, CustomStringConvertible {
        let description: String
    }

    func git(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Keep the user's and system git configuration out of the result.
        process.environment = ["GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                               "HOME": root.path, "PATH": "/usr/bin:/bin"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitFailure(description: "git \(arguments.joined(separator: " ")) failed: "
                             + String(decoding: message, as: UTF8.self))
        }
    }
}
