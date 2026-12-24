import Foundation
import Testing
@testable import Differentialis

@Suite("Binary summary")
struct BinarySummaryTests {
    private func present(_ size: Int64, _ sha: String, _ format: BinaryFormat? = nil) -> BinarySideState {
        .present(size: size, sha: sha, format: format)
    }

    private func scan(_ a: Data, _ b: Data, chunkSize: Int = 4) throws -> ByteScan {
        try #require(ByteScan(ByteChunks(a, chunkSize: chunkSize), ByteChunks(b, chunkSize: chunkSize)))
    }

    // MARK: First difference

    @Test("the first differing byte is found in any piece and at piece boundaries")
    func firstDifferencePositions() throws {
        let a = Data(0..<20)
        #expect(try scan(a, a).firstDifference == nil)
        for index in 0..<20 {
            var b = a
            b[index] = 0xFF
            if index < 19 { b[19] = 0xFE }
            #expect(try scan(a, b).firstDifference == Int64(index))
        }
    }

    @Test("a file that starts the other differs where it ends")
    func prefixDifference() throws {
        let long = Data(0..<20)
        for count in 0..<20 {
            let ab = try scan(long.prefix(count), long)
            #expect(ab.firstDifference == Int64(count))
            #expect(ab.a.size == Int64(count))
            #expect(ab.b.size == 20)
            #expect(try scan(long, long.prefix(count)).firstDifference == Int64(count))
        }
        #expect(try scan(Data(), Data()).firstDifference == nil)
    }

    @Test("a slice of a larger buffer is read from its own start")
    func slices() throws {
        let buffer = Data(0..<20)
        let result = try scan(buffer[5..<15], buffer[5..<12] + Data([0, 0, 0]))
        #expect(result.firstDifference == 7)
        #expect(result.a.prefix == Data(5..<15))
    }

    @Test("every byte is handed over for hashing, and a side that can't be read fails alone")
    func visitsAndFailures() throws {
        let bytes = Data(0..<11)
        var seen = Data()
        let result = try #require(ByteScan(ByteChunks(bytes, chunkSize: 4), nil, onA: { seen.append($0) }))
        #expect(seen == bytes)
        #expect(result.a.failed == false)
        #expect(result.b.failed)
        #expect(result.firstDifference == nil)
    }

