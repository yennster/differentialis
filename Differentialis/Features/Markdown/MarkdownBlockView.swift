import SwiftUI

/// Links the preview opens. A document can come from anyone, so a link that runs a script, opens a
/// local file, or starts another app stays plain text.
enum MarkdownLink {
    static func openable(_ link: String?) -> URL? {
        guard let link, let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }
}

/// One rendered block of one side.
struct MarkdownBlockView: View, Equatable {
    let id: UUID
    let block: MarkdownBlock
    let marks: MarkdownMarks
    /// Changes are drawn as removed ones (A's side), else as added ones.
    let isRemoved: Bool
    let tokens: [[SyntaxToken]]

    /// A row's blocks never change; an edit makes new rows. Theme settings are read in `body`.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.isRemoved == rhs.isRemoved
    }

    private var size: CGFloat { Theme.codeFontSize + 2 }
    private var highlight: Color { isRemoved ? Theme.removedHighlight : Theme.addedHighlight }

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
                .background(marks.checkbox ? highlight : .clear, in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel(isChecked ? "Done" : "Not done")
        } else {
            Text(verbatim: item.number.map { "\($0)." } ?? (depth.isMultiple(of: 2) ? "•" : "◦"))
                .font(.system(size: size))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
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
        case .code(_, let text):
            code(text)
        case .html(let text):
            excerpted(count: text.count) { range in
                Text(styled(MarkdownText([MarkdownSpan(text: text, style: .html)]), marks: marks.text, size: size, range: range))
            }
        case .rule:
            Rectangle().fill(.secondary.opacity(0.35)).frame(height: 2).padding(.vertical, 8)
                .accessibilityHidden(true)
        case .table(let table):
            tableView(table)
        }
    }

    private func paragraph(_ text: MarkdownText, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        excerpted(count: text.plain.count) { range in
            Text(styled(text, marks: marks.text, size: size, weight: weight, range: range))
                .lineSpacing(size * 0.18)
        }
    }

    private func code(_ text: String) -> some View {
        excerpted(count: text.count) { range in
            Text(styledCode(text, range: range))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// Text for the part of a block that is drawn, saying so when that isn't all of it.
    private func excerpted(count: Int, @ViewBuilder _ text: (Range<Int>) -> some View) -> some View {
        let range = MarkdownExcerpt.characters(count: count, marks: marks.text)
        return VStack(alignment: .leading, spacing: 6) {
            text(range)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if range.count < count { excerptNote("Part of a long block. View as Text for the rest.") }
        }
    }

    private func excerptNote(_ text: String) -> some View {
        Label(text, systemImage: "ellipsis")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
    }

    // MARK: - Tables

    private func tableView(_ table: MarkdownTable) -> some View {
        let rows = MarkdownExcerpt.rows(table, marks: marks)
        let columns = min(table.alignments.count, MarkdownExcerpt.maximumColumns)
        let line = Color.primary.opacity(0.13)
        return VStack(alignment: .leading, spacing: 6) {
            MarkdownTableLayout(columns: max(1, columns)) {
                ForEach(rows, id: \.self) { row in
                    ForEach(0..<columns, id: \.self) { column in
                        cell(table, row, column)
                            .overlay { Rectangle().strokeBorder(line, lineWidth: 0.5) }
                    }
                }
            }
            .overlay { Rectangle().strokeBorder(line, lineWidth: 0.5) }
            if rows.count < table.rows.count || columns < table.alignments.count {
                excerptNote("\(rows.count - 1) of \(table.rows.count - 1) rows. View as Text for the rest.")
            }
        }
        .padding(.vertical, 3)
    }

    private func cell(_ table: MarkdownTable, _ row: Int, _ column: Int) -> some View {
        let text = column < table.rows[row].count ? table.rows[row][column] : MarkdownText()
        let place = MarkdownMarks.Cell(row: row, column: column)
        let isWhole = marks.rows.contains(row) || marks.wholeCells.contains(place)
        let alignment: (frame: Alignment, text: TextAlignment) = switch table.alignments[column] {
        case .left: (.topLeading, .leading)
        case .center: (.top, .center)
        case .right: (.topTrailing, .trailing)
        }
        let count = text.plain.count
        return Text(styled(text, marks: marks.cells[place] ?? [], size: size, weight: row == 0 ? .semibold : .regular,
                           range: MarkdownExcerpt.characters(count: count, marks: marks.cells[place] ?? [])))
            .multilineTextAlignment(alignment.text)
            .textSelection(.enabled)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment.frame)
            .background(isWhole ? highlight : row == 0 ? Color.primary.opacity(0.05) : .clear)
    }

    // MARK: - Styled text

    private func styled(_ text: MarkdownText, marks: [Range<Int>], size: CGFloat, weight: Font.Weight = .regular,
                        range: Range<Int>) -> AttributedString {
        var result = AttributedString()
        var offset = 0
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
            if span.link != nil {
                attributes.foregroundColor = Theme.brand
                attributes.underlineStyle = .single
                attributes.link = MarkdownLink.openable(span.link)
            }
            if span.image != nil {
                attributes.foregroundColor = .secondary
                if shown.lowerBound == offset {
                    result.append(AttributedString("\u{25A8}\u{00A0}", attributes: attributes))
                }
            }
            append(characters, from: offset, shown, marks, attributes, to: &result)
        }
        return result
    }

    /// Appends the `shown` characters, with those in `marks` highlighted.
    private func append(_ characters: [Character], from offset: Int, _ shown: Range<Int>, _ marks: [Range<Int>],
                        _ attributes: AttributeContainer, to result: inout AttributedString) {
        var position = shown.lowerBound
        func add(to end: Int, marked: Bool) {
            guard end > position else { return }
            var piece = AttributedString(String(characters[(position - offset)..<(end - offset)]), attributes: attributes)
            if marked { piece.backgroundColor = highlight }
            result.append(piece)
            position = end
        }
        for mark in marks where mark.upperBound > position && mark.lowerBound < shown.upperBound {
            add(to: min(max(mark.lowerBound, position), shown.upperBound), marked: false)
            add(to: min(mark.upperBound, shown.upperBound), marked: true)
        }
        add(to: shown.upperBound, marked: false)
    }

    private func styledCode(_ text: String, range: Range<Int>) -> AttributedString {
        let characters = Array(text)
        let palette = Theme.syntax
        var plain = AttributeContainer()
        plain.font = Theme.codeFont(size: size * 0.9)
        guard Theme.syntaxHighlighting, !tokens.isEmpty else {
            var result = AttributedString()
            append(characters, from: 0, range, marks.text, plain, to: &result)
            return result
        }
        var result = AttributedString()
        var lineStart = 0, position = range.lowerBound
        func add(to end: Int, _ attributes: AttributeContainer) {
            let shown = position..<min(max(end, position), range.upperBound)
            guard !shown.isEmpty else { return }
            append(characters, from: 0, shown, marks.text, attributes, to: &result)
            position = shown.upperBound
        }
        for (line, content) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if line < tokens.count {
                for token in tokens[line] {
                    add(to: lineStart + token.range.lowerBound, plain)
                    var colored = plain
                    colored.foregroundColor = palette.color(for: token.kind)
                    add(to: lineStart + token.range.upperBound, colored)
                }
            }
            lineStart += content.count + 1
            if lineStart > range.upperBound { break }
        }
        add(to: range.upperBound, plain)
        return result
    }
}

/// Where a block's links go, since the text of a link needn't say.
private struct LinkTooltip: ViewModifier {
    let links: [String]

    func body(content: Content) -> some View {
        if links.isEmpty { content } else { content.help(links.prefix(6).joined(separator: "\n")) }
    }
}
