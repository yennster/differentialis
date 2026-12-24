import Testing
import Foundation
@testable import Differentialis

@Suite("Merge encoding")
struct MergeEncodingTests {
    private let utf8BOM = TextFileEncoding(kind: .utf8, hasBOM: true)
    private let utf16 = TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true)
    private let latin1 = TextFileEncoding(kind: .latin1, hasBOM: false)

    private func shared(_ sides: (String, TextFileEncoding)...) throws -> TextFileEncoding {
        TextFileEncoding.shared(by: try sides.map { try #require($0.1.encode($0.0)) })
    }

    @Test("sides in one encoding share it, with or without a byte-order mark")
    func sameEncoding() throws {
        let utf32 = TextFileEncoding(kind: .utf32BigEndian, hasBOM: true)
        let unmarkedUTF16 = TextFileEncoding(kind: .utf16LittleEndian, hasBOM: false)
        for encoding in [utf8BOM, utf16, latin1, .utf8, utf32, unmarkedUTF16] {
            #expect(try shared(("café", encoding), ("cafés", encoding), ("un café", encoding)) == encoding)
        }
        // A mark is enough to tell an ASCII file's encoding.
        #expect(try shared(("a", utf8BOM), ("b", utf8BOM), ("c", utf8BOM)) == utf8BOM)
    }

    @Test("sides that differ fall back to UTF-8")
    func differentEncodings() throws {
        #expect(try shared(("café", utf16), ("café", utf16), ("café", .utf8)) == .utf8)
        #expect(try shared(("a", utf8BOM), ("b", utf8BOM), ("c", .utf8)) == .utf8)
        #expect(try shared(("a", utf16), ("b", utf16), ("c", .utf8)) == .utf8)
        #expect(try shared(("café", latin1), ("café", latin1), ("café", .utf8)) == .utf8)
        let bigEndian = TextFileEncoding(kind: .utf16BigEndian, hasBOM: true)
        #expect(try shared(("a", utf16), ("b", bigEndian), ("c", utf16)) == .utf8)
    }

    @Test("an empty side has no say, such as the missing Base of an add/add conflict")
    func emptySides() throws {
        #expect(try shared(("", .utf8), ("café", utf16), ("cafés", utf16)) == utf16)
        #expect(try shared(("", .utf8), ("", .utf8), ("", .utf8)) == .utf8)
    }

    @Test("ASCII sides go along with Latin-1, whose bytes they have")
    func asciiAndLatin1() throws {
        #expect(try shared(("cafe", .utf8), ("café", latin1), ("cafes", .utf8)) == latin1)
        #expect(try shared(("a", .utf8), ("b", .utf8), ("c", .utf8)) == .utf8)
    }

    @Test("bytes that don't decode exactly fall back to UTF-8")
    func lossySides() throws {
        let broken = Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF])
        #expect(TextFileEncoding.shared(by: [broken, broken, broken]) == .utf8)
        // One such side is enough.
        let good = try #require(utf8BOM.encode("café"))
        #expect(TextFileEncoding.shared(by: [good, broken, good]) == .utf8)
    }
}
