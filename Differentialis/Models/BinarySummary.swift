import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum BinarySideState: Equatable, Sendable {
    case present(size: Int64, sha: String, format: BinaryFormat? = nil)
    case absent
    case unreadable
}

enum BinaryComparisonVerdict: Equatable, Sendable {
    case identical, different, added, removed, absent, unavailable
}

/// What the binary view says about two files.
struct BinaryComparisonResult: Equatable, Sendable {
    var a: BinarySideState
    var b: BinarySideState
    /// Offset of the first byte that isn't the same on both sides. When one file is the start of
    /// the other, that is where the shorter one ends. Nil when they match or can't be compared.
    var firstDifference: Int64? = nil

    var verdict: BinaryComparisonVerdict {
        switch (a, b) {
        case (.unreadable, _), (_, .unreadable):
            return .unavailable
        case (.absent, .present):
            return .added
        case (.present, .absent):
            return .removed
        case (.absent, .absent):
            return .absent
        case let (.present(_, lhs, _), .present(_, rhs, _)):
            return lhs == rhs ? .identical : .different
        }
    }

    /// Both sides are binary property lists, so they can be compared as text (`PropertyListText`).
    var isPropertyLists: Bool {
        guard case .present(_, _, .binaryPropertyList?) = a,
              case .present(_, _, .binaryPropertyList?) = b else { return false }
        return true
    }

    /// How B's size differs from A's, such as "+1,024 bytes"; nil unless both files are there and differ.
    var sizeChange: String? {
        guard verdict == .different, case .present(let old, _, _) = a, case .present(let new, _, _) = b else {
            return nil
        }
        if old == new { return "Same size" }
        return (new > old ? "+" : "−") + Self.byteCount(abs(new - old))
    }

    /// Where the files start to differ, in words; nil when there is no such place to name.
    var firstDifferenceText: String? {
        guard verdict == .different, let firstDifference,
              case .present(let old, _, _) = a, case .present(let new, _, _) = b else { return nil }
        if old == 0 { return "A is empty" }
        if new == 0 { return "B is empty" }
        let offset = Self.hexOffset(firstDifference)
        if firstDifference == old { return "A ends at \(offset), where B continues" }
        if firstDifference == new { return "B ends at \(offset), where A continues" }
        return "First difference at \(offset)"
    }

    static func byteCount(_ count: Int64) -> String {
        "\(count.formatted()) byte\(count == 1 ? "" : "s")"
    }

    static func hexOffset(_ offset: Int64) -> String {
        let digits = String(offset, radix: 16, uppercase: true)
        return "0x" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits
    }
}

/// A file's bytes in pieces of `chunkSize`, all but the last of them full, so two files read in
/// step stay at the same offset.
struct ByteChunks {
    private enum Storage {
        case file(FileHandle)
        case data(Data)
    }

    private var storage: Storage
    private let chunkSize: Int

    init(_ data: Data, chunkSize: Int = 1 << 20) {
        storage = .data(data)
        self.chunkSize = chunkSize
    }

    init(contentsOf url: URL, chunkSize: Int = 1 << 20) throws {
        storage = .file(try FileHandle(forReadingFrom: url))
        self.chunkSize = chunkSize
    }

    /// The next piece, empty at the end.
    mutating func next() throws -> Data {
        switch storage {
        case .data(let rest):
            storage = .data(rest.dropFirst(chunkSize))
            return rest.prefix(chunkSize)
        case .file(let handle):
            var chunk = Data()
            while chunk.count < chunkSize,
                  let more = try Self.read(handle, chunkSize - chunk.count), !more.isEmpty {
                if chunk.isEmpty { chunk = more } else { chunk.append(more) }
            }
            return chunk
        }
    }

    private static func read(_ handle: FileHandle, _ count: Int) throws -> Data? {
        #if canImport(ObjectiveC)
        // Keeps the pieces of a huge file from piling up until the whole read is over.
        return try autoreleasepool { try handle.read(upToCount: count) }
        #else
        return try handle.read(upToCount: count)
        #endif
    }
}

