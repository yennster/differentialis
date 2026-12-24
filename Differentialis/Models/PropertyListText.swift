import Foundation

/// Turns a binary property list into the XML one with the same contents, for a text diff.
enum PropertyListText {
    enum Failure: LocalizedError, Equatable {
        case invalid, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalid: return "One of these property lists is damaged or can’t be written as XML."
            case .tooLarge: return "These property lists are too large to show as text."
            }
        }
    }

    /// The largest file worth turning into text.
    static let maxFileSize = 8_000_000
    /// The longest XML to make. A property list can refer to one object from many places, each
    /// written out in full, so a tiny file can stand for gigabytes of text.
    static let maxTextSize = 24_000_000

    /// `data` as XML with every dictionary's keys sorted, so the order they were stored in doesn't
    /// show up as a difference.
    static func xml(from data: Data, maxTextSize: Int = maxTextSize) throws -> String {
        guard data.count <= maxFileSize else { throw Failure.tooLarge }
        // Damaged binary data can still read as an old-style text property list: a single string.
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: &format),
              format == .binary else { throw Failure.invalid }
        var budget = maxTextSize
        try spend(&budget, on: list, depth: 0)
        guard let xml = try? PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0) else {
            throw Failure.invalid
        }
        return String(decoding: xml, as: UTF8.self)
    }

    /// Takes about the XML's length for `value` off `budget`, stopping as soon as it runs out.
    private static func spend(_ budget: inout Int, on value: Any, depth: Int) throws {
        budget -= depth + 20   // indentation and tags
        guard budget >= 0 else { throw Failure.tooLarge }
        switch value {
        case let text as String:
            budget -= text.utf8.count
        case let data as Data:
            budget -= data.count / 3 * 4
        case let array as [Any]:
            for element in array { try spend(&budget, on: element, depth: depth + 1) }
        case let dictionary as [String: Any]:
            for (key, element) in dictionary {
                budget -= key.utf8.count + depth + 12
                try spend(&budget, on: element, depth: depth + 1)
            }
        default:
            break
        }
        guard budget >= 0 else { throw Failure.tooLarge }
    }
}
