import Foundation
import AppKit
import UniformTypeIdentifiers

/// Where one side of a comparison gets its bytes from.
enum ComparisonSource: Hashable {
    case file(URL)
    case text(content: String, name: String)
    case gitBlob(repo: URL, ref: String, path: String, label: String)
    case workingCopy(repo: URL, path: String)
    case empty(name: String)

    /// `ComparisonSource` is exhaustively switched over by a few presentation helpers. Keeping the
    /// index representation behind this explicit constructor lets Git comparisons model the index
    /// without making those unrelated switches aware of Git's storage layers.
    private static let indexReference = "\u{1f}differentialis-index\u{1f}"

    static func gitIndex(repo: URL, path: String) -> ComparisonSource {
        .gitBlob(repo: repo, ref: indexReference, path: path, label: "Index")
    }

    static func isIndexReference(_ ref: String) -> Bool {
        ref == indexReference
    }

    enum ContentKind { case text, image, folder, binary }

    var displayName: String {
        switch self {
        case .file(let url): return url.lastPathComponent
        case .text(_, let name): return name
        case .gitBlob(_, let ref, let path, let label):
            let sourceLabel = Self.isIndexReference(ref) ? "Index" : label
            return "\((path as NSString).lastPathComponent) — \(sourceLabel)"
        case .workingCopy(_, let path): return "\((path as NSString).lastPathComponent) — Working Copy"
        case .empty(let name): return name
        }
    }

    /// A short subtitle for path bars / shelves.
    var subtitle: String {
        switch self {
        case .file(let url): return url.deletingLastPathComponent().path
        case .text(let content, _):
            guard !content.isEmpty else { return "Pasted text · empty" }
            let lines = ComparisonSource.lineCount(of: content)
            return "Pasted text · \(lines) line\(lines == 1 ? "" : "s")"
        case .gitBlob(_, let ref, let path, let label):
            if Self.isIndexReference(ref) { return "Index · \(path)" }
            if ref == ":2" || ref == ":3" { return "\(label) · \(path)" }
            return "\(ref):\(path)"
        case .workingCopy(_, let path): return path
        case .empty: return ""
        }
    }

