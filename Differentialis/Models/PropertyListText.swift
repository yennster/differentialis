import Foundation

/// Turns a binary property list into the XML one with the same contents, for a text diff.
enum PropertyListText {
    enum Failure: LocalizedError, Equatable {
        case invalid, tooLarge, tooDeep

        var errorDescription: String? {
            switch self {
            case .invalid: return "One of these property lists is damaged or can’t be written as XML."
            case .tooLarge: return "One of these property lists is too large to show as text."
            case .tooDeep: return "One of these property lists is nested too deeply to show as text."
            }
        }
    }

    /// The largest file worth turning into text.
    static let maxFileSize = 8_000_000
    /// The longest XML to make. A property list can refer to one object from many places, each
    /// written out in full, so a tiny file can stand for gigabytes of text.
    static let maxTextSize = 8_000_000

    /// `data` as XML with every dictionary's keys sorted, so the order they were stored in doesn't
    /// show up as a difference.
    static func xml(from data: Data, maxTextSize: Int = maxTextSize) throws -> String {
        guard data.count <= maxFileSize else { throw Failure.tooLarge }
        // First, since only reading the objects one by one is safe with such a file.
        try BinaryPropertyListSize.check(data, limit: maxTextSize)
        // Damaged binary data can still read as an old-style text property list: a single string.
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: &format),
              format == .binary else { throw Failure.invalid }
        try Task.checkCancellation()
        guard let xml = try? PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0) else {
            throw Failure.invalid
        }
        guard xml.count <= maxTextSize else { throw Failure.tooLarge }
        return String(decoding: xml, as: UTF8.self)
    }
}

/// Works out about how long a binary property list is as XML from its object table, measuring each
/// object once however many places refer to it.
private struct BinaryPropertyListSize {
    /// An object's XML, unindented: each line gains a character for every level it is nested.
    private struct Size {
        var bytes: Int
        var lines: Int
        /// How many containers deep it goes.
        var levels = 0
    }

    private enum Measured {
        case not, inProgress, done(Size)
    }

    /// Real lists nest a few levels. Reading and writing one recurses, here and in Foundation, and a
    /// background thread's stack (512 KB) runs out within a few hundred.
    private static let maxDepth = 100

    private let bytes: [UInt8]
    private let limit: Int
    private let offsetSize: Int
    private let referenceSize: Int
    private var table: Int
    private var measured: [Measured]

    /// Throws `tooLarge` for XML over about `limit` bytes, and `invalid` for a malformed file.
    static func check(_ data: Data, limit: Int) throws {
        guard data.count >= 40, data.starts(with: Array("bplist00".utf8)) else { throw PropertyListText.Failure.invalid }
        var file = try BinaryPropertyListSize(bytes: [UInt8](data), limit: limit)
        _ = try file.size(of: file.integer(at: data.count - 16, count: 8), depth: 0)
    }

    private init(bytes: [UInt8], limit: Int) throws {
        self.bytes = bytes
        self.limit = limit
        // The trailer: sizes of offsets and references, then the object count, root, and offset table.
        let trailer = bytes.count - 32
        offsetSize = Int(bytes[trailer + 6])
        referenceSize = Int(bytes[trailer + 7])
        measured = []
        table = 0
        let count = try integer(at: trailer + 8, count: 8)
        table = try integer(at: trailer + 24, count: 8)
        guard (1...8).contains(offsetSize), (1...8).contains(referenceSize), count > 0, table <= trailer,
              count <= (trailer - table) / offsetSize else { throw PropertyListText.Failure.invalid }
        measured = Array(repeating: .not, count: count)
    }

    private func integer(at offset: Int, count: Int) throws -> Int {
        guard offset >= 0, count >= 0, count <= bytes.count, offset <= bytes.count - count else {
            throw PropertyListText.Failure.invalid
        }
        let value = bytes[offset..<offset + count].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let result = Int(exactly: value) else { throw PropertyListText.Failure.invalid }
        return result
    }

