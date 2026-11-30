import Testing
import Foundation
@testable import Differentialis

@Suite("Folder scanning")
struct FolderScannerTests {
    @Test("package descendants participate in comparisons")
    func packageContentsAreCompared() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: root) }

        let relative = "Example.app/Contents/config.txt"
        try FileManager.default.createDirectory(
            at: a.appendingPathComponent(relative).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: b.appendingPathComponent(relative).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("left".utf8).write(to: a.appendingPathComponent(relative))
        try Data("right".utf8).write(to: b.appendingPathComponent(relative))

        let result = FolderScanner.scanDetailed(a: a, b: b)
        #expect(result.issues.isEmpty)
        #expect(result.entries.count == 1)
        #expect(result.entries.first?.relativePath == relative)
        #expect(result.entries.first?.status == .modified)
    }

    @Test("an unreadable root is reported instead of appearing identical")
    func missingRootIsAnIssue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let missing = root.appendingPathComponent("missing")
        let present = root.appendingPathComponent("present")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)

        let result = FolderScanner.scanDetailed(a: missing, b: present)
        #expect(result.entries.isEmpty)
        #expect(!result.issues.isEmpty)
    }

    @Test("an unreadable subdirectory is reported as a scan issue")
    func unreadableSubdirectoryIsAnIssue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisFolderTests-\(UUID().uuidString)")
        let a = root.appendingPathComponent("A")
        let b = root.appendingPathComponent("B")
        let locked = a.appendingPathComponent("locked")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        try Data("same".utf8).write(to: a.appendingPathComponent("same.txt"))
        try Data("same".utf8).write(to: b.appendingPathComponent("same.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let result = FolderScanner.scanDetailed(a: a, b: b)
        #expect(result.entries.allSatisfy { !$0.status.isChange })
        #expect(result.issues.contains { $0.contains("locked") })
        #expect(FolderListPlaceholder.resolve(entries: result.entries, changesOnly: true, query: "", statusFilter: nil,
                                              issueCount: result.issues.count)
                == .noDifferencesFound(issueCount: result.issues.count))
    }

    @Test("entry identity remains stable across refreshes")
    func stableIdentity() {
        let first = FolderEntry(relativePath: "Sources/App.swift", status: .modified, isImage: false)
        let second = FolderEntry(relativePath: "Sources/App.swift", status: .modified, isImage: false)
        #expect(first.id == second.id)
    }
}

@Suite("Folder list placeholder")
struct FolderListPlaceholderTests {
    private let matching = [
        FolderEntry(relativePath: "a.txt", status: .identical, isImage: false),
        FolderEntry(relativePath: "b/c.txt", status: .identical, isImage: false),
    ]

    @Test("identical folders get a dedicated state, not a search placeholder")
    func identical() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: nil, issueCount: 0)
                == .identical(fileCount: 2))
        // Whitespace-only queries don't filter, so they don't count as a search.
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "  ", statusFilter: nil, issueCount: 0)
                == .identical(fileCount: 2))
    }

    @Test("an active query or status filter keeps the no-results state")
    func activeFilters() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "zzz", statusFilter: nil, issueCount: 0)
                == .noMatches)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: .added, issueCount: 0)
                == .noMatches)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: false, query: "zzz", statusFilter: nil, issueCount: 0)
                == .noMatches)
    }

    @Test("a search that only matches unchanged files points at All mode")
    func hiddenByChangesMode() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "c.TXT", statusFilter: nil, issueCount: 0)
                == .hiddenByChangesMode(matchCount: 1))
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: .identical, issueCount: 0)
                == .hiddenByChangesMode(matchCount: 2))
    }

    @Test("no placeholder while anything is listed")
    func nothingWhenListed() {
        let mixed = matching + [FolderEntry(relativePath: "new.txt", status: .added, isImage: false)]
        #expect(FolderListPlaceholder.resolve(entries: mixed, changesOnly: true, query: "", statusFilter: nil, issueCount: 0) == nil)
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: false, query: "", statusFilter: nil, issueCount: 0) == nil)
    }

    @Test("scan issues prevent claiming the folders are identical")
    func issuesBlockIdentical() {
        #expect(FolderListPlaceholder.resolve(entries: matching, changesOnly: true, query: "", statusFilter: nil, issueCount: 3)
                == .noDifferencesFound(issueCount: 3))
    }

    @Test("two empty folders are reported as empty")
    func empty() {
        #expect(FolderListPlaceholder.resolve(entries: [], changesOnly: true, query: "", statusFilter: nil, issueCount: 0) == .empty)
    }
}

@Suite("Changeset filtering")
struct GitFileFilterTests {
    private let files = [
        GitChangedFile(path: "Sources/App.swift", oldPath: nil, status: .modified),
        GitChangedFile(path: "Resources/Icon.png", oldPath: nil, status: .added),
        GitChangedFile(path: "README", oldPath: nil, status: .deleted),
    ]

    @Test("filters compose across path, type, and status")
    func combinedFilters() {
        var filter = GitFileFilter(query: "sources", status: .modified, fileExtension: "swift")
        #expect(filter.apply(to: files).map(\.path) == ["Sources/App.swift"])

        filter.query = ""
        filter.status = nil
        filter.fileExtension = ""
        #expect(filter.apply(to: files).map(\.path) == ["README"])
    }

    @Test("reset restores the complete list")
    func reset() {
        var filter = GitFileFilter(query: "icon", status: .added, fileExtension: "png")
        filter.reset()
        #expect(!filter.isActive)
        #expect(filter.apply(to: files) == files)
    }
}

