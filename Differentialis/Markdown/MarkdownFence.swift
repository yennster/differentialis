import Foundation

/// Follows fenced code line by line, for passes over a document's source that must leave code alone.
struct MarkdownFence {
    private var fence: (byte: UInt8, count: Int)?

    var isOpen: Bool { fence != nil }

    /// Takes the next line, without its line ending. A fence can be in a quote or a list item.
    mutating func read(_ line: ArraySlice<UInt8>) {
        func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
        func isBlank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
        var rest = line
        while let byte = rest.first {
            if isBlank(byte) || byte == UInt8(ascii: ">") {
                rest.removeFirst()
            } else if fence == nil, [UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "+")].contains(byte),
                      let next = rest.dropFirst().first, isBlank(next) {
                rest = rest.dropFirst(2)
            } else if fence == nil, isDigit(byte) {
                let after = rest.drop(while: isDigit)
                guard let dot = after.first, dot == UInt8(ascii: ".") || dot == UInt8(ascii: ")"),
                      let next = after.dropFirst().first, isBlank(next) else { return }
                rest = after.dropFirst(2)
            } else {
                break
            }
        }
        guard let byte = rest.first, byte == UInt8(ascii: "`") || byte == UInt8(ascii: "~") else { return }
        let info = rest.drop { $0 == byte }
        let count = info.startIndex - rest.startIndex
        if let open = fence {
            if byte == open.byte, count >= open.count, info.allSatisfy(isBlank) { fence = nil }
        } else if count >= 3, byte == UInt8(ascii: "~") || !info.contains(byte) {
            fence = (byte, count)
        }
    }
}
