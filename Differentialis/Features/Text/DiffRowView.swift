import SwiftUI
import AppKit

/// Builds the attributed text for one diff line: syntax token foregrounds first, then the
/// changed-character backgrounds, then any Find matches on top (the current match strongest), so
/// intra-line highlights stay visible over code colors and a match is visible inside a change.
/// `tokens`, `ranges`, and Find matches are Character offsets into `text`.
///
/// Tabs are drawn expanded to the Tab Width setting. With Show Invisibles on (and `invisibles`
/// allowed), spaces and tabs are drawn as dim marks (the line-ending badge is a separate view,
/// `LineEndingBadge`). Only the drawing changes: copy actions read the row's own text.
@MainActor
func highlightedLine(_ text: String, ranges: [Range<Int>], color: Color,
                     tokens: [SyntaxToken] = [], palette: SyntaxPalette? = nil,
                     find: LineFindHighlights = LineFindHighlights(),
                     invisibles: Bool = true) -> AttributedString {
    let showInvisibles = invisibles && Theme.showInvisibles
    let display = DisplayLine(text, tabWidth: Theme.tabWidth, showInvisibles: showInvisibles)
    let tokens = display.isOneToOne ? tokens
        : tokens.map { SyntaxToken(range: display.map($0.range), kind: $0.kind) }
    var attr = syntaxColoredLine(display.text, tokens: tokens, palette: palette)
    let count = display.text.count
    // Walk each sorted set of ranges with one moving index, so many matches on a long line cost
    // one pass rather than a walk from the start per range.
    func paint(_ ranges: [Range<Int>], _ apply: (inout AttributedSubstring) -> Void) {
        var index = attr.characters.startIndex
        var offset = 0
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= offset, range.upperBound <= count, range.lowerBound < range.upperBound
            else { continue }
            let lower = attr.characters.index(index, offsetBy: range.lowerBound - offset)
            let upper = attr.characters.index(lower, offsetBy: range.count)
            apply(&attr[lower..<upper])
            index = upper
            offset = range.upperBound
        }
    }
    paint(display.marks) { $0.foregroundColor = Theme.invisibleMark }
    paint(display.trailingMarks) { $0.foregroundColor = Theme.trailingWhitespaceMark }
    paint(display.map(ranges)) { $0.backgroundColor = color }
    paint(display.map(find.matches)) { $0.backgroundColor = Theme.findMatch }
    if let current = find.current { paint([display.map(current)]) { $0.backgroundColor = Theme.findCurrentMatch } }
    return attr
}

/// One line of code in a diff row, with its line-ending badge beside it when invisibles are shown.
/// The badge is its own view, so selecting the line never copies it; VoiceOver reads the source
/// text, not the drawn marks.
///
/// With Wrap Lines off the line stays on one row at its full length, scrolled sideways with the
/// rest of its list (`codeLineLayout`); `column` names which kind of column it's in.
struct CodeLineText: View {
    let text: String
    let attributed: AttributedString
    var ending: String?
    var column = "lines"

    var body: some View {
        let wraps = Theme.wrapLines
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(attributed)
                .font(Theme.codeFont)
                .textSelection(.enabled)
                .fixedSize(horizontal: !wraps, vertical: true)
                .accessibilityLabel(Text(verbatim: text))
            if Theme.showInvisibles, let ending { LineEndingBadge(label: ending) }
        }
        .codeLineLayout(wraps: wraps, column: column)
    }
}

/// One side's line of a text diff: its code, highlighted, with its line-ending badge.
///
/// Equatable, and used with `.equatable()`, so the styled text is built again only when the line
/// itself changes, not each time the row around it does (dragging the column divider, moving to
/// another change). Theme settings are read in `body`, never passed in, so changing one redraws it.
struct DiffLineText: View, Equatable {
    let text: String
    let highlights: [Range<Int>]
    /// Changed characters are drawn as removed ones (A's side), else as added ones.
    let isRemoved: Bool
    let tokens: [SyntaxToken]
    let find: LineFindHighlights
    let ending: String?
    var column = "lines"

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isRemoved == rhs.isRemoved && lhs.column == rhs.column && lhs.ending == rhs.ending
            && lhs.highlights == rhs.highlights && lhs.find == rhs.find && lhs.tokens == rhs.tokens
            // By bytes: `==` calls NFC and NFD spellings the same text.
            && lhs.text.hasSameBytes(as: rhs.text)
    }

    var body: some View {
        CodeLineText(text: text,
                     attributed: highlightedLine(text, ranges: highlights,
                                                 color: isRemoved ? Theme.removedHighlight : Theme.addedHighlight,
                                                 tokens: tokens, palette: Theme.syntax, find: find),
                     ending: ending, column: column)
    }
}

