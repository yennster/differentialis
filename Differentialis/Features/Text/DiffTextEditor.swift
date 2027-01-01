import SwiftUI
import AppKit

/// Font and colors for a diff editor, resolved from the active theme in a SwiftUI body (so a
/// theme or font-size change re-renders the editors).
struct DiffEditorStyle: Equatable {
    var font: NSFont
    var gutterFont: NSFont
    var fills: [DiffRow.Kind: NSColor]
    var accents: [DiffRow.Kind: NSColor]
    /// Changed characters inside a modified line.
    var highlight: NSColor
    /// Marks where the other side has lines this side lacks.
    var insertionMarker: NSColor
    var current: NSColor
    var currentMarker: NSColor
    /// Spaces per tab stop (Settings ▸ Text ▸ Tab width).
    var tabWidth: Int
    /// Draw spaces, tabs, and line endings as dim marks (View ▸ Show Invisibles).
    var showInvisibles: Bool
    /// Break long lines at the pane's width; off, scroll sideways (View ▸ Wrap Lines).
    var wrapsLines: Bool = true
    var invisibleMark: NSColor
    var trailingWhitespaceMark: NSColor

    @MainActor
    static func current(for side: PastedTextSide) -> DiffEditorStyle {
        let size = Theme.codeFontSize
        return DiffEditorStyle(
            font: codeFont(size),
            gutterFont: codeFont(max(8, size - 1.5)),
            fills: [.inserted: NSColor(Theme.addedFill), .deleted: NSColor(Theme.removedFill),
                    .modified: NSColor(Theme.modifiedFill)],
            accents: [.inserted: NSColor(Theme.added), .deleted: NSColor(Theme.removed),
                      .modified: NSColor(Theme.modified)],
            highlight: NSColor(side == .a ? Theme.removedHighlight : Theme.addedHighlight),
            insertionMarker: NSColor(side == .a ? Theme.added : Theme.removed),
            current: NSColor(Theme.brand.opacity(0.12)),
            currentMarker: NSColor(Theme.brand),
            tabWidth: Theme.tabWidth,
            showInvisibles: Theme.showInvisibles,
            wrapsLines: Theme.wrapLines,
            invisibleMark: NSColor(Theme.invisibleMark),
            trailingWhitespaceMark: NSColor(Theme.trailingWhitespaceMark))
    }

    /// The user's chosen code font family at `size`, or the system mono font.
    @MainActor
    static func codeFont(_ size: CGFloat) -> NSFont {
        ThemeManager.shared.codeFontName.flatMap {
            NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size)
        } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// What an editor colors its code with. Nil, for an editor, is plain text.
struct EditorCodeColors: Equatable {
    var language: SyntaxLanguage
    var palette: SyntaxPalette

    /// The theme's colors, unless the language is unknown or syntax highlighting is off.
    @MainActor
    static func current(for language: SyntaxLanguage?) -> EditorCodeColors? {
        guard let language, Theme.syntaxHighlighting else { return nil }
        return EditorCodeColors(language: language, palette: Theme.syntax)
    }
}

extension NSTextView {
    /// Breaks lines at the view's width, or (off) lays each line out at its full length with a
    /// horizontal scroller, as Wrap Lines says. Does nothing when the view is already set that way.
    func setWrapsLines(_ wraps: Bool) {
        guard let container = textContainer, let scrollView = enclosingScrollView,
              container.widthTracksTextView != wraps else { return }
        scrollView.hasHorizontalScroller = !wraps
        isHorizontallyResizable = !wraps
        container.widthTracksTextView = wraps
        if wraps {
            let width = scrollView.contentSize.width
            container.containerSize = NSSize(width: max(0, width - 2 * textContainerInset.width),
                                             height: CGFloat.greatestFiniteMagnitude)
            setFrameSize(NSSize(width: width, height: frame.height))
            // Back at the left edge: there's nothing to the side any more.
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollView.contentView.bounds.minY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                             height: CGFloat.greatestFiniteMagnitude)
        }
        sizeToFit()
    }

    /// Plain text with every automatic substitution, correction, and smart edit turned off, so
    /// what the user types is exactly what ends up in the text — no curly quotes, em dashes, or
    /// autocorrected identifiers, whatever the system text settings say.
    func configureForPlainCode() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
    }

    /// Puts tab stops every `tabWidth` spaces of `font` on the whole text and on what's typed
    /// next, instead of AppKit's default stops every 28 points.
    func applyTabWidth(_ tabWidth: Int, font: NSFont) {
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = spaceWidth * CGFloat(max(1, tabWidth))
        defaultParagraphStyle = style
        typingAttributes[.paragraphStyle] = style
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }
}

/// A plain-text, TextKit 1 text view that paints a two-way diff behind its text: tinted changed
/// lines, highlighted changed characters, and markers where the other side has extra lines.
final class DiffTextView: NSTextView {
    /// A view assembled by hand doesn't own its text storage, so keep it alive here.
    private var ownedTextStorage: NSTextStorage?