    @Test("files on disk read like data")
    func files() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = Data((0..<10_000).map { UInt8($0 % 251) })
        var b = a
        b[7_001] ^= 1
        let aFile = folder.appendingPathComponent("a"), bFile = folder.appendingPathComponent("b")
        try a.write(to: aFile)
        try b.write(to: bFile)
        let result = try #require(ByteScan(try ByteChunks(contentsOf: aFile, chunkSize: 1_000),
                                           try ByteChunks(contentsOf: bFile, chunkSize: 1_000)))
        #expect(result.firstDifference == 7_001)
        #expect(result.a.size == 10_000)
        #expect(result.a.prefix == a.prefix(BinaryFormat.prefixLength))
        #if canImport(CryptoKit)
        let loaded = try #require(BinaryComparisonResult.load(.file(aFile), .file(bFile)))
        #expect(loaded.verdict == .different)
        #expect(loaded.firstDifference == 7_001)
        let same = try #require(BinaryComparisonResult.load(.file(aFile), .file(aFile)))
        #expect(same.verdict == .identical)
        let gone = try #require(BinaryComparisonResult.load(.empty(name: "a"), .file(folder.appendingPathComponent("c"))))
        #expect(gone.a == .absent)
        #expect(gone.b == .unreadable)
        let abc = try #require(BinaryComparisonResult.load(.text(content: "abc", name: "a"), .empty(name: "b")))
        #expect(abc.a == present(3, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        #endif
    }

    // MARK: Wording

    @Test("the size change is signed and exact")
    func sizeChange() {
        func change(_ a: Int64, _ b: Int64) -> String? {
            BinaryComparisonResult(a: present(a, "a"), b: present(b, "b")).sizeChange
        }
        #expect(change(10, 1_034) == "+\(1_024.formatted()) bytes")
        #expect(change(11, 10) == "−1 byte")
        #expect(change(10, 10) == "Same size")
        #expect(BinaryComparisonResult(a: present(10, "a"), b: present(10, "a")).sizeChange == nil)
        #expect(BinaryComparisonResult(a: .absent, b: present(10, "a")).sizeChange == nil)
        #expect(BinaryComparisonResult(a: .unreadable, b: present(10, "a")).sizeChange == nil)
    }

    @Test("where files start to differ is a hexadecimal offset, or the end of the shorter one")
    func firstDifferenceText() {
        func text(_ a: Int64, _ b: Int64, _ offset: Int64?) -> String? {
            BinaryComparisonResult(a: present(a, "a"), b: present(b, "b"), firstDifference: offset).firstDifferenceText
        }
        #expect(text(9_000, 9_000, 0x1A40) == "First difference at 0x00001A40")
        #expect(text(9_000, 10, 0) == "First difference at 0x00000000")
        #expect(text(16, 32, 16) == "A ends at 0x00000010, where B continues")
        #expect(text(32, 16, 16) == "B ends at 0x00000010, where A continues")
        #expect(text(0, 16, 0) == "A is empty")
        #expect(text(16, 0, 0) == "B is empty")
        #expect(text(16, 16, nil) == nil)
        #expect(BinaryComparisonResult.hexOffset(0x1_2345_6789) == "0x123456789")
    }

    @Test("Contents is offered only when both sides are binary property lists")
    func propertyListPairs() {
        let list = present(10, "a", .binaryPropertyList), other = present(10, "b", BinaryFormat(name: "ZIP archive"))
        #expect(BinaryComparisonResult(a: list, b: list).isPropertyLists)
        #expect(!BinaryComparisonResult(a: list, b: other).isPropertyLists)
        #expect(!BinaryComparisonResult(a: present(10, "a"), b: list).isPropertyLists)
        #expect(!BinaryComparisonResult(a: .absent, b: list).isPropertyLists)
    }

    // MARK: Formats

    private func format(_ bytes: [UInt8]) -> String? { BinaryFormat.detect(prefix: Data(bytes))?.name }
    private func format(_ text: String) -> String? { format(Array(text.utf8)) }

    @Test("formats are recognized by their leading bytes")
    func signatures() {
        #expect(format("bplist00\u{1}") == "Binary property list")
        #expect(format("PK\u{3}\u{4}rest") == "ZIP archive")
        #expect(format("SQLite format 3\0") == "SQLite 3 database")
        #expect(format("%PDF-1.7") == "PDF document")
        #expect(format([0x1F, 0x8B, 0x08]) == "Gzip archive")
        #expect(format("BZh91AY&SY") == "Bzip2 archive")
        #expect(format("RIFF\0\0\0\0WEBPVP8 ") == "WebP image")
        #expect(format("\0\0\0\u{14}ftypqt  ") == "QuickTime movie")
        #expect(format("\0\0\0\u{14}ftypisom") == "MPEG-4 media")
        #expect(format("\0\0\0\u{18}ftypcrx ") == "ISO media file")
        #expect(format("ID3\u{4}\0") == "MP3 audio")
        #expect(format("OTTO\0\u{c}") == "OpenType font")
        #expect(format([UInt8](repeating: 0x61, count: 257) + Array("ustar\0".utf8)) == "Tar archive")
    }

    @Test("Mach-O files name their architectures, apart from Java classes")
    func machO() {
        let arm64: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0, 0, 1, 0, 0, 0, 0]
        var arm64e = arm64
        arm64e[8] = 2
        arm64e[11] = 0x80
        #expect(format(arm64) == "Mach-O arm64")
        #expect(format(arm64e) == "Mach-O arm64e")
        #expect(format([0xCF, 0xFA, 0xED, 0xFE, 7, 0, 0, 1, 3, 0, 0, 0]) == "Mach-O x86_64")
        let intelSlice: [UInt8] = [1, 0, 0, 7, 0, 0, 0, 3] + [UInt8](repeating: 0, count: 12)
        let armSlice: [UInt8] = [1, 0, 0, 0x0C, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 12)
        #expect(format([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2] + intelSlice + armSlice)
                == "Mach-O universal (x86_64, arm64)")
        #expect(format([0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 65, 0, 10]) == "Java class")
    }

    @Test("a Windows executable needs its PE header, and unknown or cut-off bytes have no format")
    func windowsAndUnknown() {
        var exe = [UInt8](repeating: 0, count: 0x90)
        exe.replaceSubrange(0..<2, with: Array("MZ".utf8))
        exe[0x3C] = 0x80
        #expect(format(exe) == nil)
        exe.replaceSubrange(0x80..<0x82, with: Array("PE".utf8))
        #expect(format(exe) == "Windows executable")
        exe.replaceSubrange(0x3C..<0x40, with: [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(format(exe) == nil)
        #expect(format("") == nil)
        for text in ["Plain text", "ID3,name", "OTTO,1", "icns files", "ttcf", "xar! ", "BZh1 is a level", "MZ"] {
            #expect(format(text) == nil)
        }
        #expect(format([0xCA, 0xFE, 0xBA, 0xBE]) == nil)
        #expect(format([0xCF, 0xFA, 0xED, 0xFE]) == nil)
        #expect(format("ftyp") == nil)
    }

    // MARK: Property lists

    private func binary(_ list: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
    }

    @Test("a binary property list reads as XML with sorted keys")
    func propertyListXML() throws {
        let data = try binary(["zebra": 1, "apple": ["b": true, "a": "x & y"] as [String: Any], "mango": [2.5]])
        #expect(BinaryFormat.detect(prefix: data) == .binaryPropertyList)
        let xml = try PropertyListText.xml(from: data)
        let lines = xml.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.filter { $0.hasPrefix("<key>") }
                == ["<key>apple</key>", "<key>a</key>", "<key>b</key>", "<key>mango</key>", "<key>zebra</key>"])
        #expect(lines.contains("<string>x &amp; y</string>"))
        #expect(lines.contains("<real>2.5</real>"))
        #expect(lines.contains("<integer>1</integer>"))
    }

    @Test("the order keys are stored in doesn't show")
    func keyOrder() throws {
        // {"a": 1, "b": 2} written both ways round.
        func list(_ first: UInt8, _ second: UInt8, _ one: UInt8, _ two: UInt8) -> Data {
            propertyList([[0xD2, 1, 2, 3, 4], [0x51, first], [0x51, second], [0x10, one], [0x10, two]])
        }
        let ab = list(0x61, 0x62, 1, 2), ba = list(0x62, 0x61, 2, 1)
        #expect(ab != ba)
        #expect(try PropertyListText.xml(from: ab) == PropertyListText.xml(from: ba))
    }

    @Test("a keyed archive's object references stay visible")
    func keyedArchive() throws {
        // {"r": UID 5}
        let xml = try PropertyListText.xml(from: propertyList([[0xD1, 1, 2], [0x51, 0x72], [0x80, 5]]))
        #expect(xml.contains("CF$UID"))
        #expect(xml.contains("<integer>5</integer>"))
    }

    @Test("damaged property lists fail")
    func damaged() throws {
        let data = try binary(["a": "text long enough to cut"])
        #expect(throws: PropertyListText.Failure.invalid) { try PropertyListText.xml(from: data.dropLast(20)) }
        #expect(throws: PropertyListText.Failure.invalid) { try PropertyListText.xml(from: Data("bplist00".utf8)) }
    }

    @Test("a small file standing for an enormous one is refused quickly")
    func repeatedReferences() throws {
        // Each of 40 arrays holds the next one twice: a trillion strings, written out.
        // Refused without expanding it, which would take the memory it stands for.
        var objects: [[UInt8]] = (1...40).map { [0xA2, UInt8($0), UInt8($0)] }
        objects.append([0x51, 0x78])
        #expect(throws: PropertyListText.Failure.tooLarge) { try PropertyListText.xml(from: propertyList(objects)) }
    }

    @Test("a property list that holds itself or points outside the file fails")
    func malformed() {
        let hugeCount: [UInt8] = [0x5F, 0x13] + [UInt8](repeating: 0x7F, count: 8)
        let lists = [propertyList([[0xA1, 1], [0xA1, 0]]), propertyList([[0xA1, 9]]), propertyList([hugeCount]),
                     propertyList([[0xDF, 0x12, 0xFF, 0xFF, 0xFF, 0xFF]]), propertyList([[0x70]])]
        for list in lists {
            #expect(throws: PropertyListText.Failure.invalid) { try PropertyListText.xml(from: list) }
        }
    }

    /// `depth` containers, each inside the last, around a string.
    private func nested(_ depth: Int, dictionaries: Bool) -> Data {
        // Object 0 is the shared key, so the containers and string start at 1.
        var objects: [[UInt8]] = [[0x51, 0x6B]]
        for level in 1...depth {
            let next = [UInt8((level + 1) >> 8), UInt8((level + 1) & 0xFF)]
            objects.append(dictionaries ? [0xD1, 0, 0] + next : [0xA1] + next)
        }
        return propertyList(objects + [[0x51, 0x78]], referenceSize: 2, root: 1)
    }

    @Test("the deepest list shown fits a background thread's stack, and a deeper one is refused",
          arguments: [false, true])
    func nesting(dictionaries: Bool) async throws {
        let deepest = nested(100, dictionaries: dictionaries)
        let xml = await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            let thread = Thread { done.resume(returning: try? PropertyListText.xml(from: deepest)) }
            thread.stackSize = 512 * 1024
            thread.start()
        }
        #expect(try #require(xml).contains("<string>x</string>"))
        for depth in [101, 2_000] {
            let list = nested(depth, dictionaries: dictionaries)
            #expect(throws: PropertyListText.Failure.tooDeep) { try PropertyListText.xml(from: list) }
        }
    }

    @Test("nesting counts through an object shared between a shallow and a deep place")
    func sharedNesting() {
        // The root holds object 61 first, which starts 60 arrays, and then object 1, 60 more ending in 61.
        var objects: [[UInt8]] = [[0xA2, 61, 1]]
        for level in 1...120 { objects.append([0xA1, UInt8(level + 1)]) }
        objects.append([0x51, 0x78])
        #expect(throws: PropertyListText.Failure.tooDeep) { try PropertyListText.xml(from: propertyList(objects)) }
    }

    @Test("the length limit covers long strings and data")
    func lengthLimit() throws {
        let text = try binary([String(repeating: "x", count: 5_000)])
        #expect(throws: PropertyListText.Failure.tooLarge) { try PropertyListText.xml(from: text, maxTextSize: 4_000) }
        #expect(try PropertyListText.xml(from: text, maxTextSize: 6_000).utf8.count > 5_000)
        let data = try binary([Data(count: 3_600)])
        #expect(throws: PropertyListText.Failure.tooLarge) { try PropertyListText.xml(from: data, maxTextSize: 4_000) }
    }

    @Test("the length limit counts escaped characters, object references, and indentation")
    func lengthLimitMatchesOutput() throws {
        let archive = propertyList([[0xAF, 0x10, 200] + [UInt8](repeating: 1, count: 200), [0x80, 5]])
        var nested: Any = [String](repeating: "&<>", count: 100)
        for _ in 0..<20 { nested = ["a&b": nested] }
        let lists = [archive, try binary(nested), try binary([String(repeating: "&é😀", count: 2_000), Data(count: 5_000)] as [Any]),
                     try binary(["list": (0..<200).map { ["n": $0, "on": true, "x": 0.5] as [String: Any] }])]
        for list in lists {
            let size = try PropertyListText.xml(from: list).utf8.count
            #expect(throws: PropertyListText.Failure.tooLarge) {
                try PropertyListText.xml(from: list, maxTextSize: size - 1)
            }
            // The estimate that runs first is close enough not to refuse lists well within the limit.
            #expect(try PropertyListText.xml(from: list, maxTextSize: size * 3 / 2).utf8.count == size)
        }
    }

    @Test("a cancelled task stops")
    func cancellation() async throws {
        let list = try binary(["a": 1])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PropertyListText.xml(from: list)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// A binary property list of already encoded objects, with two-byte offsets.
    private func propertyList(_ objects: [[UInt8]], referenceSize: UInt8 = 1, root: Int = 0) -> Data {
        var data = Data("bplist00".utf8)
        var offsets: [Int] = []
        for object in objects {
            offsets.append(data.count)
            data.append(contentsOf: object)
        }
        let table = data.count
        for offset in offsets { data.append(contentsOf: [UInt8(offset >> 8), UInt8(offset & 0xFF)]) }
        data.append(contentsOf: [0, 0, 0, 0, 0, 0, 2, referenceSize])
        for value in [objects.count, root, table] {
            data.append(contentsOf: (0..<8).reversed().map { UInt8((value >> ($0 * 8)) & 0xFF) })
        }
        return data
    }
}
