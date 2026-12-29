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
            printf '*.json merge=mergiraf\\n*.m merge=mergiraf\\n*.kt merge=mergiraf\\ngo.mod merge=mergiraf\\n'
            exit 0
        fi
        \(merge)
        """
        // `cp` writes the script, not this process: a program another test starts meanwhile would hold a
        // file being written here open for a moment, and Linux won't run one ("text file busy").
        let text = folder.appendingPathComponent("script.txt")
        try source.write(to: text, atomically: true, encoding: .utf8)
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/cp")
        copy.arguments = [text.path, script.path]
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            copy.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try copy.run() } catch { continuation.resume(throwing: error) }
        }
        try #require(status == 0)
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
            #expect(!merger.supports(fileName: "View.m"))
            #expect(!merger.supports(fileName: ".json"))
        }
        let missing = SyntaxMerger(executable: URL(fileURLWithPath: "/nonexistent/mergiraf"))
        #expect(!missing.supports(fileName: "package.json"))
    }

    @Test("a merge gets the three texts and names, and its output comes back exactly")
    func merging() async throws {
        let echo = """
        printf '%s\\n' "$3" "$4" "$5"
        shift 6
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
        await #expect(throws: SyntaxMerger.Failure.failed) {
            try await merge("echo cannot merge >&2; exit 1")
        }
        await #expect(throws: SyntaxMerger.Failure.failed) { try await merge("exit 255") }
        // A line merge isn't passed off as a syntax-aware one.
        await #expect(throws: SyntaxMerger.Failure.mergedByLine) {
            try await merge("echo 'DEBUG Selected best merge: line_based' >&2; echo a")
        }
        await #expect(throws: SyntaxMerger.Failure.mergedByLine) {
            try await merge("echo 'WARN left side contains conflict markers, falling back to Git' >&2; echo a")
        }
        await #expect(throws: SyntaxMerger.Failure.timedOut) { try await merge("exec sleep 20", timeout: 0.3) }
    }

    @Test("more output than a pipe holds doesn't block")
    func largeOutput() async throws {
        let text = String(repeating: "0123456789\n", count: 100_000)
        try await withMerger(merge: "shift 6; cat \"$1\"; cat \"$1\" >&2") { merger, _ in
            let merged = try merger.merge(base: text, left: "", right: "", fileName: "a.json", labels: ("l", "r"))
            #expect(merged == text)
        }
    }

    @Test("copies stay in a private folder that is always removed, and mergiraf=0 doesn't disable a run",
          arguments: ["exit 0", "exit 255", "exec sleep 20"])
    func isolation(ending: String) async throws {
        // The stand-in reports to a file of its own, since a failed run returns no output.
        let report = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: report) }
        let script = "{ pwd -P; ls -ld . | cut -c1-10; (cd \"$XDG_DATA_HOME\" && pwd -P); } > '\(report.path)'\n\(ending)"
        try await withMerger(merge: script) { merger, _ in
            _ = try? merger.merge(base: "secret", left: "", right: "", fileName: "a.json", labels: ("l", "r"), timeout: 1)
        }
        let lines = try String(contentsOf: report, encoding: .utf8).split(separator: "\n").map(String.init)
        try #require(lines.count == 3)
        #expect(lines[0].contains("differentialis-mergiraf-"))
        #expect(!FileManager.default.fileExists(atPath: lines[0]))
        #expect(lines[1] == "drwx------")
        #expect(lines[2] == lines[0])
        let environment = SyntaxMerger.environment(["mergiraf": "0", "GIT_DIR": "/repo", "HOME": "/me"],
                                                   folder: URL(fileURLWithPath: "/private"))
        #expect(environment["mergiraf"] == nil)
        #expect(environment["GIT_DIR"] == nil)
        #expect(environment["HOME"] == "/me")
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
            let proposal = try await session.trySyntaxMerge()
            #expect(!proposal.replacesChoices)
            #expect(proposal.remainingConflicts == 0)
            #expect(proposal.text == "{\r\n\"a\": 5\r\n}\r\n")
            #expect(!proposal.changes.isIdentical)
            #expect(session.resultText == before)
            #expect(!session.hasUnsavedChanges)

            #expect(session.accept(proposal))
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
            #expect(!session.accept(proposal))
            #expect(session.resultText == before)
        }
    }

    @Test("a merge with no fewer conflicts is no proposal, and other languages aren't offered one")
    @MainActor
    func noProposal() async throws {
        let marked = "printf '<<<<<<< l\\na\\n=======\\nb\\n>>>>>>> r\\n'; exit 1"
        try await withMerger(merge: marked) { merger, folder in
            let session = try await session(in: folder, merger: merger)
            await #expect(throws: SyntaxMerger.Failure.noFewerConflicts) { try await session.trySyntaxMerge() }
            #expect(!session.hasUnsavedChanges)

            let swift = try await self.session(in: folder, merger: merger, name: "main.swift")
            #expect(!swift.canTrySyntaxMerge)
        }
    }

    @Test("a proposal follows the merge's final newline, whatever Mergiraf writes")
    @MainActor
    func finalNewline() async throws {
        try await withMerger(merge: "printf '{\\n\"a\": 5\\n}\\n'") { merger, folder in
            let session = try await session(in: folder, merger: merger)
            session.resolveLineStyle(TextLineStyle(ending: "\r\n", finalNewline: false))
            #expect(try await session.trySyntaxMerge().text == "{\r\n\"a\": 5\r\n}")
        }
        try await withMerger(merge: "printf '{\\n\"a\": 5\\n}'") { merger, folder in
            let session = try await session(in: folder, merger: merger)
            #expect(try await session.trySyntaxMerge().text == "{\r\n\"a\": 5\r\n}\r\n")
            session.resolveLineStyle(TextLineStyle(ending: "\n", finalNewline: false))
            #expect(try await session.trySyntaxMerge().text == "{\n\"a\": 5\n}")
        }
    }

    @Test("choices made before a run are reported, and ones made since outdate its proposal")
    @MainActor
    func choicesAroundARun() async throws {
        let base = "1\nx\n2\nx\n3", left = "1l\nx\n2l\nx\n3", right = "1r\nx\n2r\nx\n3"
        func loaded(_ merger: SyntaxMerger, _ folder: URL) async -> MergeSession {
            let session = MergeSession(base: .text(content: base, name: "base"), left: .text(content: left, name: "left"),
                                       right: .text(content: right, name: "right"),
                                       output: folder.appendingPathComponent("a.json"))
            await session.load(againstBase: false)
            await session.findSyntaxMerger { merger }
            return session
        }
        try await withMerger(merge: "echo merged") { merger, folder in
            let session = await loaded(merger, folder)
            let conflicts = session.hunks.filter(\.isConflict).map(\.id)
            try #require(conflicts.count == 2)
            session.resolve(hunk: conflicts[0], as: .takeLeft)
            // Saving doesn't put the choice in the proposal.
            session.markSaved()
            let proposal = try await session.trySyntaxMerge()
            #expect(proposal.replacesChoices)
            session.resolve(hunk: conflicts[1], as: .takeLeft)
            let resolved = session.resultText
            #expect(!session.accept(proposal))
            #expect(session.resultText == resolved)
        }
        // One conflict is open, so a merge with one is no improvement, though two loaded.
        let marked = "printf '<<<<<<< l\\na\\n=======\\nb\\n>>>>>>> r\\n'; exit 1"
        try await withMerger(merge: marked) { merger, folder in
            let session = await loaded(merger, folder)
            #expect(try await session.trySyntaxMerge().remainingConflicts == 1)
            session.resolve(hunk: try #require(session.hunks.first(where: \.isConflict)?.id), as: .takeRight)
            await #expect(throws: SyntaxMerger.Failure.noFewerConflicts) { try await session.trySyntaxMerge() }
        }
    }
    #endif
}