    /// Builds the view on TextKit 1, whose temporary attributes and line-fragment geometry the
    /// diff painting relies on.
    static func make() -> DiffTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        let view = DiffTextView(frame: .zero, textContainer: container)
        view.ownedTextStorage = storage
        storage.delegate = view
        layoutManager.delegate = view
        return view
    }

    var decorations = EditorDecorations() {
        didSet {
            guard decorations != oldValue else { return }
            applyCharacterHighlights()
            refreshDecorations()
        }
    }
    /// Index into `decorations.hunkRanges` of the current change. An index, not a range: with
    /// blank lines ignored, several insertion points can sit at the same offset, and only the
    /// current one should be marked.
    var currentHunk: Int? {
        didSet { if currentHunk != oldValue { refreshDecorations() } }
    }

    private var currentRange: NSRange? {
        guard let currentHunk, currentHunk < decorations.hunkRanges.count else { return nil }
        return decorations.hunkRanges[currentHunk]
    }
    var style: DiffEditorStyle? {
        didSet {
            guard let style, style != oldValue else { return }
            if style.font != oldValue?.font {
                font = style.font
                typingAttributes[.font] = style.font
            }
            invisibleMarks = nil
            if style.font != oldValue?.font || style.tabWidth != oldValue?.tabWidth {
                applyTabWidth(style.tabWidth, font: style.font)
            }
            setWrapsLines(style.wrapsLines)
            applyCharacterHighlights()
            lineNumberRuler?.updateThickness()
            refreshDecorations()
        }
    }

    /// Colors the code as it's typed. The colors are handed over as the text is drawn and never
    /// become part of it, so they don't touch layout, undo, or what's copied.
    var codeColors: EditorCodeColors? {
        didSet {
            guard codeColors != oldValue else { return }
            codeInks = codeColors.map { colors in
                Dictionary(uniqueKeysWithValues: SyntaxTokenKind.allCases.map {
                    ($0, [.foregroundColor: NSColor(colors.palette.color(for: $0))])
                })
            } ?? [:]
            if codeColors?.language != oldValue?.language {
                codeSyntax = codeColors.map { EditorSyntax(language: $0.language) }
                hasReadCode = false
                isCodeTooLarge = false
                updateCodeSyntax(EditedSpan(old: 0..<0, newLength: textStorage?.length ?? 0))
            }
            needsDisplay = true
        }
    }
    private var codeInks: [SyntaxTokenKind: [NSAttributedString.Key: NSColor]] = [:]
    private var codeSyntax: EditorSyntax?
    /// The whole text is being read off the main actor.
    private var isReadingCode = false
    /// What was edited since that started.
    private var editsWhileReading: EditedSpan?
    /// `codeSyntax` comes from such a read, not just from the start of the text.
    private var hasReadCode = false
    /// The text was found too large to color, and nothing has been removed from it since.
    private var isCodeTooLarge = false
    /// Text that edits since the last drawing recolored.
    private var recolored: NSRange?

    private func updateCodeSyntax(_ edit: EditedSpan) {
        guard codeColors != nil, let storage = textStorage else { return }
        guard storage.length <= SyntaxHighlighter.maxTextLength else {
            codeSyntax = nil
            return
        }
        if let lines = codeSyntax?.replace(edit, units: storage.utf16Units) {
            // What an earlier edit recolored may have moved down since.
            let earlier = recolored.map { NSRange(location: $0.location, length: $0.length + max(0, edit.delta)) }
            recolored = earlier.map { NSUnionRange($0, NSRange(lines)) } ?? NSRange(lines)
            // An edit off screen can recolor what's on it. This only makes `viewWillDraw` run.
            setNeedsDisplay(NSRect(origin: visibleRect.origin, size: NSSize(width: 1, height: 1)))
        }
        if codeSyntax?.isComplete != true { readAllCode() }
    }

    /// Only the lines an edit recolored are redrawn with it. Their places aren't known until the text is
    /// laid out again, which it isn't yet when the edit is reported.
    override func viewWillDraw() {
        if let rect = takeRecoloredRect() { setNeedsDisplay(rect) }
        super.viewWillDraw()
    }

    /// Where the lines recolored since the last call are, of those drawn: on screen, or ahead of scrolling.
    func takeRecoloredRect() -> NSRect? {
        guard let recolored else { return nil }
        self.recolored = nil
        let drawn = NSIntersectionRange(recolored, visibleCharacterRange(in: visibleRect.union(preparedContentRect)))
        let lines = drawn.length > 0 ? lineRects(for: drawn) : []
        guard let first = lines.first, let last = lines.last else { return nil }
        return first.union(last)
    }

    private func readAllCode() {
        guard !isReadingCode, !isCodeTooLarge, let language = codeColors?.language else { return }
        isReadingCode = true
        editsWhileReading = nil
        let text = string
        Task { [weak self] in
            var made = await offMain { EditorSyntax(text: text, language: language) }
            guard let self else { return }
            isReadingCode = false
            guard codeColors?.language == language else {
                if codeSyntax?.isComplete == false { readAllCode() }
                return
            }
            if let editsWhileReading, let storage = textStorage {
                made?.replace(editsWhileReading, units: storage.utf16Units)
            }
            isCodeTooLarge = made == nil && editsWhileReading == nil
            // Edits far apart can leave more to read. Until that's done, what's shown is the better one.
            if made?.isComplete != false || !hasReadCode {
                codeSyntax = made
                hasReadCode = made != nil
                needsDisplay = true
            }
            if made?.isComplete != true { readAllCode() }
        }
    }

    /// The line ending typed by Return and given to pasted or dropped text, so typing into a file
    /// keeps its line endings. Nil leaves AppKit's behavior (LF, pasted text as is).
    var typedLineEnding: String?

    override func insertNewline(_ sender: Any?) {
        guard let typedLineEnding, typedLineEnding != "\n" else { return super.insertNewline(sender) }
        insertText(typedLineEnding, replacementRange: selectedRange())
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        guard let typedLineEnding, typedLineEnding != "\n" else {
            return super.insertNewlineIgnoringFieldEditor(sender)
        }
        insertText(typedLineEnding, replacementRange: selectedRange())
    }

    /// Paste and drop: plain text takes `typedLineEnding` on every line it brings in.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let typedLineEnding, type == .string, let string = pboard.string(forType: .string) else {
            return super.readSelection(from: pboard, type: type)
        }
        let text = ThreeWayMerge.normalizingLineEndings(string, to: typedLineEnding, finalNewline: false)
        let range = selectedRange()
        // Its own undo step, named for what it is, rather than merged into the typing before it.
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: text), let storage = textStorage else { return false }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: typingAttributes))
        didChangeText()
        undoManager?.setActionName("Paste")
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        scrollRangeToVisible(selectedRange())
        breakUndoCoalescing()
        return true
    }

    /// Opens files dragged onto this view the way the rest of the window does (`RootView`), instead
    /// of AppKit pasting their paths in. Nil (Settings) keeps AppKit's behavior.
    var fileDrop: AppFileDrop?
    /// The drag over this view carries files that go to `fileDrop`.
    private var isFileDrag = false

    private func droppedFileURLs(_ sender: NSDraggingInfo) -> [URL]? {
        guard fileDrop != nil else { return nil }
        let urls = AppFileDrop.fileURLs(on: sender.draggingPasteboard)
        return urls.isEmpty ? nil : urls
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isFileDrag = droppedFileURLs(sender) != nil
        guard isFileDrag else { return super.draggingEntered(sender) }
        fileDrop?.setTargeted(true)
        return Self.fileDropOperation(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isFileDrag ? Self.fileDropOperation(sender) : super.draggingUpdated(sender)
    }

    /// Opening copies nothing anywhere, but `.copy` gives the familiar cursor when the source
    /// allows it; a move-only drag gets `.generic` rather than being refused.
    private static func fileDropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.copy) ? .copy : .generic
    }

    /// An editor torn down mid-drag (a refresh, a tab switch) gets no `draggingExited`, so it
    /// clears the window's highlight itself.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, isFileDrag {
            isFileDrag = false
            fileDrop?.setTargeted(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard isFileDrag else { return super.draggingExited(sender) }
        isFileDrag = false
        fileDrop?.setTargeted(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isFileDrag { return true }
        // An optional protocol method: AppKit's default (no implementation) means yes.
        guard NSTextView.instancesRespond(to: #selector(prepareForDragOperation(_:))) else { return true }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isFileDrag else { return super.performDragOperation(sender) }
        fileDrop?.setTargeted(false)
        guard let urls = droppedFileURLs(sender) else {
            isFileDrag = false
            return false
        }
        fileDrop?.open(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if isFileDrag {
            isFileDrag = false
            return
        }
        guard NSTextView.instancesRespond(to: #selector(concludeDragOperation(_:))) else { return }
        super.concludeDragOperation(sender)
    }

    fileprivate var cachedLineStarts: [Int]?

    /// UTF-16 offset of each line's first character, with `LineDiff.split` line semantics.
    var lineStarts: [Int] {
        if let cachedLineStarts { return cachedLineStarts }
        let starts = TwoWayMerge.lineSpans(in: string).map(\.start)
        cachedLineStarts = starts
        return starts
    }

    var lineNumberRuler: LineNumberRulerView? {
        enclosingScrollView?.verticalRulerView as? LineNumberRulerView
    }

    /// True while the scroll view resizes this view (window resize, divider drag, first layout).
    /// NSTextView normally scrolls its selection back into view then, which would knock the two
    /// panes out of alignment. Typing never goes through this path, so it still follows the caret.
    private var isFollowingSuperview = false

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        isFollowingSuperview = true
        defer { isFollowingSuperview = false }
        super.resize(withOldSuperviewSize: oldSize)
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        isFollowingSuperview ? false : super.scrollToVisible(rect)
    }

    /// Unwrapped, the view sizes itself to its longest line, which can be narrower than the pane;
    /// it's kept at least as wide, so line fills, change bars, and clicks reach the right edge.
    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if isHorizontallyResizable, let visible = enclosingScrollView?.contentSize.width {
            size.width = max(size.width, visible)
        }
        super.setFrameSize(size)
    }

    private func refreshDecorations() {
        needsDisplay = true
        lineNumberRuler?.needsDisplay = true
    }

    private func applyCharacterHighlights() {
        guard let layoutManager, let style else { return }
        let whole = NSRange(location: 0, length: textStorage?.length ?? 0)
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        for range in decorations.characterHighlights {
            let clamped = NSIntersectionRange(range, whole)
            guard clamped.length > 0 else { continue }
            layoutManager.addTemporaryAttribute(.backgroundColor, value: style.highlight,
                                                forCharacterRange: clamped)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if style?.showInvisibles == true { drawInvisibles(in: dirtyRect) }
    }

    /// The strings `drawInvisibles` draws, built once per style rather than per character.
    private struct InvisibleMarks {
        let space, tab, trailingSpace, trailingTab: NSAttributedString
        let badges: [LineEnding: NSAttributedString]
        let markAscent, badgeAscent: CGFloat

        init(style: DiffEditorStyle) {
            let font = style.font
            let badgeFont = NSFont.systemFont(ofSize: max(7, font.pointSize * 0.68), weight: .semibold)
            func mark(_ character: Character, _ color: NSColor) -> NSAttributedString {
                NSAttributedString(string: String(character), attributes: [.font: font, .foregroundColor: color])
            }
            space = mark(DisplayLine.spaceMark, style.invisibleMark)
            tab = mark(DisplayLine.tabMark, style.invisibleMark)
            trailingSpace = mark(DisplayLine.spaceMark, style.trailingWhitespaceMark)
            trailingTab = mark(DisplayLine.tabMark, style.trailingWhitespaceMark)
            var badges: [LineEnding: NSAttributedString] = [:]
            for ending in [LineEnding.lf, .crlf, .cr] {
                badges[ending] = NSAttributedString(string: ending.rawValue, attributes: [
                    .font: badgeFont, .foregroundColor: style.invisibleMark])
            }
            self.badges = badges
            markAscent = font.ascender
            badgeAscent = badgeFont.ascender
        }
    }

    private var invisibleMarks: InvisibleMarks?

    /// Dim marks over the text for spaces (·) and tabs (→), trailing whitespace in the removed
    /// color, and a badge after each line for its ending (LF, CRLF, CR). Drawn, not inserted, so
    /// the text and what's copied stay as they are.
    private func drawInvisibles(in rect: NSRect) {
        guard let layoutManager, let style, let storage = textStorage, storage.length > 0 else { return }
        let marks = invisibleMarks ?? InvisibleMarks(style: style)
        invisibleMarks = marks
        let text = storage.string as NSString
        let length = text.length
        let range = NSIntersectionRange(visibleCharacterRange(in: rect), NSRange(location: 0, length: length))
        guard range.length > 0 else { return }
        let origin = textContainerOrigin
        // The current line fragment, reused until a character falls outside it.
        var fragment = NSRect.zero
        var fragmentGlyphs = NSRange(location: 0, length: 0)
        // The whitespace run the current character belongs to, and whether it ends its line.
        var runEnd = 0
        var runIsTrailing = false
        for index in range.location..<NSMaxRange(range) {
            let unit = text.character(at: index)
            let string: NSAttributedString
            let ascent: CGFloat
            var offset: CGFloat = 0
            switch unit {
            case 0x20, 0x09:
                if index >= runEnd {
                    runEnd = index
                    while runEnd < length, text.character(at: runEnd) == 0x20 || text.character(at: runEnd) == 0x09 {
                        runEnd += 1
                    }
                    runIsTrailing = runEnd == length || text.character(at: runEnd) == 0x0A
                        || text.character(at: runEnd) == 0x0D
                }
                string = unit == 0x20 ? (runIsTrailing ? marks.trailingSpace : marks.space)
                                      : (runIsTrailing ? marks.trailingTab : marks.tab)
                ascent = marks.markAscent
            case 0x0D, 0x0A:
                // The LF of a CRLF was badged with its CR.
                if unit == 0x0A, index > 0, text.character(at: index - 1) == 0x0D { continue }
                let ending: LineEnding = unit == 0x0A ? .lf
                    : index + 1 < length && text.character(at: index + 1) == 0x0A ? .crlf : .cr
                guard let badge = marks.badges[ending] else { continue }
                string = badge
                ascent = marks.badgeAscent
                offset = 4
            default: continue
            }
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            if !NSLocationInRange(glyph, fragmentGlyphs) {
                fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragmentGlyphs)
            }
            let location = layoutManager.location(forGlyphAt: glyph)
            // The view is flipped: a string's draw point is its top-left, so lift it by the ascent
            // to sit on the line's baseline.
            string.draw(at: NSPoint(x: origin.x + fragment.minX + location.x + offset,
                                    y: origin.y + fragment.minY + location.y - ascent))
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let style else { return }
        let length = textStorage?.length ?? 0
        let visible = visibleCharacterRange(in: rect)
        for fill in decorations.lineFills(touching: visible) {
            guard let color = style.fills[fill.kind] else { continue }
            color.setFill()
            for lineRect in lineRects(for: fill.range) where lineRect.intersects(rect) {
                lineRect.fill(using: .sourceOver)
            }
        }
        if let currentRange, currentRange.length > 0 {
            style.current.setFill()
            // Only the lines on screen: a change can be most of the file. A range an edit has
            // left past the end of the text (until the next diff) goes to `lineRects` as it is.
            let onScreen = currentRange.location < length
                ? NSIntersectionRange(NSIntersectionRange(currentRange, NSRange(location: 0, length: length)), visible)
                : currentRange
            if onScreen.length > 0 {
                for lineRect in lineRects(for: onScreen) { lineRect.fill(using: .sourceOver) }
            }
        }
        func drawMarker(at location: Int, isCurrent: Bool) {
            (isCurrent ? style.currentMarker : style.insertionMarker).setFill()
            let y = insertionY(at: location)
            let thickness: CGFloat = isCurrent ? 3 : 2
            NSRect(x: 0, y: y - thickness / 2, width: bounds.width, height: thickness)
                .fill(using: .sourceOver)
        }
        // A marker straddles the top of its line, so look a little past `rect` for it. Markers at the
        // end of the text sit below the last line, where no characters are, so they're always drawn.
        let nearby = decorations.hunkIndices(touching: visibleCharacterRange(in: rect.insetBy(dx: 0, dy: -2)))
        let atEnd = decorations.hunkIndices(from: length)
        for index in [nearby, max(nearby.upperBound, atEnd.lowerBound)..<atEnd.upperBound].joined() {
            let range = decorations.hunkRanges[index]
            if range.length == 0, index != currentHunk { drawMarker(at: range.location, isCurrent: false) }
        }
        // Last, so another insertion point at the same offset can't paint over it.
        if let currentRange, currentRange.length == 0 {
            drawMarker(at: currentRange.location, isCurrent: true)
        }
    }

    /// Full-width rects (text view coordinates) of every line fragment in `range`.
    func lineRects(for range: NSRange) -> [NSRect] {
        guard let layoutManager, let textContainer else { return [] }
        let length = textStorage?.length ?? 0
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: length))
        var rects: [NSRect] = []
        if clamped.length > 0 {
            let glyphs = layoutManager.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                rects.append(rect)
            }
        } else if range.location >= length {
            layoutManager.ensureLayout(for: textContainer)
            let extra = layoutManager.extraLineFragmentRect
            if !extra.isEmpty { rects.append(extra) }
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            rects.append(layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
        }
        let origin = textContainerOrigin
        return rects.map { NSRect(x: 0, y: $0.minY + origin.y, width: bounds.width, height: $0.height) }
    }

    /// The y (text view coordinates) of the boundary just above the line starting at `location`.
    func insertionY(at location: Int) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let length = textStorage?.length ?? 0
        let origin = textContainerOrigin.y
        if location < length {
            let glyph = layoutManager.glyphIndexForCharacter(at: location)
            return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + origin
        }
        layoutManager.ensureLayout(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty { return extra.minY + origin }
        guard length > 0 else { return origin }
        let last = layoutManager.glyphIndexForCharacter(at: length - 1)
        return layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).maxY + origin
    }

    /// Characters laid out within `rect` (text view coordinates), plus the boundary after them.
    func visibleCharacterRange(in rect: NSRect) -> NSRange {
        guard let layoutManager, let textContainer else { return NSRange(location: 0, length: 0) }
        var containerRect = rect
        containerRect.origin.y -= textContainerOrigin.y
        // Every line in the band, however far it's scrolled sideways: with Wrap Lines off a short
        // line can lie wholly left of the visible rect, and still needs its number and fill.
        containerRect.origin.x = 0
        containerRect.size.width = textContainer.size.width
        let glyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Include the boundary so the insertion marker / extra line fragment at the very end draws.
        return NSRange(location: characters.location, length: characters.length + 1)
    }

    // MARK: Line geometry (scroll sync and reveal)

    /// The index of the line containing `location`.
    func lineIndex(containing location: Int) -> Int {
        let starts = lineStarts
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return max(0, low)
    }

    func lineIndex(atY y: CGFloat) -> Int {
        guard let layoutManager, let textContainer, (textStorage?.length ?? 0) > 0 else { return 0 }
        let point = NSPoint(x: 0, y: max(0, y - textContainerOrigin.y))
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        return lineIndex(containing: layoutManager.characterIndexForGlyph(at: glyph))
    }

    /// The full range of line `index`, terminator included.
    func lineRange(_ index: Int) -> NSRange {
        let starts = lineStarts
        let length = textStorage?.length ?? 0
        guard index < starts.count else { return NSRange(location: length, length: 0) }
        let end = index + 1 < starts.count ? starts[index + 1] : length
        return NSRange(location: starts[index], length: end - starts[index])
    }

    /// The top of line `index`; an index past the last line is the bottom of the text.
    func lineTop(_ index: Int) -> CGFloat {
        guard index < lineStarts.count else {
            guard let layoutManager, let textContainer else { return 0 }
            layoutManager.ensureLayout(for: textContainer)
            return layoutManager.usedRect(for: textContainer).maxY + textContainerOrigin.y
        }
        return lineRects(for: lineRange(index)).first?.minY ?? 0
    }

    func lineHeight(_ index: Int) -> CGFloat {
        let rects = lineRects(for: lineRange(index))
        guard let first = rects.first, let last = rects.last else { return 0 }
        return last.maxY - first.minY
    }

    /// The vertical extent of a hunk's span on this side (a thin band for an insertion point).
    func verticalExtent(of range: NSRange) -> ClosedRange<CGFloat> {
        if range.length == 0 {
            let y = insertionY(at: range.location)
            return y...y
        }
        let rects = lineRects(for: range)
        guard let first = rects.first, let last = rects.last else { return 0...0 }
        return first.minY...last.maxY
    }

    /// Scrolls to `y`, and sideways to `x` when given (else it stays where it is).
    func scrollToY(_ y: CGFloat, x: CGFloat? = nil) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        // The frame is only as tall as the text laid out so far, and drawing lays out no further than
        // what's on screen. Lay out the whole pane it'll show, so the scroll isn't cut short.
        if let layoutManager, let textContainer {
            let pane = NSRect(x: 0, y: max(0, y), width: textContainer.size.width, height: clip.bounds.height)
            layoutManager.ensureLayout(forBoundingRect: pane, in: textContainer)
        }
        let maxY = max(0, frame.height - clip.bounds.height)
        let maxX = max(0, frame.width - clip.bounds.width)
        let newX = x.map { min(max(0, $0), maxX) } ?? clip.bounds.minX
        clip.scroll(to: NSPoint(x: newX, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Line numbers for a `DiffTextView`, with the same change bar and tint as the diff rows.
final class LineNumberRulerView: NSRulerView {
    private weak var diffTextView: DiffTextView?

    init(textView: DiffTextView, scrollView: NSScrollView) {
        diffTextView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func updateThickness() {
        guard let textView = diffTextView, let font = textView.style?.gutterFont else { return }
        let digits = max(3, String(textView.lineStarts.count).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: font]).width
        let thickness = (CGFloat(digits) * digitWidth + 18).rounded(.up)
        if abs(ruleThickness - thickness) > 0.5 { ruleThickness = thickness }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = diffTextView, let style = textView.style else { return }

        let characters = textView.visibleCharacterRange(in: textView.visibleRect)

        // Change tint and bar, matching DiffRowView's gutter.
        for fill in textView.decorations.lineFills(touching: characters) {
            for lineRect in textView.lineRects(for: fill.range) {
                let local = convert(lineRect, from: textView)
                guard local.intersects(rect) else { continue }
                style.fills[fill.kind]?.setFill()
                NSRect(x: 0, y: local.minY, width: bounds.width, height: local.height).fill(using: .sourceOver)
                style.accents[fill.kind]?.setFill()
                NSRect(x: 0, y: local.minY, width: 2.5, height: local.height).fill(using: .sourceOver)
            }
        }

        let starts = textView.lineStarts
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.gutterFont,
            .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.7),
        ]
        var line = textView.lineIndex(containing: characters.location)
        while line < starts.count, starts[line] <= NSMaxRange(characters) {
            guard let first = textView.lineRects(for: NSRange(location: starts[line], length: 0)).first
            else { break }
            let local = convert(first, from: textView)
            let label = "\(line + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: bounds.width - 7 - size.width,
                                   y: local.minY + (local.height - size.height) / 2),
                       withAttributes: attributes)
            line += 1
        }
    }
}

