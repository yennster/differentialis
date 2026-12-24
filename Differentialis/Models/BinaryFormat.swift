import Foundation

/// A file format recognized by its leading ("magic") bytes, whatever the file is called.
struct BinaryFormat: Equatable, Sendable {
    var name: String

    static let binaryPropertyList = BinaryFormat(name: "Binary property list")

    /// How many leading bytes `detect` looks at. Enough for all but a Windows executable whose PE
    /// header comes unusually late, which then has no format.
    static let prefixLength = 4096

    /// The format of a file starting with `prefix`; nil when nothing matches.
    static func detect(prefix: Data) -> BinaryFormat? {
        let bytes = [UInt8](prefix.prefix(prefixLength))
        if bytes.starts(with: Array("bplist00".utf8)) { return .binaryPropertyList }
        return name(of: bytes).map(BinaryFormat.init)
    }

    private static func name(of bytes: [UInt8]) -> String? {
        if let name = machO(bytes) ?? mediaContainer(bytes) { return name }
        for (magic, name) in signatures where bytes.starts(with: magic) { return name }
        if has("ustar", in: bytes, at: 257) { return "Tar archive" }
        // Signatures made of letters could start a text file, so check what follows them.
        if has("BZh", in: bytes, at: 0),
           has("1AY&SY", in: bytes, at: 4) || bytes.dropFirst(4).starts(with: [0x17, 0x72, 0x45, 0x38, 0x50, 0x90]) {
            return "Bzip2 archive"
        }
        if has("ID3", in: bytes, at: 0), bytes.count > 3, (2...4).contains(bytes[3]) { return "MP3 audio" }
        // "MZ" alone is only two letters, so follow it to the PE header.
        if has("MZ", in: bytes, at: 0), let header = littleEndian32(bytes, at: 0x3C),
           has("PE\0\0", in: bytes, at: Int(header)) {
            return "Windows executable"
        }
        return nil
    }

    private static let signatures: [([UInt8], String)] = [
        ([0x50, 0x4B, 0x03, 0x04], "ZIP archive"),
        ([0x50, 0x4B, 0x05, 0x06], "ZIP archive"),   // an empty one
        ([0x50, 0x4B, 0x07, 0x08], "ZIP archive"),   // a split one
        (Array("SQLite format 3\0".utf8), "SQLite 3 database"),
        (Array("%PDF-".utf8), "PDF document"),
        ([0x1F, 0x8B], "Gzip archive"),
        ([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00], "XZ archive"),
        ([0x28, 0xB5, 0x2F, 0xFD], "Zstandard archive"),
        ([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], "7-Zip archive"),
        (Array("Rar!".utf8) + [0x1A, 0x07], "RAR archive"),
        (Array("xar!\0".utf8), "XAR archive"),
        (Array("!<arch>\n".utf8), "Ar archive"),
        (Array("BOMStore".utf8), "BOM store"),
        (Array("NIBArchive".utf8), "Compiled nib"),
        ([0x7F, 0x45, 0x4C, 0x46], "ELF binary"),
        ([0x00, 0x61, 0x73, 0x6D], "WebAssembly module"),
        (Array("OTTO\0".utf8), "OpenType font"),
        ([0x00, 0x01, 0x00, 0x00, 0x00], "TrueType font"),
        (Array("ttcf\0".utf8), "Font collection"),
        (Array("wOFF".utf8), "WOFF font"),
        (Array("wOF2".utf8), "WOFF2 font"),
        ([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "PNG image"),
        ([0xFF, 0xD8, 0xFF], "JPEG image"),
        (Array("GIF87a".utf8), "GIF image"),
        (Array("GIF89a".utf8), "GIF image"),
        ([0x49, 0x49, 0x2A, 0x00], "TIFF image"),
        ([0x4D, 0x4D, 0x00, 0x2A], "TIFF image"),
        (Array("icns\0".utf8), "Icon image"),
        (Array("fLaC".utf8), "FLAC audio"),
        (Array("OggS".utf8), "Ogg media"),
        ([0x1A, 0x45, 0xDF, 0xA3], "Matroska or WebM video"),
        ([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], "Microsoft compound file"),
    ]

    /// RIFF and ISO media files, which name what they hold after a size.
    private static func mediaContainer(_ bytes: [UInt8]) -> String? {
        if has("RIFF", in: bytes, at: 0) {
            if has("WAVE", in: bytes, at: 8) { return "WAV audio" }
            if has("AVI ", in: bytes, at: 8) { return "AVI video" }
            if has("WEBP", in: bytes, at: 8) { return "WebP image" }
        }
        guard has("ftyp", in: bytes, at: 4) else { return nil }
        if has("qt  ", in: bytes, at: 8) { return "QuickTime movie" }
        if has("M4A ", in: bytes, at: 8) { return "MPEG-4 audio" }
        if has("avif", in: bytes, at: 8) { return "AVIF image" }
        if ["heic", "heix", "mif1"].contains(where: { has($0, in: bytes, at: 8) }) { return "HEIF image" }
        if ["isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "dash"]
            .contains(where: { has($0, in: bytes, at: 8) }) { return "MPEG-4 media" }
        return "ISO media file"
    }

    /// Mach-O files with their architectures, and Java classes, which share a universal binary's
    /// first four bytes.
    private static func machO(_ bytes: [UInt8]) -> String? {
        guard let magic = bigEndian32(bytes, at: 0) else { return nil }
        switch magic {
        case 0xCFFA_EDFE, 0xCEFA_EDFE:
            guard let cpu = littleEndian32(bytes, at: 4), let subtype = littleEndian32(bytes, at: 8) else { return nil }
            return "Mach-O \(architecture(cpu, subtype))"
        case 0xCAFE_BABE, 0xCAFE_BABF:
            guard let count = bigEndian32(bytes, at: 4) else { return nil }
            // A class file has its version here, and the first one ever released was 45.
            if magic == 0xCAFE_BABE, count >= 45 { return "Java class" }
            let stride = magic == 0xCAFE_BABE ? 20 : 32
            let architectures = (0..<min(Int(count), 45)).compactMap { index -> String? in
                guard let cpu = bigEndian32(bytes, at: 8 + index * stride),
                      let subtype = bigEndian32(bytes, at: 12 + index * stride) else { return nil }
                return architecture(cpu, subtype)
            }
            return architectures.isEmpty ? nil : "Mach-O universal (\(architectures.joined(separator: ", ")))"
        default:
            return nil
        }
    }

    private static func architecture(_ cpu: UInt32, _ subtype: UInt32) -> String {
        switch cpu {
        case 0x0100_000C: return subtype & 0xFF == 2 ? "arm64e" : "arm64"   // the high byte holds flags
        case 0x0200_000C: return "arm64_32"
        case 0x0100_0007: return "x86_64"
        case 12: return "arm"
        case 7: return "i386"
        case 18: return "ppc"
        case 0x0100_0012: return "ppc64"
        default: return "unknown architecture"
        }
    }

    private static func has(_ text: String, in bytes: [UInt8], at offset: Int) -> Bool {
        offset <= bytes.count && bytes[offset...].starts(with: text.utf8)
    }

    private static func bigEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset + 4 <= bytes.count else { return nil }
        return bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        bigEndian32(bytes, at: offset)?.byteSwapped
    }
}
