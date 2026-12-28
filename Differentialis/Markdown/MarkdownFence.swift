import Foundation

/// Follows fenced code line by line, for passes over a document's source that must leave code alone.
/// Call `begin` with each line, look at `isOpen` to tell whether the line is code, then call `read`.
struct MarkdownFence {
    private struct Fence {
        var byte: UInt8
        var count: Int
        /// The quotes around it, and the column its list item's text starts at.
        var quotes: Int
        var column: Int
    }

    private var fence: Fence?
    private var quotes = 0
    /// The columns at which the text of the open list items starts, outermost first.
    private var items: [Int] = []

    var isOpen: Bool { fence != nil }

    /// Where the text of the innermost open list item starts.
    var itemColumn: Int { items.last ?? 0 }

    /// A line that ends an open fence, such as one the document never closes.
    var closing: String? {
        fence.map { String(repeating: "> ", count: $0.quotes) + String(repeating: " ", count: $0.column)
            + String(repeating: Character(UnicodeScalar($0.byte)), count: $0.count) }
    }

    /// Reads past up to `limit` quote marks and gives what is left, how many there were, and how far the
    /// rest is indented.
    private static func open(_ line: ArraySlice<UInt8>, limit: Int = .max)
        -> (rest: ArraySlice<UInt8>, quotes: Int, column: Int) {
        var rest = line, quotes = 0
        while true {
            let (inside, column) = unindented(rest)
            guard quotes < limit, column <= 3, inside.first == UInt8(ascii: ">") else { return (inside, quotes, column) }
            quotes += 1
            rest = inside.dropFirst()
            if rest.first == 0x20 { rest = rest.dropFirst() }
        }
    }

    private static func unindented(_ line: ArraySlice<UInt8>, from start: Int = 0) -> (rest: ArraySlice<UInt8>, column: Int) {
        var rest = line, column = start
        while let byte = rest.first, byte == 0x20 || byte == 0x09 {
            column = byte == 0x20 ? column + 1 : (column / 4 + 1) * 4
            rest = rest.dropFirst()
        }
        return (rest, column)
    }

    /// Ends the fence if this line is outside the quote or list item it is in.
    mutating func begin(_ line: ArraySlice<UInt8>) {
        guard let open = fence else { return }
        let (rest, quotes, column) = Self.open(line, limit: open.quotes)
        if quotes < open.quotes || !rest.isEmpty && column < open.column { fence = nil }
    }

    /// Takes a line, without its line ending.
    mutating func read(_ line: ArraySlice<UInt8>) {
        if let open = fence {
            let (rest, _, column) = Self.open(line, limit: open.quotes)
            let end = rest.drop { $0 == open.byte }
            if column - open.column <= 3, end.startIndex - rest.startIndex >= open.count,
               end.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { fence = nil }
            return
        }
        var (rest, depth, column) = Self.open(line)
        guard !rest.isEmpty else { return }
        if depth != quotes {
            quotes = depth
            items = []
        }
        while let last = items.last, last > column { items.removeLast() }
        while column - (items.last ?? 0) <= 3, let width = Self.listMarker(rest) {
            let (text, start) = Self.unindented(rest.dropFirst(width), from: column + width)
            // Text far from the marker is code in the item, which starts one space after it.
            items.append(text.isEmpty || start > column + width + 4 ? column + width + 1 : start)
            (rest, column) = (text, start)
        }
        guard column - (items.last ?? 0) <= 3, let byte = rest.first, byte == UInt8(ascii: "`") || byte == UInt8(ascii: "~")
        else { return }
        let info = rest.drop { $0 == byte }
        let count = info.startIndex - rest.startIndex
        if count >= 3, byte == UInt8(ascii: "~") || !info.contains(byte) {
            fence = Fence(byte: byte, count: count, quotes: depth, column: items.last ?? 0)
        }
    }

    /// The width of a bullet or number at the start of the text, if there is one.
    static func listMarker(_ text: ArraySlice<UInt8>) -> Int? {
        let digits = text.prefix(10).prefix { (0x30...0x39).contains($0) }.count
        guard digits <= 9 else { return nil }
        let after = text.dropFirst(digits)
        let markers = digits > 0 ? [UInt8(ascii: "."), UInt8(ascii: ")")] : [UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+")]
        guard let mark = after.first, markers.contains(mark) else { return nil }
        guard let next = after.dropFirst().first else { return digits + 1 }
        return next == 0x20 || next == 0x09 ? digits + 1 : nil
    }
}