/// Owns the two editors of a pasted-text comparison: routes programmatic edits (paste, merge,
/// swap) through the text system so they are undoable, and keeps the panes scrolled together.
@MainActor
final class PastedTextEditorController {
    /// Shared by both editors, so undo spans them (a merge into B undoes even while A has focus).
    /// The controller outlives its editors (Edit -> Diff -> Edit), so `DiffTextEditor` clears it
    /// when an editor goes away or adopts text wholesale: no undo action outlives its text view.
    let undoManager = UndoManager()
    var aToB: [LineLink] = []
    var bToA: [LineLink] = []
    /// True while a programmatic edit is in flight, so selection callbacks don't treat it as a click.
    private(set) var isEditingProgrammatically = false
    private weak var aView: DiffTextView?
    private weak var bView: DiffTextView?
    private var isSyncingScroll = false

    func attach(_ view: DiffTextView, side: PastedTextSide) {
        if side == .a { aView = view } else { bView = view }
    }

    func view(for side: PastedTextSide) -> DiffTextView? {
        side == .a ? aView : bView
    }

    /// Replaces a side's text through its editor, touching only the range that changed so the
    /// caret and scroll position stay put. Returns false when that editor isn't on screen.
    @discardableResult
    func replaceText(on side: PastedTextSide, with newText: String, actionName: String) -> Bool {
        guard let view = view(for: side), let storage = view.textStorage else { return false }
        let old = storage.string as NSString
        let new = newText as NSString
        guard !old.isEqual(to: newText) else { return true }

        // Shrink to the changed middle, never splitting a surrogate pair.
        var prefix = 0
        let shorter = min(old.length, new.length)
        while prefix < shorter, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0, CFStringIsSurrogateHighCharacter(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) {
            suffix += 1
        }
        if suffix > 0, CFStringIsSurrogateLowCharacter(old.character(at: old.length - suffix)) { suffix -= 1 }

        let range = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))

        isEditingProgrammatically = true
        defer { isEditingProgrammatically = false }
        view.breakUndoCoalescing()
        guard view.shouldChangeText(in: range, replacementString: replacement) else { return true }
        var attributes = view.typingAttributes
        if let font = view.style?.font { attributes[.font] = font }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: attributes))
        view.didChangeText()
        undoManager.setActionName(actionName)
        return true
    }

    /// Scrolls both editors to a hunk. With `onlyIfNeeded`, an editor that already shows the
    /// hunk is left alone.
    func reveal(a: NSRange?, b: NSRange?, onlyIfNeeded: Bool) {
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        for (view, range) in [(aView, a), (bView, b)] {
            guard let view, let range else { continue }
            let extent = view.verticalExtent(of: range)
            let visible = view.visibleRect
            if onlyIfNeeded, extent.lowerBound >= visible.minY, extent.upperBound <= visible.maxY { continue }
            let height = extent.upperBound - extent.lowerBound
            let y = height > visible.height * 0.8
                ? extent.lowerBound - 24
                : (extent.lowerBound + extent.upperBound) / 2 - visible.height / 2
            view.scrollToY(y)
        }
    }

    /// Keeps the other editor aligned to the line at the top of the one that scrolled. Matched
    /// lines track exactly; while scrolling through lines the other side lacks, it waits at the
    /// insertion point.
    func didScroll(_ side: PastedTextSide) {
        guard !isSyncingScroll, let source = view(for: side), let target = view(for: side.other) else { return }
        let links = side == .a ? aToB : bToA
        let top = source.visibleRect.minY
        let line = source.lineIndex(atY: top)
        guard line < links.count else { return }
        let link = links[line]
        var y = target.lineTop(link.line)
        if link.matched {
            y += min(top - source.lineTop(line), target.lineHeight(link.line))
        }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        // Unwrapped, the panes also scroll sideways together, like the diff's rows.
        target.scrollToY(y, x: source.visibleRect.minX)
    }
}