@Suite("File properties")
struct FilePropertiesTests {
    @Test("zero-byte files still report their size")
    func emptyFileSize() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisEmpty-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)

        let properties = FilePropertiesBuilder.properties(for: .file(url))
        #expect(properties["Size"]?.contains("0 bytes") == true)
    }

    @Test("an absent comparison side is not reported as a zero-byte file")
    func absentSideHasNoSize() {
        let properties = FilePropertiesBuilder.properties(for: .empty(name: "missing.txt"))
        #expect(properties["Size"] == nil)
    }
}

@Suite("Content kind sniffing")
struct ContentKindSniffTests {
    /// Writes `data` to a temp file with no extension, so `kind` has to sniff the bytes.
    private func kind(of data: Data) throws -> ComparisonSource.ContentKind {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DifferentialisSniff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        return ComparisonSource.file(url).kind
    }

    @Test("a multi-byte character straddling the sniff limit is still text")
    func multiByteAcrossBoundary() throws {
        // 4095 ASCII bytes then a 3-byte character: the 4096-byte prefix ends after its lead byte.
        let cut1 = Data(String(repeating: "a", count: 4095).utf8) + Data("日本語のテキスト\n".utf8)
        #expect(try kind(of: cut1) == .text)
        // 4094 ASCII bytes: the prefix ends after the lead byte and one continuation byte.
        let cut2 = Data(String(repeating: "a", count: 4094).utf8) + Data("日本語のテキスト\n".utf8)
        #expect(try kind(of: cut2) == .text)
        // A 4-byte emoji cut after three of its bytes.
        let cut3 = Data(String(repeating: "a", count: 4093).utf8) + Data("🙂 done\n".utf8)
        #expect(try kind(of: cut3) == .text)
        // Japanese-only text well over the limit (4096 = 3 × 1365 + 1, so the cut lands mid-character).
        let japanese = Data(String(repeating: "こんにちは世界。", count: 300).utf8)
        #expect(try kind(of: japanese) == .text)
    }

    @Test("UTF-16 with a BOM is text despite its NUL bytes")
    func utf16WithBOM() throws {
        let text = String(repeating: "hello world\n", count: 50)
        let le = Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
        let be = Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!
        #expect(try kind(of: le) == .text)
        #expect(try kind(of: be) == .text)
    }

    @Test("Latin-1 text without NULs is text")
    func latin1() throws {
        let latin1 = "Café crème, naïve façade, señor.\n".data(using: .isoLatin1)!
        #expect(String(data: latin1, encoding: .utf8) == nil)
        #expect(try kind(of: latin1) == .text)
    }

    @Test("real binary data is still binary")
    func binary() throws {
        var withNUL = Data("PK".utf8)
        withNUL.append(contentsOf: [0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00])
        withNUL.append(contentsOf: (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        #expect(try kind(of: withNUL) == .binary)
        // No NULs, not UTF-8, and full of control bytes.
        let packed = Data((0..<4096).map { UInt8(1 + ($0 &* 37) % 255) })
        #expect(try kind(of: packed) == .binary)
    }

    @Test("the truncated-tail trim, not the 8-bit fallback, is what keeps a cut UTF-8 prefix as text")
    func trimDecidesTruncatedPrefix() {
        // Control-heavy UTF-8 (well over the 1% fallback threshold) whose last character is cut off.
        var bytes = [UInt8]()
        for _ in 0..<100 { bytes += Array("ab\u{07}\u{08}cd".utf8) }
        bytes += Array(Array("日".utf8).dropLast())
        let sample = Data(bytes)
        #expect(String(data: sample, encoding: .utf8) == nil)
        #expect(ComparisonSource.classifySniffedPrefix(sample, truncated: true) == .text)
        #expect(ComparisonSource.classifySniffedPrefix(sample, truncated: false) == .binary)
    }

    @Test("only an incomplete final sequence is trimmed")
    func trimOnlyIncompleteTail() {
        func trim(_ bytes: [UInt8]) -> [UInt8] { [UInt8](ComparisonSource.trimmingIncompleteUTF8Tail(Data(bytes))) }
        let ab: [UInt8] = [0x61, 0x62]
        let ri = Array("日".utf8)        // 3-byte character
        let smile = Array("🙂".utf8)     // 4-byte character

        #expect(trim([]) == [])
        #expect(trim(Array("plain".utf8)) == Array("plain".utf8))
        // Complete sequences are kept.
        #expect(trim(ab + ri) == ab + ri)
        #expect(trim(ab + smile) == ab + smile)
        // Cut-off 3- and 4-byte sequences are dropped.
        #expect(trim(ab + Array(ri.prefix(1))) == ab)
        #expect(trim(ab + Array(ri.prefix(2))) == ab)
        #expect(trim(ab + Array(smile.prefix(1))) == ab)
        #expect(trim(ab + Array(smile.prefix(2))) == ab)
        #expect(trim(ab + Array(smile.prefix(3))) == ab)
        // Invalid tails that aren't a cut-off character are left for the decoder to reject.
        #expect(trim([0x61, 0x80]) == [0x61, 0x80])                               // lone continuation
        #expect(trim(Array("é".utf8) + [0x80]) == Array("é".utf8) + [0x80])       // extra continuation
        #expect(trim([0x61, 0xC0]) == [0x61, 0xC0])                               // invalid lead
        #expect(trim([0x61, 0xF5, 0x80]) == [0x61, 0xF5, 0x80])                   // invalid lead
        #expect(trim([0x80, 0x80, 0x80, 0x80]) == [0x80, 0x80, 0x80, 0x80])       // continuations only
    }
}