/// A dim LF / CRLF / CR tag after a line, drawn with Show Invisibles on.
struct LineEndingBadge: View {
    let label: String

    var body: some View {
        Text(verbatim: label)
            .font(.system(size: max(7, Theme.codeFontSize * 0.68), weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.invisibleMark)
            .padding(.horizontal, 3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
            .accessibilityLabel("Line ending \(label)")
    }
}

/// Assembles the line segment by segment (one walk over the string) rather than indexing into
/// an `AttributedString` per token.
private func syntaxColoredLine(_ text: String, tokens: [SyntaxToken], palette: SyntaxPalette?) -> AttributedString {
    guard let palette, !tokens.isEmpty else { return AttributedString(text) }
    var result = AttributedString()
    var cursor = text.startIndex
    var offset = 0
    for token in tokens {
        // Tokens arrive sorted and disjoint; skip anything that isn't (or doesn't fit this text).
        guard token.range.lowerBound >= offset, !token.range.isEmpty,
              let start = text.index(cursor, offsetBy: token.range.lowerBound - offset,
                                     limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: token.range.count, limitedBy: text.endIndex)
        else { continue }
        if cursor < start { result.append(AttributedString(text[cursor..<start])) }
        var piece = AttributedString(text[start..<end])
        piece.foregroundColor = palette.color(for: token.kind)
        result.append(piece)
        cursor = end
        offset = token.range.upperBound
    }
    if cursor < text.endIndex { result.append(AttributedString(text[cursor...])) }
    return result
}

/// Find matches to draw on one line of text, in Character offsets.
struct LineFindHighlights: Equatable {
    var matches: [Range<Int>] = []
    var current: Range<Int>?
}

/// Find matches to draw on one diff row, per side.
struct RowFindHighlights: Equatable {
    var left = LineFindHighlights()
    var right = LineFindHighlights()
}

/// A single side-by-side diff row: two gutter+text halves sharing one height.
struct DiffRowView: View {
    let row: DiffRow
    var isCurrent: Bool = false
    /// Fixed width for the left half (the draggable column split); nil splits evenly.
    var leftWidth: CGFloat? = nil
    /// Syntax tokens for each side's line; empty when highlighting is off or unavailable.
    var leftTokens: [SyntaxToken] = []
    var rightTokens: [SyntaxToken] = []
    var find = RowFindHighlights()
    /// Each side's line ending, drawn as a badge with invisibles shown.
    var leftEnding: LineEnding? = nil
    var rightEnding: LineEnding? = nil
    var gutter = GutterLayout()
    /// The row's lines for Copy Hunk as Patch; nil where there's no change to copy.
    var hunkLines: HunkLines? = nil
    /// Copy Change to A / B for the row's change; nil where neither side can take it.
    var changeCopy: ChangeCopy? = nil

    var body: some View {
        HStack(spacing: 0) {
            half(number: row.leftNumber, text: row.leftText, highlights: row.leftHighlights,
                 tokens: leftTokens, kind: leftKind, side: .left, find: find.left, ending: leftEnding?.rawValue,
                 move: row.kind == .deleted ? row.move : nil,
                 badge: row.kind == .inserted && row.move?.startsBlock == true ? row.move : nil)
                .frame(width: leftWidth)
            Rectangle().fill(.primary.opacity(0.06)).frame(width: 1)
            half(number: row.rightNumber, text: row.rightText, highlights: row.rightHighlights,
                 tokens: rightTokens, kind: rightKind, side: .right, find: find.right, ending: rightEnding?.rawValue,
                 move: row.kind == .inserted ? row.move : nil,
                 badge: row.kind == .deleted && row.move?.startsBlock == true ? row.move : nil)
        }
        // An ignored difference (a blank line on one side only) stays visible, just dimmed.
        .opacity(row.isIgnored ? 0.45 : 1)
        .background(isCurrent ? Theme.brand.opacity(0.12) : .clear)
        // The first row of each change carries its copy arrows just right of the column divider
        // (1 pt wide), in the space B's gutter keeps for them.
        .overlay(alignment: .topLeading) {
            if let changeCopy, changeCopy.showsArrows, let leftWidth {
                ChangeCopyArrows(change: changeCopy)
                    // Centered on the row's first line, whatever the font size.
                    .frame(height: max(14, Theme.codeEmptyLineHeight))
                    .offset(x: leftWidth + 1 + LineNumberGutter.copyArrowInset)
            }
        }
        .contextMenu {
            DiffRowCopyMenu(left: row.leftText, right: row.rightText, hunkLines: hunkLines,
                            changeCopy: changeCopy)
        }
    }

    private enum Side { case left, right }

    private var leftKind: DiffRow.Kind {
        switch row.kind {
        case .inserted: return .equal    // left is empty for an insertion
        default: return row.kind
        }
    }
    private var rightKind: DiffRow.Kind {
        switch row.kind {
        case .deleted: return .equal     // right is empty for a deletion
        default: return row.kind
        }
    }

    @ViewBuilder
    private func half(number: Int?, text: String?, highlights: [Range<Int>], tokens: [SyntaxToken],
                      kind: DiffRow.Kind, side: Side, find: LineFindHighlights, ending: String?,
                      move: DiffRow.Move?, badge: DiffRow.Move?) -> some View {
        let accent = Theme.color(for: kind, moved: move != nil)
        let gutterWidth = side == .left ? gutter.splitWidth : gutter.rightSplitWidth
        // The number sits on the line's first baseline, so a wrapped line shows it once, at its top.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // line number gutter
            Text(number.map(String.init) ?? "")
                .font(Theme.gutterFont)
                .foregroundStyle(.secondary.opacity(0.7))
                .padding(.trailing, LineNumberGutter.splitTrailing)
                .frame(width: gutterWidth, alignment: .trailing)

            // line content
            lineText(text, highlights: highlights, tokens: tokens, side: side, find: find, ending: ending,
                     badge: badge)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1.5)
        // Fill the row's height, so the shorter half of a row whose other half wraps further
        // still gets its fill and change bar all the way down.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The change bar at the gutter's trailing edge, between the number and the code.
        .background(alignment: .leading) {
            Rectangle().fill(kind.isChange ? accent : .clear).frame(width: 2.5)
                .padding(.leading, max(0, gutterWidth - 2.5))
        }
        .background(Theme.fill(for: kind, moved: move != nil))
    }

    @ViewBuilder
    private func lineText(_ text: String?, highlights: [Range<Int>], tokens: [SyntaxToken], side: Side,
                          find: LineFindHighlights, ending: String?, badge: DiffRow.Move?) -> some View {
        if let text {
            DiffLineText(text: text, highlights: highlights, isRemoved: side == .left,
                         tokens: tokens, find: find, ending: ending, column: side == .left ? "left" : "right")
                .equatable()
                .foregroundStyle(.primary)
        } else {
            // empty placeholder for the absent side, which carries a moved block's label: the left
            // of a block's first inserted line ("Moved from A"), the right of its first deleted one
            Color.clear.frame(height: Theme.codeEmptyLineHeight)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    if let badge { MovedBlockBadge(move: badge, movedTo: side == .right) }
                }
        }
    }
}