/// One editable side of a pasted-text comparison.
struct DiffTextEditor: NSViewRepresentable {
    let side: PastedTextSide
    @Binding var text: String
    var decorations: EditorDecorations
    var currentHunk: Int?
    var style: DiffEditorStyle
    let controller: PastedTextEditorController
    var onCaretMove: (Int) -> Void
    /// False for a side that can't take edits (a file diff's git snapshot): still selectable.
    var isEditable = true
    /// See `DiffTextView.typedLineEnding`.
    var typedLineEnding: String? = nil
    /// Whether text typed, pasted, or copied in can go into this side (its file's encoding can
    /// hold it). Refused text beeps and changes nothing. Nil accepts everything.
    var canInsert: ((String) -> Bool)? = nil
    /// See `DiffTextView.codeColors`. Nil for pasted text, which has no file name to tell its language.
    var codeColors: EditorCodeColors? = nil
    @Environment(\.appFileDrop) private var fileDrop

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false

        let textView = DiffTextView.make()
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.drawsBackground = false
        textView.configureForPlainCode()
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.setAccessibilityLabel(side == .a ? "Original text (A)" : "Modified text (B)")
        textView.style = style
        textView.isEditable = isEditable
        textView.typedLineEnding = typedLineEnding
        textView.fileDrop = fileDrop
        textView.string = text
        textView.font = style.font
        textView.applyTabWidth(style.tabWidth, font: style.font)
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.setWrapsLines(style.wrapsLines)
        // Open at the top. Left at the end of the loaded text, the caret would scroll a pane that
        // overflows to its bottom while the other pane stays put.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)

