import SwiftUI

/// One rendered block: one side's version, or both woven into one.
struct MarkdownBlockView: View, Equatable {
    enum Version { case old, new, woven }

    /// The row it belongs to.
    let id: UUID
    let version: Version
    let block: MarkdownBlock
    var removed = MarkdownMarks()
    var added = MarkdownMarks()
    /// Set where only one side has the block.
    var whole: Change?
    let style: MarkdownPreviewStyle
    let tokens: [[SyntaxToken]]

    enum Change { case removed, added }

    /// A row's blocks never change; an edit makes new rows. Theme settings are read in `body`.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.version == rhs.version && lhs.style == rhs.style
    }

    private var size: CGFloat { Theme.codeFontSize + 2 }

    private func highlight(_ change: Change) -> Color {
        change == .removed ? Theme.removedHighlight : Theme.addedHighlight
    }

    var body: some View {
        let links = block.links
        contained
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LinkTooltip(links: links))
    }

    // MARK: - Quotes and lists

    private var contained: some View {
        var view = AnyView(content.padding(.top, topPadding).padding(.bottom, 5))
        for (index, container) in block.containers.enumerated().reversed() {
            switch container {
            case .quote:
                view = AnyView(view
                    .foregroundStyle(.secondary)
                    .padding(.leading, 15)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.secondary.opacity(0.45)).frame(width: 3)
                    })
            case .item(let item):
                view = AnyView(HStack(alignment: .top, spacing: 0) {
                    marker(item, depth: index)
                        .padding(.top, topPadding)
                        .frame(width: markerWidth(item), alignment: .trailing)
                        .padding(.trailing, 8)
                    view
                })
            }
        }
        return view
    }

    private var topPadding: CGFloat {
        if case .heading(let level, _) = block.content { return level <= 2 ? 12 : 9 }
        return 5
    }

    private func markerWidth(_ item: MarkdownBlock.Item) -> CGFloat {
        let digits = item.number.map { String($0).count } ?? 1
        return max(size * 1.2, CGFloat(digits) * size * 0.65 + size * 0.4)
    }

    @ViewBuilder
    private func marker(_ item: MarkdownBlock.Item, depth: Int) -> some View {
        if !item.isStart {
            Color.clear.frame(height: 1)
        } else if let isChecked = item.isChecked {
            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                .font(.system(size: size))
                .foregroundStyle(isChecked ? Theme.brand : Color.secondary)
                .background(markerFill, in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel(isChecked ? "Done" : "Not done")
        } else {
            Text(verbatim: item.number.map { "\($0)." } ?? (depth.isMultiple(of: 2) ? "•" : "◦"))
                .font(.system(size: size, weight: item.number == nil ? .bold : .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .background(markerFill, in: RoundedRectangle(cornerRadius: 3))
        }
    }

    private var markerFill: Color {
        removed.marker ? highlight(.removed) : added.marker ? highlight(.added) : .clear
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch block.content {
        case .heading(let level, let text):
            paragraph(text, size: size * [1.9, 1.45, 1.2, 1.05, 1, 1][min(max(level, 1), 6) - 1], weight: .bold)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            paragraph(text, size: size)
        case .code(let language, let text):
            code(text, language: language)
        case .html(let text):
            excerpted(count: text.count) { range in
                styled(MarkdownText([MarkdownSpan(text: text, style: .html)]),
                       changes: changes(removed.text, added.text, count: text.count), size: size, range: range)
            }
        case .rule:
            Rectangle().fill(.secondary.opacity(0.35)).frame(height: 2).padding(.vertical, 8)
                .accessibilityHidden(true)
        case .table(let table):
            tableView(table)
        }
    }

    private func paragraph(_ text: MarkdownText, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        let count = text.count
        return excerpted(count: count) { range in
            styled(text, changes: changes(removed.text, added.text, count: count),
                   size: size, weight: weight, range: range)
                .lineSpacing(size * 0.18)
        }
    }

    private func code(_ text: String, language: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if removed.language || added.language {
                Text(verbatim: language ?? "No language")
                    .font(Theme.codeFont(size: size * 0.8))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(highlight(removed.language ? .removed : .added), in: RoundedRectangle(cornerRadius: 3))
            }
            excerpted(count: text.count) { range in
                Text(styledCode(text, range: range))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    /// Text for the part of a block that is drawn, saying so when that isn't all of it.
    private func excerpted(count: Int, @ViewBuilder _ text: (Range<Int>) -> some View) -> some View {
        let range = MarkdownExcerpt.characters(count: count, focus: removed.focus ?? added.focus)
        return VStack(alignment: .leading, spacing: 6) {
            text(range)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if range.count < count { excerptNote("Part of a long block. The text diff has the rest.") }
        }
    }

    private func excerptNote(_ text: String) -> some View {
        Label(text, systemImage: "ellipsis")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
    }

    // MARK: - Tables

    private func tableView(_ table: MarkdownTable) -> some View {
        let rows = MarkdownExcerpt.rows(table, changed: removed.changedRows.union(added.changedRows))
        let columns = min(table.alignments.count, MarkdownExcerpt.maximumColumns)
        let line = Color.primary.opacity(0.13)
        let limit = MarkdownExcerpt.cellCharacters(cells: rows.count * columns)
        let isCut = rows.count < table.rows.count || columns < table.alignments.count
            || rows.contains { row in table.rows[row].prefix(columns).contains { $0.count > limit } }
        return VStack(alignment: .leading, spacing: 6) {
            MarkdownTableLayout(columns: max(1, columns), minimum: minimumWidths(table, rows, columns)) {
                ForEach(rows, id: \.self) { row in
                    ForEach(0..<columns, id: \.self) { column in
                        cell(table, row, column, limit: limit)
                            .clipped()
                            .overlay { Rectangle().strokeBorder(line, lineWidth: 0.5) }
                    }
                }
            }
            .overlay { Rectangle().strokeBorder(line, lineWidth: 0.5) }
            if isCut { excerptNote("Part of a large table. The text diff has the rest.") }
        }
        .padding(.vertical, 3)
    }

    /// Room for each column's longest word, so narrow panes wrap between words.
    private func minimumWidths(_ table: MarkdownTable, _ rows: [Int], _ columns: Int) -> [Double] {
        (0..<columns).map { column in
            let longest = rows.lazy.map { row in
                column < table.rows[row].count ? MarkdownExcerpt.longestWord(table.rows[row][column]) : 0
            }.max() ?? 0
            return Double(longest) * Double(size) * 0.58 + 18
        }
    }

    private func cell(_ table: MarkdownTable, _ row: Int, _ column: Int, limit: Int) -> some View {
        let text = column < table.rows[row].count ? table.rows[row][column] : MarkdownText()
        let place = MarkdownMarks.Cell(row: row, column: column)
        let count = text.count
        let cellChange: Change? = removed.isWhole(place) ? .removed : added.isWhole(place) ? .added : nil
        let ranges = (removed: removed.cells[place] ?? [], added: added.cells[place] ?? [])
        let changes = changes(ranges.removed, ranges.added, count: count, whole: cellChange)
        let fill: Color = if let cellChange, style != .tracked { highlight(cellChange) }
            else { row == 0 ? Color.primary.opacity(0.05) : .clear }
        let alignment: (frame: Alignment, text: TextAlignment) = switch table.alignments[column] {
        case .left: (.topLeading, .leading)
        case .center: (.top, .center)
        case .right: (.topTrailing, .trailing)
        }
        return styled(text, changes: changes, size: size, weight: row == 0 ? .semibold : .regular,
                      range: MarkdownExcerpt.characters(count: count, focus: removed.cellFocus[place] ?? added.cellFocus[place],
                                                        limit: limit))
            .multilineTextAlignment(alignment.text)
            .textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment.frame)
            .background(fill)
    }

    // MARK: - Styled text

    private typealias ChangedRange = (range: Range<Int>, change: Change)

    /// The ranges to mark, in order. With tracked changes, text only one side has is marked whole; the
    /// other styles mark that around the block or cell instead.
    private func changes(_ removed: [Range<Int>], _ added: [Range<Int>], count: Int,
                         whole: Change? = nil) -> [ChangedRange] {
        if style == .tracked, let whole = whole ?? self.whole { return [(0..<count, whole)] }
        return (removed.map { ($0, Change.removed) } + added.map { ($0, .added) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func mark(_ piece: inout AttributedString, _ change: Change, inCode: Bool) {
        guard style == .tracked else {
            piece.backgroundColor = highlight(change)
            return
        }
        // Code keeps its colors, so its changed text is tinted there too.
        if inCode { piece.backgroundColor = highlight(change) } else {
            piece.foregroundColor = change == .removed ? Theme.removed : Theme.added
        }
        switch change {
        case .removed: piece.strikethroughStyle = .single
        case .added: if !inCode { piece.underlineStyle = .single }
        }
    }

    private func styled(_ text: MarkdownText, changes: [ChangedRange], size: CGFloat, weight: Font.Weight = .regular,
                        range: Range<Int>) -> Text {
        var parts: [Text] = []
        var result = AttributedString()
        var offset = 0
        var symbols = 0
        let misleading = Set(text.links.lazy.filter(\.isMisleading).map(\.address))
        for span in text.spans {
            let characters = Array(span.text)
            defer { offset += characters.count }
            let shown = range.clamped(to: offset..<(offset + characters.count))
            guard !shown.isEmpty else { continue }
            var attributes = AttributeContainer()
            let isCode = span.style.contains(.code), isHTML = span.style.contains(.html)
            var font = isCode || isHTML ? Theme.codeFont(size: size * 0.9)
                : .system(size: size, weight: span.style.contains(.bold) ? .bold : weight)
            if span.style.contains(.italic) { font = font.italic() }
            attributes.font = font
            if span.style.contains(.strikethrough) { attributes.strikethroughStyle = .single }
            if isCode { attributes.backgroundColor = Color.primary.opacity(0.08) }
            if isHTML { attributes.foregroundColor = .secondary }
            if let link = span.link {
                attributes.foregroundColor = Theme.brand
                attributes.underlineStyle = .single
                attributes.link = misleading.contains(link) ? nil : MarkdownLink.openable(link)
            }
            if span.image != nil {
                attributes.foregroundColor = .secondary
                if shown.lowerBound == offset, symbols < Self.maximumSymbols {
                    symbols += 1
                    parts.append(Text(result))
                    parts.append(Text(Image(systemName: "photo")).font(font).foregroundStyle(.secondary))
                    result = AttributedString("\u{00A0}", attributes: attributes)
                }
            }
            append(characters, from: offset, shown, changes, attributes, inCode: false, to: &result)
        }
        parts.append(Text(result))
        return Self.joined(parts[...])
    }

    /// Pictures marked with a symbol in one block. Each is a view of its own, unlike text.
    private static let maximumSymbols = 200

    /// Joined in halves, so a paragraph of a thousand images doesn't nest a thousand deep.
    private static func joined(_ parts: ArraySlice<Text>) -> Text {
        guard parts.count > 1 else { return parts.first ?? Text(verbatim: "") }
        let middle = parts.startIndex + parts.count / 2
        return Text("\(joined(parts[..<middle]))\(joined(parts[middle...]))")
    }

    /// Appends the `shown` characters, with those in `changes` marked.
    private func append(_ characters: [Character], from offset: Int, _ shown: Range<Int>, _ changes: [ChangedRange],
                        _ attributes: AttributeContainer, inCode: Bool, to result: inout AttributedString) {
        var position = shown.lowerBound
        func add(to end: Int, _ change: Change?) {
            guard end > position else { return }
            var piece = AttributedString(String(characters[(position - offset)..<(end - offset)]), attributes: attributes)
            if let change { mark(&piece, change, inCode: inCode) }
            result.append(piece)
            position = end
        }
        // The changes are in order and apart, and there can be thousands: skip to the first that shows.
        var low = 0, high = changes.count
        while low < high {
            let middle = (low + high) / 2
            if changes[middle].range.upperBound > position { high = middle } else { low = middle + 1 }
        }
        for (range, change) in changes[low...] {
            guard range.lowerBound < shown.upperBound else { break }
            add(to: min(max(range.lowerBound, position), shown.upperBound), nil)
            add(to: min(range.upperBound, shown.upperBound), change)
        }
        add(to: shown.upperBound, nil)
    }

    private func styledCode(_ text: String, range: Range<Int>) -> AttributedString {
        let characters = Array(text)
        // An added block of code is marked by its bar alone.
        let changes = whole == .added ? [] : changes(removed.text, added.text, count: characters.count)
        let palette = Theme.syntax
        var plain = AttributeContainer()
        plain.font = Theme.codeFont(size: size * 0.9)
        guard Theme.syntaxHighlighting, !tokens.isEmpty else {
            var result = AttributedString()
            append(characters, from: 0, range, changes, plain, inCode: true, to: &result)
            return result
        }
        var result = AttributedString()
        var position = range.lowerBound
        func add(to end: Int, _ attributes: AttributeContainer) {
            let shown = position..<min(max(end, position), range.upperBound)
            guard !shown.isEmpty else { return }
            append(characters, from: 0, shown, changes, attributes, inCode: true, to: &result)
            position = shown.upperBound
        }
        for (lineStart, line) in zip(MarkdownDiff.lineStarts(text), tokens) {
            if lineStart > range.upperBound { break }
            for token in line {
                add(to: lineStart + token.range.lowerBound, plain)
                var colored = plain
                colored.foregroundColor = palette.color(for: token.kind)
                add(to: lineStart + token.range.upperBound, colored)
            }
        }
        add(to: range.upperBound, plain)
        return result
    }
}

/// Where a block's links go, since the text of a link needn't say.
private struct LinkTooltip: ViewModifier {
    let links: [MarkdownLink]

    func body(content: Content) -> some View {
        if links.isEmpty { content } else { content.help(MarkdownLink.summary(links)) }
    }
}
