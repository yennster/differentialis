import Foundation

/// A component in an MDX document, such as `<Chart kind="bar" />`. It is shown by name with its
/// properties as written. Nothing in it is ever run.
struct MarkdownComponent: Hashable, Sendable {
    struct Property: Hashable, Sendable {
        /// Empty for a spread, such as `{...props}`.
        var name: String
        /// As written, with its quotes or braces; nil for a property that is only a name.
        var value: String?
    }

    /// Empty for a fragment, `<>`.
    var name: String
    var properties: [Property] = []

    /// The parts of a component's line of text, for coloring it.
    enum Part: Hashable, Sendable { case name, property, value }

    /// The component's text piece by piece, with each piece's `Character` offset.
    var pieces: [(part: Part, property: Int?, text: String, start: Int)] {
        var pieces: [(part: Part, property: Int?, text: String, start: Int)] = []
        var offset = 0
        func add(_ part: Part, _ property: Int?, _ text: String) {
            if offset > 0 { offset += 1 }
            pieces.append((part, property, text, offset))
            offset += text.count
        }
        add(.name, nil, name.isEmpty ? "<>" : name)
        for (index, property) in properties.enumerated() {
            if !property.name.isEmpty { add(.property, index, property.name) }
            if let value = property.value { add(.value, index, value) }
        }
        return pieces
    }

    /// What marks count in: the pieces with a space between each.
    var plain: String { pieces.map(\.text).joined(separator: " ") }

    /// Values up to this long are marked whole when they change; longer ones by word.
    private static let maximumWholeValue = 40

    /// Properties are matched by name, so moving one isn't a change to the others.
    static func marks(_ a: MarkdownComponent, _ b: MarkdownComponent) -> (left: [Range<Int>], right: [Range<Int>]) {
        var left: [Range<Int>] = [], right: [Range<Int>] = []
        // Which property of the same name each one faces: a component can have several spreads.
        var others: [ExactText: [Int]] = [:]
        for (index, property) in b.properties.enumerated().reversed() { others[ExactText(property.name), default: []].append(index) }
        let facing = a.properties.map { others[ExactText($0.name)]?.popLast() }
        var values: [Int: (text: String, start: Int)] = [:]
        let faced = Set(facing.compactMap(\.self))
        func whole(_ text: String, _ start: Int) -> Range<Int> { start..<(start + text.count) }
        let isRenamed = !a.name.hasSameBytes(as: b.name)
        for piece in b.pieces {
            switch (piece.property, piece.part) {
            case (nil, _): if isRenamed { right.append(whole(piece.text, piece.start)) }
            case (let index?, _) where !faced.contains(index): right.append(whole(piece.text, piece.start))
            case (let index?, .value): values[index] = (piece.text, piece.start)
            default: break
            }
        }
        for piece in a.pieces {
            guard let index = piece.property else {
                if isRenamed { left.append(whole(piece.text, piece.start)) }
                continue
            }
            guard let other = facing[index] else { left.append(whole(piece.text, piece.start)); continue }
            guard piece.part == .value else { continue }
            guard let new = values.removeValue(forKey: other) else { left.append(whole(piece.text, piece.start)); continue }
            guard !piece.text.hasSameBytes(as: new.text) else { continue }
            var marks = (left: [0..<piece.text.count], right: [0..<new.text.count])
            if max(piece.text.count, new.text.count) > maximumWholeValue {
                marks = MarkdownDiff.textMarks(MarkdownText([MarkdownSpan(text: piece.text)]), MarkdownText([MarkdownSpan(text: new.text)]))
            }
            left += marks.left.map { ($0.lowerBound + piece.start)..<($0.upperBound + piece.start) }
            right += marks.right.map { ($0.lowerBound + new.start)..<($0.upperBound + new.start) }
        }
        // A value whose property has none on the other side.
        for (old, new) in facing.enumerated() where a.properties[old].value == nil {
            if let new, let value = values[new] { right.append(whole(value.text, value.start)) }
        }
        return (left, right.sorted { $0.lowerBound < $1.lowerBound })
    }

    /// Which pieces to draw of an enormous component, and which part of each: changed ones before others.
    func excerpt(_ marks: [Range<Int>], limit: Int = 200, characters: Int = 2_000) -> [(piece: Int, range: Range<Int>)] {
        let pieces = pieces
        var next = 0
        var first: [Int: Int] = [:]
        for (index, piece) in pieces.enumerated() {
            let end = piece.start + piece.text.count
            while next < marks.count, marks[next].upperBound <= piece.start { next += 1 }
            if next < marks.count, marks[next].lowerBound < end { first[index] = max(0, marks[next].lowerBound - piece.start) }
        }
        var shown = Set(pieces.indices.prefix(1)).union(first.keys.sorted().prefix(limit))
        for index in pieces.indices where shown.count < limit { shown.insert(index) }
        return shown.sorted().map { index in
            (index, MarkdownExcerpt.characters(count: pieces[index].text.count, focus: first[index], limit: characters))
        }
    }
}