        let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        ruler.updateThickness()

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator,
                                               selector: #selector(Coordinator.boundsDidChange(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)

        controller.attach(textView, side: side)
        textView.decorations = decorations
        textView.currentHunk = currentHunk
        textView.codeColors = codeColors
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? DiffTextView else { return }
        controller.attach(textView, side: side)
        textView.style = style
        textView.setWrapsLines(style.wrapsLines)
        if textView.isEditable != isEditable { textView.isEditable = isEditable }
        textView.typedLineEnding = typedLineEnding
        if textView.fileDrop != fileDrop { textView.fileDrop = fileDrop }
        // By bytes: an NFC-to-NFD replacement is `==` to the old text but still has to be adopted.
        if !textView.string.hasSameBytes(as: text) {
            // Edits made through the controller are already in the view; anything else (a change
            // made while this editor was off screen) is adopted wholesale.
            context.coordinator.isAdoptingText = true
            defer { context.coordinator.isAdoptingText = false }
            // The undo stack's ranges describe the text being replaced; undoing them over the
            // adopted text would corrupt it. Swapping the text wholesale is a fresh start.
            textView.breakUndoCoalescing()
            controller.undoManager.removeAllActions()
            textView.string = text
            textView.font = style.font
            textView.applyTabWidth(style.tabWidth, font: style.font)
            textView.lineNumberRuler?.updateThickness()
        }
        textView.decorations = decorations
        textView.currentHunk = currentHunk
        textView.codeColors = codeColors
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        // The controller (and its shared undo manager) outlives the editors, e.g. across Edit ->
        // Diff -> Edit. Undo actions target the text views, so none may survive them. Both
        // editors mount and unmount together (they are the Edit presentation), so clearing the
        // shared history here never drops undo for an editor that is still on screen.
        coordinator.parent.controller.undoManager.removeAllActions()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DiffTextEditor
        /// Set while SwiftUI pushes text into the view, when callbacks must not write state back.
        var isAdoptingText = false

