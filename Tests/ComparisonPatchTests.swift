import Foundation
import Testing
@testable import Differentialis

@Suite("Comparison patch headers and loading")
struct ComparisonPatchTests {
    private let repo = URL(fileURLWithPath: "/tmp/repo")

    @Test("sides from one repository get git a/ and b/ paths")
    func gitSides() {
        let header = ComparisonPatch.header(
            a: .gitBlob(repo: repo, ref: "HEAD", path: "src/main.swift", label: "HEAD"),
            b: .workingCopy(repo: repo, path: "src/main.swift"))
        #expect(header == .git(oldPath: "src/main.swift", newPath: "src/main.swift"))
        #expect(ComparisonPatch.header(a: .gitIndex(repo: repo, path: "a.txt"),
                                       b: .workingCopy(repo: repo, path: "a.txt"))
                == .git(oldPath: "a.txt", newPath: "a.txt"))
    }

    @Test("an absent side next to a git side is /dev/null in a git header")
    func gitAddedAndDeleted() {
        #expect(ComparisonPatch.header(a: .empty(name: "new.txt — HEAD (absent)"),
                                       b: .workingCopy(repo: repo, path: "new.txt"))
                == .git(oldPath: nil, newPath: "new.txt"))
        #expect(ComparisonPatch.header(a: .gitBlob(repo: repo, ref: "HEAD", path: "gone.txt", label: "HEAD"),
                                       b: .empty(name: "gone.txt"))
                == .git(oldPath: "gone.txt", newPath: nil))
    }

    @Test("an empty patch is exactly same bytes with no add, delete, or rename")
    func emptyPatch() {
        let same = Data("x\n".utf8)
        #expect(ComparisonPatch.isEmpty(aData: same, bData: same,
                                        a: .text(content: "x\n", name: "A"), b: .text(content: "x\n", name: "B")))
        #expect(!ComparisonPatch.isEmpty(aData: same, bData: Data("y\n".utf8),
                                         a: .text(content: "x\n", name: "A"), b: .text(content: "y\n", name: "B")))
        // A BOM is a byte difference even though the decoded text matches.
        #expect(!ComparisonPatch.isEmpty(aData: same, bData: Data([0xEF, 0xBB, 0xBF]) + same,
                                         a: .text(content: "x\n", name: "A"), b: .text(content: "x\n", name: "B")))
        // An empty file added in a repository: no bytes either side, but git applies the header.
        #expect(!ComparisonPatch.isEmpty(aData: Data(), bData: Data(),
                                         a: .empty(name: "new.txt"), b: .workingCopy(repo: repo, path: "new.txt")))
        // A rename with no edits.
        #expect(!ComparisonPatch.isEmpty(aData: same, bData: same,
                                         a: .gitBlob(repo: repo, ref: "HEAD", path: "old.txt", label: "HEAD"),
                                         b: .workingCopy(repo: repo, path: "new.txt")))
        #expect(ComparisonPatch.isEmpty(aData: same, bData: same,
                                        a: .gitBlob(repo: repo, ref: "HEAD", path: "same.txt", label: "HEAD"),
                                        b: .workingCopy(repo: repo, path: "same.txt")))
    }

    @Test("files, pasted text, and mixed or separate repositories get a plain header")
    func plainSides() {
        let a = URL(fileURLWithPath: "/Users/me/left.txt"), b = URL(fileURLWithPath: "/Users/me/right.txt")
        #expect(ComparisonPatch.header(a: .file(a), b: .file(b))
                == .plain(oldLabel: "/Users/me/left.txt", newLabel: "/Users/me/right.txt"))
        #expect(ComparisonPatch.header(a: .text(content: "x", name: "A"), b: .text(content: "y", name: "B"))
                == .plain(oldLabel: "A", newLabel: "B"))
        #expect(ComparisonPatch.header(a: .empty(name: "only.txt"), b: .file(b))
                == .plain(oldLabel: "/dev/null", newLabel: "/Users/me/right.txt"))
        let other = URL(fileURLWithPath: "/tmp/other")
        #expect(ComparisonPatch.header(a: .workingCopy(repo: repo, path: "a.txt"),
                                       b: .workingCopy(repo: other, path: "a.txt"))
                == .plain(oldLabel: "a.txt", newLabel: "a.txt"))
        #expect(ComparisonPatch.header(a: .workingCopy(repo: repo, path: "a.txt"), b: .file(b))
                == .plain(oldLabel: "a.txt", newLabel: "/Users/me/right.txt"))
    }

    @Test("the patch is built from the sides' exact bytes")
    func makeFromFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisComparisonPatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = directory.appendingPathComponent("a.txt"), b = directory.appendingPathComponent("b.txt")
        // A BOM and CRLF endings, which the view's decoding and line splitting would normalize.
        try Data([0xEF, 0xBB, 0xBF] + Array("one\r\ntwo\r\n".utf8)).write(to: a)
        try Data([0xEF, 0xBB, 0xBF] + Array("uno\r\ntwo\r\n".utf8)).write(to: b)
        let patch = try ComparisonPatch.make(a: .file(a), b: .file(b))
        #expect(patch == "--- \(a.path)\n+++ \(b.path)\n@@ -1,2 +1,2 @@\n-\u{FEFF}one\r\n+\u{FEFF}uno\r\n two\r\n")
        #expect(try ComparisonPatch.make(a: .file(a), b: .file(a)) == "")
    }

    @Test("a side that isn't UTF-8 is refused rather than re-encoded")
    func refusesOtherEncodings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisComparisonPatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let latin1 = directory.appendingPathComponent("latin1.txt"), utf8 = directory.appendingPathComponent("utf8.txt")
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: latin1)
        try Data("cafe\n".utf8).write(to: utf8)
        #expect(throws: ComparisonPatch.NotUTF8.self) { try ComparisonPatch.make(a: .file(latin1), b: .file(utf8)) }
    }

    @Test("the current change's view line picks its hunk even with lone CR line endings")
    func currentChangeWithCR() throws {
        // 20 CR-ended lines, then LF lines 21–80; A and B differ at view lines 40 and 60.
        let head = (1...20).map { "c\($0)\r" }.joined()
        let old = head + (21...80).map { "l\($0)\n" }.joined()
        let new = head + (21...80).map { $0 == 40 || $0 == 60 ? "changed \($0)\n" : "l\($0)\n" }.joined()
        let patch = try ComparisonPatch.make(a: .text(content: old, name: "A"), b: .text(content: new, name: "B"),
                                             onlyHunkCovering: (old: 40, new: 40))
        #expect(patch.contains("+changed 40") && !patch.contains("+changed 60"))
    }

    @Test("the save panel suggests the compared file's name")
    func suggestedName() {
        #expect(ComparisonPatch.suggestedFileName(a: .gitBlob(repo: repo, ref: "HEAD", path: "src/main.swift", label: "HEAD"),
                                                  b: .workingCopy(repo: repo, path: "src/main.swift")) == "main.swift.patch")
        #expect(ComparisonPatch.suggestedFileName(a: .file(URL(fileURLWithPath: "/x/old.txt")), b: .empty(name: "gone"))
                == "old.txt.patch")
        #expect(ComparisonPatch.suggestedFileName(a: .text(content: "", name: "A"), b: .text(content: "", name: "B"))
                == "comparison.patch")
    }
}