/// Reads two files once, in step, for their sizes, leading bytes, and first difference, handing
/// each piece over for hashing. Never holds more than a piece of each.
struct ByteScan {
    struct Side {
        var size: Int64 = 0
        var prefix = Data()
        /// The file wasn't there to read, or reading it failed partway.
        var failed = false
    }

    private(set) var a = Side()
    private(set) var b = Side()
    private(set) var firstDifference: Int64?

    /// Nil when the task is cancelled. A side passed as nil is `failed`.
    init?(_ a: ByteChunks?, _ b: ByteChunks?, onA: (Data) -> Void = { _ in }, onB: (Data) -> Void = { _ in }) {
        var aChunks = a, bChunks = b
        var offset: Int64 = 0
        while true {
            if Task.isCancelled { return nil }
            let left = Self.read(&aChunks, into: &self.a, onA)
            let right = Self.read(&bChunks, into: &self.b, onB)
            if left.isEmpty, right.isEmpty { break }
            if firstDifference == nil, let index = Self.firstDifference(left, right) {
                firstDifference = offset + Int64(index)
            }
            offset += Int64(max(left.count, right.count))
        }
        if self.a.failed || self.b.failed { firstDifference = nil }
    }

    private static func read(_ chunks: inout ByteChunks?, into side: inout Side, _ visit: (Data) -> Void) -> Data {
        guard !side.failed else { return Data() }
        guard let chunk = try? chunks?.next() else {
            side.failed = true
            return Data()
        }
        if side.prefix.count < BinaryFormat.prefixLength {
            side.prefix.append(chunk.prefix(BinaryFormat.prefixLength - side.prefix.count))
        }
        side.size += Int64(chunk.count)
        if !chunk.isEmpty { visit(chunk) }
        return chunk
    }

    /// The first index where the two differ, or the shorter one's length when it starts the other.
    static func firstDifference(_ a: Data, _ b: Data) -> Int? {
        if a == b { return nil }
        return a.withUnsafeBytes { a in
            b.withUnsafeBytes { b in
                let common = min(a.count, b.count)
                return (0..<common).first { a[$0] != b[$0] } ?? common
            }
        }
    }
}

#if canImport(CryptoKit)
extension BinaryComparisonResult {
    /// Reads both sides; nil when the task is cancelled. Blocking (and git blobs run git), so call
    /// it off the main actor.
    static func load(_ a: ComparisonSource, _ b: ComparisonSource) -> BinaryComparisonResult? {
        var aHash = SHA256(), bHash = SHA256()
        let aChunks = a.isAbsent ? nil : try? chunks(of: a)
        if Task.isCancelled { return nil }
        let bChunks = b.isAbsent ? nil : try? chunks(of: b)
        guard let scan = ByteScan(aChunks, bChunks,
                                  onA: { aHash.update(data: $0) }, onB: { bHash.update(data: $0) }) else { return nil }
        func state(_ source: ComparisonSource, _ side: ByteScan.Side, _ hash: SHA256) -> BinarySideState {
            if source.isAbsent { return .absent }
            if side.failed { return .unreadable }
            return .present(size: side.size, sha: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                            format: BinaryFormat.detect(prefix: side.prefix))
        }
        return BinaryComparisonResult(a: state(a, scan.a, aHash), b: state(b, scan.b, bHash),
                                      firstDifference: scan.firstDifference)
    }

    private static func chunks(of source: ComparisonSource) throws -> ByteChunks {
        switch source {
        case .file(let url):
            return try ByteChunks(contentsOf: url)
        // A link or submodule reads as text describing it (see `loadData`), not as bytes.
        case .workingCopy(let repo, let path) where !source.isLinkOrSubmoduleOnDisk:
            return try ByteChunks(contentsOf: repo.appendingPathComponent(path))
        default:
            return ByteChunks(try source.loadData())
        }
    }
}
#endif