        init(_ parent: DiffTextEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? {
            parent.controller.undoManager
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            guard let replacementString, let canInsert = parent.canInsert,
                  !canInsert(replacementString) else { return true }
            NSSound.beep()
            return false
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? DiffTextView else { return }
            let string = textView.string
            if !parent.text.hasSameBytes(as: string) { parent.text = string }
            textView.lineNumberRuler?.updateThickness()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !parent.controller.isEditingProgrammatically, !isAdoptingText,
                  let textView = notification.object as? NSTextView,
                  textView.window?.firstResponder === textView else { return }
            parent.onCaretMove(textView.selectedRange().location)
        }

        @objc func boundsDidChange(_ notification: Notification) {
            parent.controller.view(for: parent.side)?.lineNumberRuler?.needsDisplay = true
            parent.controller.didScroll(parent.side)
        }
    }
}

extension DiffTextView: @preconcurrency NSTextStorageDelegate {
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        cachedLineStarts = nil
        lineNumberRuler?.needsDisplay = true
        let edit = EditedSpan(old: editedRange.location..<(NSMaxRange(editedRange) - delta),
                              newLength: editedRange.length)
        if !edit.old.isEmpty { isCodeTooLarge = false }
        if isReadingCode { editsWhileReading = editsWhileReading?.followed(by: edit) ?? edit }
        updateCodeSyntax(edit)
    }
}

extension DiffTextView: @preconcurrency NSLayoutManagerDelegate {
    /// Asked for each run of text as it's drawn.
    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
                       forDrawingToScreen toScreen: Bool, atCharacterIndex charIndex: Int,
                       effectiveRange effectiveCharRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
        // Empty `attrs` are handed back as nil: this runs for every word drawn, and converting them isn't free.
        guard let codeSyntax else { return attrs.isEmpty ? nil : attrs }
        let run = codeSyntax.run(at: charIndex)
        if let effectiveCharRange {
            effectiveCharRange.pointee = NSIntersectionRange(effectiveCharRange.pointee, NSRange(run.range))
        }
        guard let kind = run.kind, let ink = codeInks[kind] else { return attrs.isEmpty ? nil : attrs }
        return attrs.isEmpty ? ink : attrs.merging(ink) { _, new in new }
    }
}

private extension NSTextStorage {
    /// Reads without copying the whole text, as `string` would.
    func utf16Units(in range: Range<Int>) -> [UInt16] {
        guard !range.isEmpty else { return [] }
        return Array(unsafeUninitializedCapacity: range.count) { buffer, count in
            mutableString.getCharacters(buffer.baseAddress!, range: NSRange(range))
            count = range.count
        }
    }
}