/// The label on the first line of a moved block on each side: where its lines went (a deleted
/// block, "Moved to B") or came from (an inserted one, "Moved from A"). Clicking it goes there.
struct MovedBlockBadge: View {
    let move: DiffRow.Move
    /// A deleted block, whose lines moved to B; otherwise an inserted one, moved from A.
    let movedTo: Bool
    @Environment(\.revealMovedLines) private var reveal

    var body: some View {
        let lines = move.otherLines
        let numbers = lines.count == 1 ? "\(lines.lowerBound)" : "\(lines.lowerBound)–\(lines.upperBound)"
        let span = (lines.count == 1 ? "line " : "lines ") + numbers
        let label = movedTo ? "Moved to B" : "Moved from A"
        Button {
            reveal?(movedTo ? .right : .left, lines.lowerBound)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: movedTo ? "arrow.right" : "arrow.left")
                    .font(.system(size: 8, weight: .bold))
                Text(verbatim: "\(label) \(numbers)")
            }
            .font(.system(size: max(9, Theme.codeFontSize * 0.78), weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.badgeForeground)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Theme.moved, in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(reveal == nil)
        .help(movedTo ? "These lines moved to B, \(span). Click to go there."
              : "These lines moved here from A, \(span). Click to go there.")
        .accessibilityLabel("\(label), \(span)")
    }
}

/// Copy actions for a diff row. Per-line `textSelection` can't span rows, so this gives an explicit
/// way to copy whichever side you want (or both) without dragging across the split.
struct DiffRowCopyMenu: View {
    let left: String?
    let right: String?
    var hunkLines: HunkLines? = nil
    var changeCopy: ChangeCopy? = nil
    @Environment(\.copyDiffHunk) private var copyHunk
    @Environment(\.copyDiffChange) private var copyChange

