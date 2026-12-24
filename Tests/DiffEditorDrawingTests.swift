import Testing
import AppKit
@testable import Differentialis

/// Runs only on a Mac (`mac_only` in scripts/test-linux.sh).
@MainActor
@Suite("Diff editor drawing")
struct DiffEditorDrawingTests {
    private static let width: CGFloat = 300

    private func makeEditor(_ text: String, _ decorations: EditorDecorations,
                            currentHunk: Int?) -> (scroll: NSScrollView, view: DiffTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        scroll.hasVerticalScroller = false
        let view = DiffTextView.make()
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 4, height: 8)
        view.drawsBackground = false
        view.string = text
        scroll.documentView = view
        view.frame = NSRect(origin: .zero, size: scroll.contentSize)
        view.style = DiffEditorStyle.current(for: .a)
        view.decorations = decorations
        view.currentHunk = currentHunk
        return (scroll, view)
    }

    /// The painted diff background of `view`, drawn in horizontal bands of `band` points, each as
    /// its own dirty rect the way scrolling draws it.
    private func pixels(of view: DiffTextView, height: Int, band: Int) throws -> [UInt8] {
        let width = Int(Self.width)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        for y in stride(from: 0, to: height, by: band) {
            let rect = NSRect(x: 0, y: y, width: width, height: min(band, height - y))
            context.saveGState()
            context.clip(to: rect)
            view.drawBackground(in: rect)
            context.restoreGState()
        }
        let data = try #require(context.data)
        return Array(UnsafeRawBufferPointer(start: data, count: width * height * 4))
    }

    @Test("a band drawn on its own matches the same band of the whole text")
    func bandsMatchWhole() throws {
        // Insertion points at the start, middle and end, changed runs, and a line that wraps.
        let shared = (0..<30).map { "line \($0)" }
        var a = shared, b = shared
        a[4] = "changed " + String(repeating: "wraps ", count: 40)
        a.removeSubrange(10..<12)
        a.insert(contentsOf: ["only a", "", "only a"], at: 18)
        b.insert("first", at: 0)
        b.append("last")
        for final in ["", "\n"] {
            let aText = a.joined(separator: "\n") + final, bText = b.joined(separator: "\n") + final
            let analysis = PastedTextAnalysis.make(a: aText, b: bText)
            #expect(analysis.a.hunkRanges.first == NSRange(location: 0, length: 0))
            #expect(analysis.a.hunkRanges.last == NSRange(location: aText.utf16.count, length: 0))
            for current in [nil] + analysis.hunks.indices.map(Optional.some) {
                let (_, view) = makeEditor(aText, analysis.a, currentHunk: current)
                let bottom = view.insertionY(at: aText.utf16.count)
                let height = Int(bottom.rounded(.up)) + 20
                let whole = try pixels(of: view, height: height, band: height)
                #expect(whole.contains { $0 != 0 })
                for band in [1, 2, 7, 40] {
                    // Not `==` inside #expect: a failure would print every pixel.
                    let same = try pixels(of: view, height: height, band: band) == whole
                    #expect(same, "bands of \(band), current \(String(describing: current))")
                }
            }
        }
    }

    /// Two panes, drawn once at the top, whose B has a line inserted at 2000 and at 3900 of 4000.
    private func makeLongPanes() throws -> (a: (scroll: NSScrollView, view: DiffTextView),
                                            b: (scroll: NSScrollView, view: DiffTextView),
                                            controller: PastedTextEditorController, analysis: PastedTextAnalysis) {
        let lines = (0..<4000).map { "line \($0)" }
        var longer = lines
        longer.insert("new", at: 3900)
        longer.insert("new", at: 2000)
        let analysis = PastedTextAnalysis.make(a: lines.joined(separator: "\n"), b: longer.joined(separator: "\n"))
        let a = makeEditor(analysis.aText, analysis.a, currentHunk: nil)
        let b = makeEditor(analysis.bText, analysis.b, currentHunk: nil)
        let controller = PastedTextEditorController()
        controller.aToB = analysis.aToB
        controller.bToA = analysis.bToA
        controller.attach(a.view, side: .a)
        controller.attach(b.view, side: .b)
        for view in [a.view, b.view] { _ = try pixels(of: view, height: 200, band: 200) }
        return (a, b, controller, analysis)
    }

    @Test("revealing a change far down a long text centers it, though the text isn't laid out yet")
    func revealsFarChange() throws {
        let (a, b, controller, analysis) = try makeLongPanes()
        let hunk = analysis.a.hunkRanges[0]
        controller.reveal(a: hunk, b: analysis.b.hunkRanges[0], onlyIfNeeded: false)
        #expect(abs(a.scroll.contentView.bounds.midY - a.view.insertionY(at: hunk.location)) < 2)
        let extent = b.view.verticalExtent(of: analysis.b.hunkRanges[0])
        #expect(abs(b.scroll.contentView.bounds.midY - (extent.lowerBound + extent.upperBound) / 2) < 2)
    }

    @Test("scrolling one pane far down lines the other up, though its text isn't laid out yet")
    func syncsFarScroll() throws {
        let (a, b, controller, analysis) = try makeLongPanes()
        b.view.scrollToY(b.view.lineTop(3000))
        controller.didScroll(.b)
        let line = analysis.bToA[3000].line
        #expect(line == 2999)
        #expect(abs(a.scroll.contentView.bounds.minY - a.view.lineTop(line)) < 2)
    }
}

@Suite("Diff line text")
struct DiffLineTextTests {
    private func line(_ text: String = "let x", highlights: [Range<Int>] = [], isRemoved: Bool = false,
                      tokens: [SyntaxToken] = [], find: LineFindHighlights = LineFindHighlights(),
                      ending: String? = nil, column: String = "left") -> DiffLineText {
        DiffLineText(text: text, highlights: highlights, isRemoved: isRemoved, tokens: tokens, find: find,
                     ending: ending, column: column)
    }

    @Test("anything that changes how a line is drawn makes it unequal")
    func equality() {
        #expect(line() == line())
        #expect(line() != line("let y"))
        #expect(line("caf\u{E9}") != line("cafe\u{301}"))
        #expect(line() != line(highlights: [0..<1]))
        #expect(line() != line(isRemoved: true))
        #expect(line() != line(tokens: [SyntaxToken(range: 0..<3, kind: .keyword)]))
        #expect(line() != line(find: LineFindHighlights(matches: [0..<1])))
        #expect(line() != line(find: LineFindHighlights(current: 0..<1)))
        #expect(line() != line(ending: "LF"))
        #expect(line() != line(column: "right"))
    }
}
