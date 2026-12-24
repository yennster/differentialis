import Foundation

/// How a text file's bytes were decoded, so an edited file can be written back the same way:
/// the same encoding, byte order, and byte-order mark. `ComparisonSource.decodeText` picks it.
struct TextFileEncoding: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case utf8, utf16LittleEndian, utf16BigEndian, utf32LittleEndian, utf32BigEndian, latin1
    }

    var kind: Kind
    /// The file starts with a byte-order mark, which is not part of the decoded text.
    var hasBOM: Bool

    static let utf8 = TextFileEncoding(kind: .utf8, hasBOM: false)

    /// A short name for alerts and help text ("UTF-16 LE with BOM").
    var name: String {
        let base: String
        switch kind {
        case .utf8: base = "UTF-8"
        case .utf16LittleEndian: base = "UTF-16 LE"
        case .utf16BigEndian: base = "UTF-16 BE"
        case .utf32LittleEndian: base = "UTF-32 LE"
        case .utf32BigEndian: base = "UTF-32 BE"
        case .latin1: base = "Latin-1"
        }
        return hasBOM ? "\(base) with BOM" : base
    }

    private var stringEncoding: String.Encoding {
        switch kind {
        case .utf8: return .utf8
        case .utf16LittleEndian: return .utf16LittleEndian
        case .utf16BigEndian: return .utf16BigEndian
        case .utf32LittleEndian: return .utf32LittleEndian
        case .utf32BigEndian: return .utf32BigEndian
        case .latin1: return .isoLatin1
        }
    }

    private var bom: [UInt8] {
        guard hasBOM else { return [] }
        switch kind {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: return [0xFF, 0xFE]
        case .utf16BigEndian: return [0xFE, 0xFF]
        case .utf32LittleEndian: return [0xFF, 0xFE, 0x00, 0x00]
        case .utf32BigEndian: return [0x00, 0x00, 0xFE, 0xFF]
        case .latin1: return []
        }
    }

    /// The bytes for `text` in this encoding, BOM included. Nil when a character can't be stored in
    /// it (a Latin-1 file can't hold an emoji); nothing is ever replaced or dropped.
    func encode(_ text: String) -> Data? {
        var data = Data(bom)
        if kind == .utf8 {
            data.append(contentsOf: text.utf8)
            return data
        }
        guard let body = text.data(using: stringEncoding, allowLossyConversion: false) else { return nil }
        // Foundation's fixed-endian UTF-16/32 encoders add no BOM of their own, but strip one if a
        // future version does, so the file never gains a second mark.
        // A text that itself starts with U+FEFF keeps it.
        let ownMark: [UInt8] = TextFileEncoding(kind: kind, hasBOM: true).bom
        if !ownMark.isEmpty, kind != .latin1, text.unicodeScalars.first != "\u{FEFF}",
           body.starts(with: ownMark) {
            data.append(body.dropFirst(ownMark.count))
        } else {
            data.append(body)
        }
        return data
    }

    /// Decodes `data` with BOM/UTF-16/UTF-32 detection so Unicode files don't render as mojibake,
    /// and says how. Latin-1 is the last resort because it round-trips any byte (never fails),
    /// which is why it must come after the real candidates rather than swallowing them. The
    /// encoding is nil only when the bytes had to be decoded lossily (never in practice).
    static func decode(_ data: Data) -> (text: String, encoding: TextFileEncoding?) {
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]),         // UTF-32 LE BOM (must precede UTF-16 LE)
           let s = String(data: data.dropFirst(4), encoding: .utf32LittleEndian) {
            return (s, TextFileEncoding(kind: .utf32LittleEndian, hasBOM: true))
        }
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]),         // UTF-32 BE BOM
           let s = String(data: data.dropFirst(4), encoding: .utf32BigEndian) {
            return (s, TextFileEncoding(kind: .utf32BigEndian, hasBOM: true))
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {              // UTF-8 BOM
            // Lossy for invalid bytes; `roundTrips` catches that before the file can be edited.
            return (String(decoding: data.dropFirst(3), as: UTF8.self), TextFileEncoding(kind: .utf8, hasBOM: true))
        }
        if data.starts(with: [0xFF, 0xFE]),                     // UTF-16 LE BOM
           let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
            return (s, TextFileEncoding(kind: .utf16LittleEndian, hasBOM: true))
        }
        if data.starts(with: [0xFE, 0xFF]),                     // UTF-16 BE BOM
           let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
            return (s, TextFileEncoding(kind: .utf16BigEndian, hasBOM: true))
        }
        // No BOM but lots of NULs ⇒ likely UTF-16 without a BOM. This must run before the UTF-8
        // attempt: mostly-ASCII UTF-16 (`00 48 00 65…`) is also valid UTF-8, NULs and all. Pick
        // endianness from whether NULs land on even offsets (BE: 00 48) or odd offsets (LE:
        // 48 00), since Foundation's UTF-16 LE decoder accepts almost any even-length byte
        // sequence as CJK characters.
        let sample = data.prefix(4096)
        var evenNuls = 0
        var oddNuls = 0
        for (offset, byte) in sample.enumerated() where byte == 0 {
            if offset & 1 == 0 { evenNuls += 1 } else { oddNuls += 1 }
        }
        if evenNuls + oddNuls > sample.count / 4 {
            let candidates: [Kind] = evenNuls > oddNuls
                ? [.utf16BigEndian, .utf16LittleEndian]
                : [.utf16LittleEndian, .utf16BigEndian]
            for kind in candidates {
                let encoding = TextFileEncoding(kind: kind, hasBOM: false)
                if let s = String(data: data, encoding: encoding.stringEncoding) { return (s, encoding) }
            }
        }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        if let s = String(data: data, encoding: .isoLatin1) {
            return (s, TextFileEncoding(kind: .latin1, hasBOM: false))
        }
        return (String(decoding: data, as: UTF8.self), nil)
    }

    /// The decode may have guessed wrong, so the text can't be trusted to move between files:
    /// - it doesn't re-encode to the same bytes (an odd byte after a UTF-16 BOM, invalid UTF-8
    ///   after a UTF-8 BOM);
    /// - the text holds NULs (BOM-less UTF-32 read as UTF-16, or not text at all);
    /// - it fell back to Latin-1, which takes any bytes: Windows-1252, Windows-1251, GBK, and other
    ///   legacy encodings land there too, and their text would be mojibake in another file.
    static func isUncertain(_ data: Data, decodedAs encoding: TextFileEncoding?, text: String) -> Bool {
        guard let encoding else { return true }
        if encoding.kind == .latin1 { return true }
        if encoding.encode(text) != data { return true }
        return text.unicodeScalars.contains("\u{0}")
    }

    /// The encoding to write `data`'s text back with, only if writing the unchanged text gives
    /// back exactly `data`. Anything else (bytes a decoder replaced, an odd trailing byte in
    /// UTF-16) would change parts of the file nobody edited, so such a file stays read-only.
    static func roundTripping(_ data: Data) -> (text: String, encoding: TextFileEncoding)? {
        let decoded = decode(data)
        guard let encoding = decoded.encoding, encoding.encode(decoded.text) == data else { return nil }
        return (decoded.text, encoding)
    }

    /// The encoding a merge of these files (base, left, right) is saved in: the one they share, or
    /// UTF-8 when they differ or one of them doesn't re-encode to its own bytes.
    ///
    /// An empty file has no encoding, so it doesn't count. An ASCII file has the same bytes in UTF-8
    /// and Latin-1, so it agrees with Latin-1 sides: adding the first é to one keeps its bytes.
    static func shared(by files: [Data]) -> TextFileEncoding {
        var found: Set<TextFileEncoding> = []
        var plainASCII = false
        for data in files where !data.isEmpty {
            guard let encoding = roundTripping(data)?.encoding else { return .utf8 }
            if encoding == .utf8, data.allSatisfy({ $0 < 0x80 }) {
                plainASCII = true
            } else {
                found.insert(encoding)
            }
        }
        guard found.count == 1, let only = found.first else { return .utf8 }
        return plainASCII && only != TextFileEncoding(kind: .latin1, hasBOM: false) ? .utf8 : only
    }
}