    /// Line count matching `LineDiff.split` (CR, LF, and CRLF terminators; a final newline does
    /// not start another line), without allocating the lines themselves.
    static func lineCount(of text: String) -> Int {
        var count = 0
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 0x0A {
                if previous != 0x0D { count += 1 }
            } else if byte == 0x0D {
                count += 1
            }
            previous = byte
        }
        let endsWithNewline = previous == 0x0A || previous == 0x0D
        return endsWithNewline ? count : count + 1
    }

    var fileExtension: String? {
        switch self {
        case .file(let url): return url.pathExtension.lowercased()
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path):
            return (path as NSString).pathExtension.lowercased()
        case .text, .empty: return nil
        }
    }

    /// The syntax-highlighting language implied by this source's file name, if any.
    var syntaxLanguage: SyntaxLanguage? {
        switch self {
        case .file(let url): return SyntaxLanguage(fileName: url.lastPathComponent)
        case .gitBlob(_, _, let path, _), .workingCopy(_, let path): return SyntaxLanguage(fileName: path)
        case .text, .empty: return nil
        }
    }

    var isDirectory: Bool {
        if case .file(let url) = self {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
        return false
    }

    /// Best-effort content classification. This is called from `Comparison.mode(for:)` inside
    /// SwiftUI view bodies, so it MUST stay cheap and MUST NOT shell out to git: a synchronous
    /// `Process.waitUntilExit` re-enters the SwiftUI update loop and crashes (see GitChangeset).
    /// It therefore decides from the extension first, and only sniffs a bounded prefix of on-disk
    /// sources — never the whole file, never an NSImage decode, never a git subprocess.
    var kind: ContentKind {
        if isDirectory { return .folder }
        if let ext = fileExtension, let type = UTType(filenameExtension: ext) {
            // SVG conforms to `.image`, but it is XML that AppKit can't decode into pixels, so it
            // opens as a text diff instead of an image view that can only report a decode failure.
            if type.conforms(to: .svg) { return .text }
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .plainText) {
                return .text
            }
        }
        // Cheap byte sniff for on-disk sources only (git blobs would require a subprocess, so they
        // default to text). Reads at most 4 KB, so it can't beachball on a huge file.
        if let sample = sniffPrefix() {
            return Self.classifySniffedPrefix(sample, truncated: sample.count == Self.sniffLimit)
        }
        return .text
    }

    /// How many leading bytes `kind` reads from an on-disk source with an unrecognised extension.
    static let sniffLimit = 4096

    /// Classifies a sniffed prefix as text or binary. `truncated` means the prefix may end partway
    /// through the file (and so partway through a multi-byte UTF-8 character). Follows what
    /// `decodeText` handles well: BOM-marked UTF-8/UTF-16, plain UTF-8, and NUL-free 8-bit text
    /// (shown via its Latin-1 fallback) count as text; NULs or many control bytes mean binary.
    /// BOM-less UTF-16 still sniffs as binary because of its NULs.
    static func classifySniffedPrefix(_ sample: Data, truncated: Bool) -> ContentKind {
        if sample.isEmpty { return .text }
        if sample.starts(with: [0xEF, 0xBB, 0xBF])              // UTF-8 BOM
            || sample.starts(with: [0xFF, 0xFE])                // UTF-16 LE BOM
            || sample.starts(with: [0xFE, 0xFF]) {              // UTF-16 BE BOM
            return .text
        }
        if sample.contains(0) { return .binary }                // NUL byte ⇒ binary
        let utf8 = truncated ? trimmingIncompleteUTF8Tail(sample) : sample
        if String(data: utf8, encoding: .utf8) != nil { return .text }
        // Not UTF-8 and no NULs: 8-bit text (decoded via the Latin-1 fallback) has almost no C0
        // control bytes besides tab/LF/FF/CR/ESC, whereas compressed or packed data is full of them.
        let controls = sample.reduce(0) { count, byte in
            switch byte {
            case 0x09, 0x0A, 0x0C, 0x0D, 0x1B: return count       // tab, LF, FF, CR, ESC
            case 0x00..<0x20, 0x7F: return count + 1
            default: return count
            }
        }
        return controls * 100 <= sample.count ? .text : .binary   // ≤ 1% control bytes ⇒ text
    }

    /// Drops a final UTF-8 sequence that the prefix cut short (a lead byte followed by fewer
    /// continuation bytes than it announces), so a character straddling the sniff boundary
    /// doesn't make an otherwise valid UTF-8 prefix fail to decode. Anything else is left as is.
    static func trimmingIncompleteUTF8Tail(_ data: Data) -> Data {
        let bytes = [UInt8](data.suffix(4))
        var continuations = 0
        var index = bytes.count - 1
        while index >= 0, bytes[index] & 0xC0 == 0x80, continuations < 3 {
            continuations += 1
            index -= 1
        }
        guard index >= 0 else { return data }
        let expected: Int
        switch bytes[index] {
        case 0xC2...0xDF: expected = 1
        case 0xE0...0xEF: expected = 2
        case 0xF0...0xF4: expected = 3
        default: return data
        }
        guard continuations < expected else { return data }
        return data.prefix(data.count - continuations - 1)
    }

    /// The on-disk URL backing this source, if any (nil for git blobs, in-memory text, empty).
    private var onDiskURL: URL? {
        switch self {
        case .file(let url): return url
        case .workingCopy(let repo, let path): return repo.appendingPathComponent(path)
        default: return nil
        }
    }

    /// Reads a bounded prefix for text/binary sniffing without loading the whole file.
    private func sniffPrefix(_ limit: Int = ComparisonSource.sniffLimit) -> Data? {
        guard let url = onDiskURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: limit)) ?? Data()
    }

    func loadData() throws -> Data {
        switch self {
        case .file(let url): return try Data(contentsOf: url)
        case .text(let content, _): return Data(content.utf8)
        case .gitBlob(let repo, let ref, let path, _):
            if Self.isIndexReference(ref) {
                return try GitRepository(url: repo).indexData(path: path)
            }
            return try GitRepository(url: repo).blobData(ref: ref, path: path)
        case .workingCopy(let repo, let path):
            return try Data(contentsOf: repo.appendingPathComponent(path))
        case .empty: return Data()
        }
    }

    func loadText() throws -> String {
        Self.decodeText(try loadData())
    }

    /// Decodes text with BOM/UTF-16 detection so UTF-16 and BOM-prefixed files don't render as
    /// mojibake. Latin-1 is the last resort because it round-trips any byte (never fails), which is
    /// why it must come after the real candidates rather than swallowing them.
    static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {              // UTF-8 BOM
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.starts(with: [0xFF, 0xFE]),                     // UTF-16 LE BOM
           let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return s }
        if data.starts(with: [0xFE, 0xFF]),                     // UTF-16 BE BOM
           let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        // No BOM but lots of NULs ⇒ likely UTF-16 without a BOM.
        let sample = data.prefix(4096)
        let nulCount = sample.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        if nulCount > sample.count / 4 {
            if let s = String(data: data, encoding: .utf16LittleEndian) { return s }
            if let s = String(data: data, encoding: .utf16BigEndian) { return s }
        }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    func loadImage() -> NSImage? {
        guard let data = try? loadData() else { return nil }
        return ImageDecoder.image(from: data)
    }
}
