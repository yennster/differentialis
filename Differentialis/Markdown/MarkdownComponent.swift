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

    /// Properties are matched by name, so moving one isn't a change to the others.
    static func marks(_ a: MarkdownComponent, _ b: MarkdownComponent) -> (left: [Range<Int>], right: [Range<Int>]) {
        func ranges(_ component: MarkdownComponent, _ other: MarkdownComponent) -> [Range<Int>] {
            var others: [ExactText: [Property]] = [:]
            for property in other.properties { others[ExactText(property.name), default: []].append(property) }
            // Which property of the same name each one faces: a component can have several spreads.
            var seen: [ExactText: Int] = [:]
            let facing = component.properties.map { property -> Property? in
                let name = ExactText(property.name)
                let index = seen[name, default: 0]
                seen[name] = index + 1
                guard let same = others[name], index < same.count else { return nil }
                return same[index]
            }
            return component.pieces.compactMap { piece in
                let isChanged: Bool
                if let index = piece.property {
                    switch piece.part {
                    case .value: isChanged = facing[index]?.value.map(ExactText.init)
                        != component.properties[index].value.map(ExactText.init)
                    default: isChanged = facing[index] == nil
                    }
                } else {
                    isChanged = !component.name.hasSameBytes(as: other.name)
                }
                return isChanged ? piece.start..<(piece.start + piece.text.count) : nil
            }
        }
        return (ranges(a, b), ranges(b, a))
    }
}