    var body: some View {
        if let changeCopy, let copyChange {
            Button("Copy Change to B") { copyChange(changeCopy.lines, .aToB) }
                .disabled(!changeCopy.toB)
            Button("Copy Change to A") { copyChange(changeCopy.lines, .bToA) }
                .disabled(!changeCopy.toA)
            Divider()
        }
        if let left {
            Button("Copy Left") { copy(left) }
        }
        if let right {
            Button("Copy Right") { copy(right) }
        }
        if let left, let right {
            Button("Copy Both") { copy("\(left)\t\(right)") }
        }
        if let hunkLines, let copyHunk {
            Divider()
            Button("Copy Hunk as Patch") { copyHunk(hunkLines) }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// A diff row's A and B line numbers, naming the hunk Copy Hunk as Patch copies. A value rather
/// than a closure per row, so rows stay cheap to compare.
struct HunkLines: Equatable {
    var old: Int?
    var new: Int?
}

/// Which way a diff row's change can be copied, for its context menu and divider arrows. A value
/// rather than a closure per row (the action is `copyDiffChange`), so rows stay cheap to compare.
struct ChangeCopy: Equatable {
    var lines: HunkLines
    /// A can take B's lines (A is an editable file).
    var toA: Bool
    /// B can take A's lines.
    var toB: Bool
    /// The row starts its change, so it carries the arrows.
    var showsArrows: Bool
}

/// The → and ← buttons on the column divider at the start of a change: copy it to B or to A.
struct ChangeCopyArrows: View {
    let change: ChangeCopy
    @Environment(\.copyDiffChange) private var copyChange

    var body: some View {
        HStack(spacing: 0) {
            if change.toB {
                arrow("arrow.right", direction: .aToB,
                      help: "Copy this change to B: replace B’s lines with A’s (⌥⌘→ for the current change)",
                      label: "Copy change to B")
            }
            if change.toA {
                arrow("arrow.left", direction: .bToA,
                      help: "Copy this change to A: replace A’s lines with B’s (⌥⌘← for the current change)",
                      label: "Copy change to A")
            }
        }
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.brand.opacity(0.35), lineWidth: 0.5))
    }

    private func arrow(_ systemImage: String, direction: TwoWayMerge.Direction,
                       help: String, label: String) -> some View {
        Button {
            copyChange?(change.lines, direction)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.brand)
                .frame(width: LineNumberGutter.copyArrowWidth, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}

extension EnvironmentValues {
    /// Copies the patch hunk covering a row's lines; set by the text diff that owns the rows.
    @Entry var copyDiffHunk: ((HunkLines) -> Void)? = nil
    /// Copies the change holding a row's lines to the other side; set by the text diff when a
    /// side is an editable file.
    @Entry var copyDiffChange: ((HunkLines, TwoWayMerge.Direction) -> Void)? = nil
    /// Scrolls to a line on one side; set by the text diff for the moved-block labels.
    @Entry var revealMovedLines: ((DiffSide, Int) -> Void)? = nil
}

/// Line-number column widths for one diff, sized to its widest line number in the gutter font.
struct GutterLayout: Equatable {
    /// One number column, padding included.
    var numberWidth: CGFloat = 22
    /// How many copy arrows a change starts with: one for each side that takes copies.
    var copyArrows = 0

    /// A split half's gutter (change bar, number, padding), never narrower than it used to be.
    var splitWidth: CGFloat { LineNumberGutter.splitWidth(numberWidth: numberWidth) }

    /// The right half's, with room for the copy arrows beside its numbers.
    var rightSplitWidth: CGFloat {
        LineNumberGutter.splitWidth(numberWidth: numberWidth, copyArrows: copyArrows)
    }

    @MainActor
    static func current(maxLine: Int, copyArrows: Int = 0) -> GutterLayout {
        // The same family rule as `Theme.gutterFont`: a custom font only if it's still installed.
        let size = max(8, Theme.codeFontSize - 1.5)
        var font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        if let name = ThemeManager.shared.codeFontName, ThemeManager.monospaceFontFamilies.contains(name),
           let custom = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) {
            font = custom
        }
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: font]).width
        let digits = LineNumberGutter.digits(forMaxLine: maxLine)
        return GutterLayout(numberWidth: LineNumberGutter.width(digits: digits, digitWidth: digitWidth),
                            copyArrows: copyArrows)
    }
}

/// A collapsed run of unchanged lines that can be expanded.
struct DiffGapView: View {
    let count: Int
    let onExpand: () -> Void

    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10, weight: .bold))
                Text("\(count) unchanged line\(count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.03))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(Rectangle().fill(.primary.opacity(0.06)).frame(height: 1), alignment: .top)
        .overlay(Rectangle().fill(.primary.opacity(0.06)).frame(height: 1), alignment: .bottom)
    }
}
