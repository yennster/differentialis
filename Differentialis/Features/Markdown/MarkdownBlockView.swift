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
    let layout: MarkdownPreviewLayout
    let tokens: [[SyntaxToken]]
    /// By `MarkdownPicture.id`.
    let pictures: [String: MarkdownPictureFile]

    @Environment(\.colorScheme) private var colorScheme
    /// The formulas in its text that are drawn so far.
    @State private var formulas: [MarkdownFormula: MarkdownDrawn] = [:]

    enum Change { case removed, added }

    /// A row's blocks never change; an edit makes new rows. Theme settings are read in `body`.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.version == rhs.version && lhs.style == rhs.style
            && lhs.layout == rhs.layout
    }

    private var size: CGFloat { Theme.codeFontSize + 2 }

    private func highlight(_ change: Change) -> Color {
        change == .removed ? Theme.removedHighlight : Theme.addedHighlight
    }

    var body: some View {
        let links = block.links
        margined
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LinkTooltip(links: links))
            .task(id: FormulaStyle(isDark: colorScheme == .dark, size: textSize * Self.formulaScale)) { await drawFormulas() }
            .onDisappear { formulas = formulas.mapValues(\.emptied) }
    }

    // MARK: - Formulas and diagrams

    private struct FormulaStyle: Hashable {
        var isDark: Bool
        var size: Double
    }

    /// Formulas' letters are small for their size.
    private static let formulaScale = 1.15
    /// Formulas drawn in one block's text: each is a view of its own, unlike text. And the memory they may take.
    private static let maximumFormulas = 200
    private static let maximumFormulaBytes = 16 << 20

    /// The size of the block's own text.
    private var textSize: Double {
        guard case .heading(let level, _) = block.content else { return size }
        return size * [1.9, 1.45, 1.2, 1.05, 1, 1][min(max(level, 1), 6) - 1]
    }

    private func drawFormulas() async {
        let wanted = block.formulas.prefix(Self.maximumFormulas)
        guard !wanted.isEmpty else { return }
        var drawn: [MarkdownFormula: MarkdownDrawn] = [:]
        var bytes = 0
        var shown = ContinuousClock.now
        for formula in wanted {
            let drawing = MarkdownDrawing(kind: .math, source: formula.source, isInline: true, isDisplay: formula.isDisplay)
            let result = await MarkdownDrawings.shared.draw(.init(drawing: drawing, isDark: colorScheme == .dark,
                                                                  fontSize: textSize * Self.formulaScale))
            guard !Task.isCancelled else { return }
            bytes += result?.bytes ?? 0
            guard bytes <= Self.maximumFormulaBytes else { break }
            drawn[formula] = result
            // Each update lays the text out again.
            if ContinuousClock.now - shown > .milliseconds(200) {
                // Those still to come keep their room.
                formulas.merge(drawn) { $1 }
                shown = .now
            }
        }
        formulas = drawn
    }

    /// A formula as part of a line of text, tinted if it changed.
    private func formulaText(_ drawn: MarkdownDrawn, _ source: String, _ change: Change?) -> Text {
        let fill = change.map { NSColor(highlight($0)) }
        let image = NSImage(size: drawn.size, flipped: false) { rect in
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            }
            if let image = drawn.image { NSGraphicsContext.current?.cgContext.draw(image, in: rect) }
            return true
        }
        return Text(Image(nsImage: image)).baselineOffset(drawn.baseline - drawn.size.height)
            .accessibilityLabel(Text(verbatim: source))
    }

    /// Set for a drawing that changed. It is marked whole.
    private var drawingChange: Change? {
        if let whole { return whole }
        if version == .old { return removed.focus != nil || removed.language ? .removed : nil }
        return added.focus != nil || added.language ? .added : nil
    }

    @ViewBuilder
    private func drawingView(_ drawing: MarkdownDrawing, @ViewBuilder source: () -> some View) -> some View {
        MarkdownDrawingView(drawing: drawing, fontSize: size * Self.formulaScale * 1.1,
                            border: drawingChange.map { $0 == .removed ? Theme.removed : Theme.added }, source: source)
    }

    // MARK: - Titles and icons

    /// What a block that isn't plain text is, for its card's title or its icon.
    private struct Kind {
        var title: String
        var symbol: String
        var detail: String?
        var color: Color?
    }

    private var alert: (kind: MarkdownAlert, isStart: Bool)? {
        for case .alert(let kind, let isStart) in block.containers.reversed() { return (kind, isStart) }
        return nil
    }

    private func color(_ alert: MarkdownAlert) -> Color {
        let isDark = colorScheme == .dark
        return switch alert {
        case .note: isDark ? Color(red: 0.43, green: 0.66, blue: 1) : Color(red: 0.05, green: 0.37, blue: 0.80)
        case .tip: isDark ? Color(red: 0.31, green: 0.83, blue: 0.53) : Color(red: 0.07, green: 0.44, blue: 0.21)
        case .important: isDark ? Color(red: 0.75, green: 0.60, blue: 1) : Color(red: 0.45, green: 0.24, blue: 0.76)
        case .warning: isDark ? Color(red: 0.94, green: 0.69, blue: 0.29) : Color(red: 0.54, green: 0.34, blue: 0)
        case .caution: isDark ? Color(red: 1, green: 0.55, blue: 0.53) : Color(red: 0.75, green: 0.11, blue: 0.15)
        }
    }

    private var kind: Kind? {
        switch block.content {
        case .code(let language, _):
            if let drawing = block.content.drawing {
                return drawing.kind == .math ? Kind(title: "Formula", symbol: "function")
                    : Kind(title: "Diagram", symbol: "point.3.connected.trianglepath.dotted")
            }
            var detail: String?
            for case .cell(let count?) in block.containers { detail = String(count) }
            return Kind(title: language ?? "Code", symbol: "chevron.left.forwardslash.chevron.right", detail: detail)
        case .component(let component):
            return Kind(title: component.name.isEmpty ? "Fragment" : component.name, symbol: "shippingbox")
        case .output: return Kind(title: "Output", symbol: "arrow.turn.down.right")
        case .heading, .paragraph, .html, .rule, .table: return nil
        }
    }

    /// Code sits lower than text, inside its background.
    private var isInset: Bool {
        if case .code = block.content { return block.content.drawing == nil }
        return false
    }

    @ViewBuilder
    private var margined: some View {
        if layout == .icons {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if let kind {
                        Image(systemName: kind.symbol).foregroundStyle(.secondary)
                    } else if let alert, alert.isStart {
                        Image(systemName: alert.kind.symbol).foregroundStyle(color(alert.kind))
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
                .font(.system(size: size * 0.85))
                .frame(width: size * 1.35)
                .padding(.top, topPadding + size * 0.15 + (isInset ? 9 : 0))
                .accessibilityHidden(true)
                contained
            }
        } else {
            contained
        }
    }

    /// The content with a title above it.
    private func card(_ kind: Kind, @ViewBuilder _ content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: kind.symbol).accessibilityHidden(true)
                Text(verbatim: kind.title).lineLimit(1)
                    .background(titleFill, in: RoundedRectangle(cornerRadius: 3))
                Spacer(minLength: 0)
                if let detail = kind.detail { Text(verbatim: detail).monospacedDigit() }
            }
            .font(.system(size: size * 0.8, weight: .semibold))
            .foregroundStyle(kind.color ?? Color.secondary)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Color.primary.opacity(0.06))
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.well.opacity(0.5))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 1) }
    }

    private var titleFill: Color {
        guard case .code = block.content else { return .clear }
        return removed.language ? highlight(.removed) : added.language ? highlight(.added) : .clear
    }

    private func alertLabel(_ alert: MarkdownAlert) -> some View {
        Label(alert.label, systemImage: alert.symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color(alert))
            .background(markerFill, in: RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder
    private func alertBox(_ alert: MarkdownAlert, isStart: Bool, _ view: AnyView) -> some View {
        switch layout {
        case .page:
            VStack(alignment: .leading, spacing: 0) {
                if isStart { alertLabel(alert).padding(.top, 4) }
                view
            }
            .padding(.leading, 15)
            .overlay(alignment: .leading) { Rectangle().fill(color(alert)).frame(width: 4) }
        case .cards:
            // The alert's other blocks are rows of their own, so its card has no bottom edge.
            VStack(alignment: .leading, spacing: 0) {
                if isStart {
                    alertLabel(alert)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(color(alert).opacity(0.14))
                }
                view.padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color(alert).opacity(0.07))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: isStart ? 9 : 0, topTrailingRadius: isStart ? 9 : 0))
        case .icons: view
        }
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
            case .alert(let alert, let isStart):
                view = AnyView(alertBox(alert, isStart: isStart, view))
            case .component:
                view = AnyView(view
                    .padding(.leading, 15)
                    .overlay(alignment: .leading) {
                        DashedLine().stroke(Theme.brand.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .frame(width: 1.5)
                    })
            case .note(let number, let isStart):
                view = AnyView(HStack(alignment: .top, spacing: 7) {
                    Text(verbatim: isStart ? "\(number)" : "")
                        .font(.system(size: size * 0.8, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                        .frame(minWidth: size, alignment: .trailing)
                        .padding(.top, topPadding)
                        .accessibilityLabel(isStart ? "Footnote \(number)" : "")
                    view.foregroundStyle(.secondary)
                })
            case .cell(let count):
                guard layout == .page else { break }
                view = AnyView(HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: count.map(String.init) ?? "")
                        .font(Theme.codeFont(size: size * 0.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(minWidth: size * 1.4, alignment: .trailing)
                        .padding(.top, topPadding + 11)
                        .accessibilityHidden(count == nil)
                    view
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
        case .heading(_, let text):
            paragraph(text, size: textSize, weight: .bold)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            if layout == .icons, case .alert(let alert, isStart: true)? = block.containers.last {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(alert.label + ".")
                        .font(.system(size: size, weight: .bold))
                        .foregroundStyle(color(alert))
                        .background(markerFill, in: RoundedRectangle(cornerRadius: 3))
                        .fixedSize()
                    paragraph(text, size: size)
                }
            } else if text.count > 0 {
                paragraph(text, size: size)
            }
        case .code(let language, let text):
            if let drawing = block.content.drawing {
                if layout == .cards, let kind {
                    card(kind) { drawingView(drawing) { codeText(text) }.padding(.horizontal, 12).padding(.vertical, 4) }
                } else {
                    drawingView(drawing) { code(text, language: language) }
                }
            } else if layout == .cards, let kind {
                card(kind) { codeText(text) }
            } else {
                code(text, language: language)
            }
        case .component(let component):
            componentView(component)
        case .output(let output):
            let plain = output.plain
            if layout == .cards, let kind { card(kind) { codeText(plain) } } else { codeText(plain, vertical: 2) }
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

    @ViewBuilder
    private func paragraph(_ text: MarkdownText, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        let count = text.count
        let changes = changes(removed.text, added.text, count: count)
        let shown = shownPictures(text, changes)
        // A picture on its own needs no description. A link does, to be followed.
        let isPicture = !shown.isEmpty && shown.count < Self.maximumPictures && text.spans.allSatisfy {
            $0.link == nil && ($0.picture.map { pictures[$0] != nil } ?? $0.text.allSatisfy(\.isWhitespace))
        }
        VStack(alignment: .leading, spacing: 8) {
            if !isPicture {
                excerpted(count: count) { range in
                    styled(text, changes: changes, size: size, weight: weight, range: range)
                        .lineSpacing(size * 0.18)
                }
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, picture in
                MarkdownPictureView(id: picture.id, file: picture.file, label: picture.label,
                                    border: picture.change.map { $0 == .removed ? Theme.removed : Theme.added })
            }
        }
    }

    private struct ShownPicture {
        var id: String
        var file: MarkdownPictureFile
        var label: String
        var change: Change?
    }

    /// The most pictures under one block. The others keep their descriptions.
    private static let maximumPictures = 20

    private func shownPictures(_ text: MarkdownText, _ changes: [ChangedRange]) -> [ShownPicture] {
        guard !pictures.isEmpty else { return [] }
        var shown: [ShownPicture] = []
        var offset = 0
        var previous: MarkdownSpan?
        for span in text.spans {
            let range = offset..<(offset + span.text.count)
            offset = range.upperBound
            defer { previous = span }
            guard let id = span.picture, let file = pictures[id] else { continue }
            // A description with words in bold is several spans of one picture.
            if let previous, previous.image == span.image, previous.picture == id {
                shown[shown.count - 1].label += span.text
                continue
            }
            guard shown.count < Self.maximumPictures else { break }
            shown.append(ShownPicture(id: id, file: file, label: span.text,
                                      change: whole ?? changes.first { $0.range.overlaps(range) }?.change))
        }
        return shown
    }

    private func code(_ text: String, language: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if removed.language || added.language {
                Text(verbatim: language ?? "No language")
                    .font(Theme.codeFont(size: size * 0.8))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(highlight(removed.language ? .removed : .added), in: RoundedRectangle(cornerRadius: 3))
            }
            codeText(text).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func codeText(_ text: String, vertical: CGFloat = 10) -> some View {
        excerpted(count: text.count) { range in
            Text(styledCode(text, range: range))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13).padding(.vertical, vertical)
        }
    }

    // MARK: - Components

    @ViewBuilder
    private func componentView(_ component: MarkdownComponent) -> some View {
        switch layout {
        case .page:
            componentText(component)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(Theme.brand.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
        case .cards:
            if let kind {
                card(kind) {
                    if !component.properties.isEmpty { componentText(component).padding(.horizontal, 12).padding(.vertical, 9) }
                }
            }
        case .icons: componentText(component)
        }
    }

    /// The component as a line of text, with its tag's brackets in the icons layout.
    private func componentText(_ component: MarkdownComponent) -> some View {
        let isSource = layout == .icons
        let pieces = component.pieces
        let changes = changes(removed.text, added.text, count: component.plain.count)
        let excerpt = component.excerpt(changes.map(\.range))
        let isCut = excerpt.count < pieces.count || excerpt.contains { $0.range.count < pieces[$0.piece].text.count }
        var result = AttributedString()
        var plain = AttributeContainer()
        plain.font = Theme.codeFont(size: size * 0.9)
        plain.foregroundColor = .secondary
        var name = plain, value = plain
        name.foregroundColor = Theme.brand
        if !isSource { name.font = .system(size: size, weight: .bold) }
        value.foregroundColor = .primary
        if isSource { result.append(AttributedString("<", attributes: plain)) }
        for (index, range) in excerpt {
            let piece = pieces[index]
            if piece.part == .name {
                // A card has the name as its title.
                if layout == .cards || isSource && component.name.isEmpty { continue }
            }
            if !result.characters.isEmpty, piece.part != .name {
                let hasEquals = isSource && piece.part == .value && pieces[index - 1].part == .property
                result.append(AttributedString(hasEquals ? "=" : piece.part == .value ? " " : "  ", attributes: plain))
            }
            if range.lowerBound > 0 { result.append(AttributedString("…", attributes: plain)) }
            append(Array(piece.text), from: piece.start, (range.lowerBound + piece.start)..<(range.upperBound + piece.start), changes,
                   piece.part == .name ? name : piece.part == .property ? plain : value, inCode: false, to: &result)
            if range.upperBound < piece.text.count { result.append(AttributedString("…", attributes: plain)) }
        }
        if isSource { result.append(AttributedString(">", attributes: plain)) }
        return VStack(alignment: .leading, spacing: 6) {
            Text(result)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if isCut { excerptNote("Part of a large component. The text diff has the rest.") }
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
        let withFormulas = rows.reduce(0) { $0 + table.rows[$1].prefix(columns).count { $0.spans.contains { $0.formula != nil } } }
        let maximumFormulas = 2 * Self.maximumFormulas / max(1, withFormulas)
        // Read here: cells that read it themselves aren't all redrawn when it changes.
        let formulas = formulas
        return VStack(alignment: .leading, spacing: 6) {
            MarkdownTableLayout(columns: max(1, columns), minimum: minimumWidths(table, rows, columns)) {
                ForEach(rows, id: \.self) { row in
                    ForEach(0..<columns, id: \.self) { column in
                        cell(table, row, column, limit: limit, formulas: formulas, maximumFormulas: maximumFormulas)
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

    private func cell(_ table: MarkdownTable, _ row: Int, _ column: Int, limit: Int,
                      formulas: [MarkdownFormula: MarkdownDrawn], maximumFormulas: Int) -> some View {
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
                                                        limit: limit),
                      formulas: formulas,
                      // All of a cell's or none.
                      maximumFormulas: text.spans.count { $0.formula != nil } <= maximumFormulas ? maximumFormulas : 0)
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
                        range: Range<Int>, formulas: [MarkdownFormula: MarkdownDrawn]? = nil,
                        maximumFormulas: Int = Self.maximumFormulas) -> Text {
        let formulas = formulas ?? self.formulas
        var parts: [Text] = []
        var result = AttributedString()
        var offset = 0
        var symbols = 0, drawnCount = 0
        let misleading = Set(text.links.lazy.filter(\.isMisleading).map(\.address))
        for span in text.spans {
            let characters = Array(span.text)
            defer { offset += characters.count }
            let shown = range.clamped(to: offset..<(offset + characters.count))
            guard !shown.isEmpty else { continue }
            // A link's text has to stay text to be clicked.
            if let formula = span.formula, span.link == nil, shown.count == characters.count, drawnCount < maximumFormulas,
               let drawn = formulas[formula] {
                drawnCount += 1
                parts.append(Text(result))
                result = AttributedString()
                parts.append(formulaText(drawn, formula.source, changes.first { $0.range.overlaps(shown) }?.change))
                continue
            }
            var attributes = AttributeContainer()
            let isCode = span.style.contains(.code) || span.formula != nil, isHTML = span.style.contains(.html)
            var font = isCode || isHTML ? Theme.codeFont(size: size * 0.9)
                : .system(size: size, weight: span.style.contains(.bold) ? .bold : weight)
            if span.style.contains(.italic) { font = font.italic() }
            attributes.font = font
            if span.style.contains(.strikethrough) { attributes.strikethroughStyle = .single }
            if isCode { attributes.backgroundColor = Color.primary.opacity(0.08) }
            if isHTML { attributes.foregroundColor = .secondary }
            if span.note != nil {
                attributes.font = .system(size: size * 0.72, weight: .semibold)
                attributes.baselineOffset = size * 0.35
                attributes.foregroundColor = Theme.brand
            }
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

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}

/// Where a block's links go, since the text of a link needn't say.
private struct LinkTooltip: ViewModifier {
    let links: [MarkdownLink]

    func body(content: Content) -> some View {
        if links.isEmpty { content } else { content.help(MarkdownLink.summary(links)) }
    }
}
