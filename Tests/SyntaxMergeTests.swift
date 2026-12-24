import Testing
import Foundation
@testable import Differentialis

/// Uses a stand-in script for Mergiraf, so the tests don't depend on it being installed.
@Suite("Syntax-aware merge")
struct SyntaxMergeTests {
    /// Runs `body` with a stand-in that prints the `languages` list, or runs `merge` for a merge.
    private func withMerger<T>(merge: String, isolation: isolated (any Actor)? = #isolation,
                               _ body: (SyntaxMerger, URL) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("syntax-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("mergiraf")
        let source = """
        #!/bin/sh
        if [ "$1" = languages ]; then
            printf '*.json merge=mergiraf\\n*.kt merge=mergiraf\\ngo.mod merge=mergiraf\\n'
            exit 0
        fi
        \(merge)
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return try await body(SyntaxMerger(executable: script), folder)
    }

    @Test("the first executable on PATH is found, then the usual folders, never a relative one")
    func finding() async throws {
        try await withMerger(merge: "exit 0") { merger, folder in
            #expect(SyntaxMerger.installed(path: "/nonexistent:\(folder.path)", extra: []) == merger)
            #expect(SyntaxMerger.installed(path: nil, extra: [folder.path]) == merger)
            #expect(SyntaxMerger.installed(path: ".:bin", extra: []) == nil)
            // Neither a folder nor a file that can't be run will do.
            let other = folder.appendingPathComponent("other")
            try FileManager.default.createDirectory(at: other.appendingPathComponent("mergiraf"),
                                                    withIntermediateDirectories: true)
            #expect(SyntaxMerger.installed(path: other.path, extra: []) == nil)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: merger.executable.path)
            #expect(SyntaxMerger.installed(path: folder.path, extra: []) == nil)
        }
    }

    @Test("only files whose language the installed version lists are supported")
    func languages() async throws {
        try await withMerger(merge: "exit 0") { merger, _ in
            #expect(merger.supports(fileName: "package.json"))
            #expect(merger.supports(fileName: "Main.KT"))
            #expect(merger.supports(fileName: "go.mod"))
            #expect(!merger.supports(fileName: "main.swift"))
            #expect(!merger.supports(fileName: "json"))
            #expect(!merger.supports(fileName: ".json"))
        }
        let missing = SyntaxMerger(executable: URL(fileURLWithPath: "/nonexistent/mergiraf"))
        #expect(!missing.supports(fileName: "package.json"))
    }

    @Test("a merge gets the three texts and names, and its output comes back exactly")
    func merging() async throws {
        let echo = """
        printf '%s\\n' "$2" "$3" "$4"
        shift 5
        cat "$1" "$2" "$3"
        """
        try await withMerger(merge: echo) { merger, _ in
            let merged = try merger.merge(base: "é\n", left: "-l\n", right: "r", fileName: "a b.json",
                                          labels: ("Ours", "-Theirs"))
            #expect(merged == "--path-name=a b.json\n--left-name=Ours\n--right-name=-Theirs\né\n-l\nr")
        }
    }

    @Test("conflicts left in the output are a result; any other failure is an error")
    func exitStatuses() async throws {
        func merge(_ script: String, timeout: TimeInterval = 30) async throws -> String {
            try await withMerger(merge: script) { merger, _ in
                try merger.merge(base: "", left: "", right: "", fileName: "a.json", labels: ("l", "r"), timeout: timeout)
            }
        }
        let marked = "printf '<<<<<<< l\\na\\n=======\\nb\\n>>>>>>> r\\n'; exit 1"
        #expect(SyntaxMerger.conflictCount(in: try await merge(marked)) == 1)
        // Mergiraf says 1 with no output for files it takes for binary.
        await #expect(throws: SyntaxMerger.Failure.failed("cannot merge")) {
            try await merge("echo cannot merge >&2; exit 1")
        }
        await #expect(throws: SyntaxMerger.Failure.failed("")) { try await merge("exit 255") }
        await #expect(throws: SyntaxMerger.Failure.timedOut) { try await merge("exec sleep 20", timeout: 0.3) }
    }

    @Test("more output than a pipe holds doesn't block")
    func largeOutput() async throws {
        let text = String(repeating: "0123456789\n", count: 100_000)
        try await withMerger(merge: "shift 5; cat \"$1\"; cat \"$1\" >&2") { merger, _ in
            let merged = try merger.merge(base: text, left: "", right: "", fileName: "a.json", labels: ("l", "r"))
            #expect(merged == text)
        }
    }

    #if canImport(AppKit)  // Not in the Linux build (scripts/test-linux.sh).
    /// A merge of `config.json` with one conflict, loaded, with the stand-in found.
    @MainActor
    private func session(in folder: URL, merger: SyntaxMerger, name: String = "config.json") async throws -> MergeSession {
        let session = MergeSession(base: .text(content: "{\r\n\"a\": 1\r\n}\r\n", name: "base"),
                                   left: .text(content: "{\r\n\"a\": 2\r\n}\r\n", name: "left"),
                                   right: .text(content: "{\r\n\"a\": 3\r\n}\r\n", name: "right"),
                                   output: folder.appendingPathComponent(name))
        await session.load(againstBase: false)
        await session.findSyntaxMerger { merger }
        return session
    }

    @Test("a proposal changes nothing until accepted, and Reset from Review undoes it")
    @MainActor
    func proposal() async throws {
        try await withMerger(merge: "printf '{\\n\"a\": 5\\n}\\n'") { merger, folder in
            let session = try await session(in: folder, merger: merger)
            let before = session.resultText
            let proposal = try #require(try await session.trySyntaxMerge())
            #expect(proposal.remainingConflicts == 0)
            #expect(proposal.text == "{\r\n\"a\": 5\r\n}\r\n")
            #expect(!proposal.changes.isIdentical)
            #expect(session.resultText == before)
            #expect(!session.hasUnsavedChanges)

            session.accept(proposal)
            #expect(session.resultText == proposal.text)
            #expect(session.presentation == .result)
            #expect(session.hasUnsavedChanges)
            // Hand edits (or an accepted proposal) are never replaced by another run.
            #expect(!session.canTrySyntaxMerge)

            session.resetResultFromReview()
            #expect(session.resultText == before)
            #expect(session.canTrySyntaxMerge)

            // One made before a reload no longer applies.
            await session.load(againstBase: false)
            session.accept(proposal)
            #expect(session.resultText == before)
        }
    }

    @Test("a merge with no fewer conflicts is no proposal, and other languages aren't offered one")
    @MainActor
    func noProposal() async throws {
        let marked = "printf '<<<<<<< l\\na\\n=======\\nb\\n>>>>>>> r\\n'; exit 1"
        try await withMerger(merge: marked) { merger, folder in
            let session = try await session(in: folder, merger: merger)
            await #expect(throws: SyntaxMerger.Failure.self) { try await session.trySyntaxMerge() }
            #expect(!session.hasUnsavedChanges)

            let swift = try await self.session(in: folder, merger: merger, name: "main.swift")
            #expect(!swift.canTrySyntaxMerge)
            #expect(try await swift.trySyntaxMerge() == nil)
        }
    }
    #endif
}
