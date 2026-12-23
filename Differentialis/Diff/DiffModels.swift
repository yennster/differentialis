import Foundation

/// A single alignment row in a two-way diff, suitable for side-by-side rendering.
struct DiffRow: Identifiable, Hashable {
    enum Kind: Hashable {
        case equal
        case inserted   // present only on the right (B)
        case deleted    // present only on the left (A)
        case modified   // changed line pair (A ↔ B) with intra-line highlights
    }

    let id = UUID()
    var kind: Kind
    var leftNumber: Int?
    var rightNumber: Int?
    var leftText: String?
    var rightText: String?
    /// Character-offset ranges (into `leftText` / `rightText`) that differ.
    var leftHighlights: [Range<Int>] = []
    var rightHighlights: [Range<Int>] = []
    /// A difference the line-matching options ignore: a line pair that matches only under the
    /// options (case or whitespace differs), or a blank line present on only one side. Its `kind`
    /// is `.equal`, so it never counts as a change; views draw it dimmed.
    var isIgnored = false
    /// Set on a deleted or inserted line that belongs to a moved block (`MovedLines`).
    var move: Move? = nil

    static func == (lhs: DiffRow, rhs: DiffRow) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A diff document broken into visible row groups and collapsible gaps.
struct DiffDocument {
    enum Section: Identifiable {
        case rows([DiffRow])
        case gap(id: UUID, hiddenCount: Int, rows: [DiffRow])

        var id: String {
            switch self {
            case .rows(let r): return "rows-\(r.first?.id.uuidString ?? "empty")-\(r.count)"
            case .gap(let id, _, _): return "gap-\(id.uuidString)"
            }
        }
    }

    var sections: [Section]
    var stats: DiffStats
    /// Every row in order, including those inside collapsed gaps; next/previous navigation, Find,
    /// and Go to Line all rely on that.
    var allRows: [DiffRow]

    var isIdentical: Bool { stats.insertions == 0 && stats.deletions == 0 && stats.modifications == 0 }
}

extension DiffRow.Kind {
    var isChange: Bool { self != .equal }
}

/// A string compared by its exact UTF-8 bytes. Swift's `String ==` treats canonically equivalent
/// text as equal (NFC "café" == NFD "cafe\u{0301}"), but the bytes on disk differ and `git diff`
/// and Copy as Patch report a change, so the diff and merge engines align lines with this instead.
struct ExactText: Hashable {
    let text: String

    init(_ text: String) { self.text = text }

    static func == (lhs: ExactText, rhs: ExactText) -> Bool { lhs.text.hasSameBytes(as: rhs.text) }

    func hash(into hasher: inout Hasher) {
        var text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        hasher.combine(text.utf8.count)
    }

    /// Whether two line lists are equal byte for byte, line by line.
    static func equal(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.hasSameBytes(as: $1) }
    }
}

extension String {
    /// Byte equality, unlike `==`, which calls canonically equivalent NFC and NFD text equal.
    /// Use it wherever "did the text change" decides what to write or redraw.
    func hasSameBytes(as other: String) -> Bool { utf8.elementsEqual(other.utf8) }
}

/// A character compared by its exact UTF-8 bytes, for the intra-line diff (see `ExactText`).
struct ExactCharacter: Hashable {
    let character: Character

    static func == (lhs: ExactCharacter, rhs: ExactCharacter) -> Bool {
        lhs.character.utf8.elementsEqual(rhs.character.utf8)
    }

    func hash(into hasher: inout Hasher) {
        for byte in character.utf8 { hasher.combine(byte) }
    }
}