    private mutating func size(of object: Int, depth: Int) throws -> Size {
        guard measured.indices.contains(object) else { throw PropertyListText.Failure.invalid }
        guard depth <= Self.maxDepth else { throw PropertyListText.Failure.tooDeep }
        switch measured[object] {
        case .done(let size): return size
        case .inProgress: throw PropertyListText.Failure.invalid   // it contains itself
        case .not: break
        }
        try Task.checkCancellation()
        measured[object] = .inProgress
        let size = try measure(at: integer(at: table + object * offsetSize, count: offsetSize), depth: depth)
        guard size.bytes <= limit else { throw PropertyListText.Failure.tooLarge }
        // Not just `depth`: an object measured near the root can be used again far below it.
        guard size.levels <= Self.maxDepth else { throw PropertyListText.Failure.tooDeep }
        measured[object] = .done(size)
        return size
    }

    private mutating func measure(at offset: Int, depth: Int) throws -> Size {
        let marker = try integer(at: offset, count: 1)
        switch marker >> 4 {
        case 0x0: return Size(bytes: 8, lines: 1)
        case 0x1, 0x2: return Size(bytes: 24, lines: 1)
        case 0x3: return Size(bytes: 34, lines: 1)
        case 0x8: return Size(bytes: 58, lines: 4)   // a dictionary with the referred object's number
        case 0x4:
            let (count, _) = try length(at: offset, marker: marker, width: 1)
            let encoded = (count + 2) / 3 * 4
            let lines = encoded / 76 + 1
            return Size(bytes: 15 + encoded + lines, lines: lines + 2)
        case 0x5, 0x6:
            return Size(bytes: 18 + (try textLength(at: offset, marker: marker)), lines: 1)
        case 0xA, 0xC:
            let (count, start) = try length(at: offset, marker: marker, width: referenceSize)
            var total = Size(bytes: 17, lines: 2)
            for index in 0..<count { try add(child(start, index), to: &total, depth: depth) }
            return total
        case 0xD:
            let (count, start) = try length(at: offset, marker: marker, width: 2 * referenceSize)
            var total = Size(bytes: 15, lines: 2)
            for index in 0..<2 * count { try add(child(start, index), to: &total, depth: depth) }
            return total
        default: throw PropertyListText.Failure.invalid
        }
    }

    private func child(_ start: Int, _ index: Int) throws -> Int {
        try integer(at: start + index * referenceSize, count: referenceSize)
    }

    private mutating func add(_ object: Int, to total: inout Size, depth: Int) throws {
        let size = try size(of: object, depth: depth + 1)
        total.bytes += size.bytes + size.lines
        total.lines += size.lines
        total.levels = max(total.levels, size.levels + 1)
        guard total.bytes <= limit else { throw PropertyListText.Failure.tooLarge }
    }

    /// An object's element count and where its elements start, checked to fit in the file.
    private func length(at offset: Int, marker: Int, width: Int) throws -> (count: Int, start: Int) {
        var count = marker & 0xF, start = offset + 1
        if count == 0xF {
            // Fifteen or more: the count follows as an integer object.
            let integerMarker = try integer(at: start, count: 1)
            guard integerMarker >> 4 == 1, integerMarker & 0xF <= 3 else { throw PropertyListText.Failure.invalid }
            let size = 1 << (integerMarker & 0xF)
            count = try integer(at: start + 1, count: size)
            start += 1 + size
        }
        guard start <= bytes.count, count <= (bytes.count - start) / width else { throw PropertyListText.Failure.invalid }
        return (count, start)
    }

    /// A string's length in UTF-8 with `&`, `<`, and `>` escaped. The file stores ASCII or UTF-16.
    private func textLength(at offset: Int, marker: Int) throws -> Int {
        let width = marker >> 4 == 0x6 ? 2 : 1
        let (count, start) = try length(at: offset, marker: marker, width: width)
        var total = 0
        for index in stride(from: start, to: start + count * width, by: width) {
            let unit = width == 1 ? UInt16(bytes[index]) : UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
            switch unit {
            case 0x26: total += 5
            case 0x3C, 0x3E: total += 4
            case ..<0x80: total += 1
            case ..<0x800, 0xD800...0xDFFF: total += 2
            default: total += 3
            }
        }
        return total
    }
}
