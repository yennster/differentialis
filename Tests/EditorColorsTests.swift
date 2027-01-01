import AppKit
import SwiftUI
import Testing
@testable import Differentialis

/// Runs only on a Mac (`mac_only` in scripts/test-linux.sh).
@MainActor
@Suite("Code colors in the editors")
struct EditorColorsTests {
    /// Keywords in pure red, everything else in pure blue.
    private static let palette = SyntaxPalette(
        hex: "#FF0000", "#0000FF", "#0000FF", "#0000FF", "#0000FF", "#0000FF", "#0000FF", "#0000FF", "#0000FF")

    private func makeEditor(_ text: String, colored: Bool = true) -> DiffTextView {
        let view = DiffTextView.make()
        view.configureForPlainCode()
        view.drawsBackground = false
        view.textColor = .black
        view.string = text
        view.font = .monospacedSystemFont(ofSize: 20, weight: .bold)
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 120)
        if colored { view.codeColors = EditorCodeColors(language: .swift, palette: Self.palette) }
        return view
    }

    /// Which of the two colors `range` is drawn with.
    private func inks(_ view: DiffTextView, _ range: NSRange) throws -> (red: Bool, blue: Bool) {
        let width = 600, height = 120
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let layout = try #require(view.layoutManager)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let top = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
        layout.drawGlyphs(forGlyphRange: glyphs, at: NSPoint(x: 0, y: -top))
        let data = UnsafeRawBufferPointer(start: try #require(context.data), count: width * height * 4)
        var red = false, blue = false
        for pixel in stride(from: 0, to: data.count, by: 4) where data[pixel + 3] > 200 {
            if data[pixel] > 150, data[pixel + 2] < 80 { red = true }
            if data[pixel + 2] > 150, data[pixel] < 80 { blue = true }
        }
        return (red, blue)
    }

    @Test("code is drawn in the theme's colors, which never enter the text")
    func draws() throws {
        let view = makeEditor("let name = 12")
        #expect(try inks(view, NSRange(location: 0, length: 3)) == (true, false))
        #expect(try inks(view, NSRange(location: 4, length: 4)) == (false, false))
        #expect(try inks(view, NSRange(location: 11, length: 2)) == (false, true))
        #expect(try inks(view, NSRange(location: 0, length: 13)) == (true, true))
        var range = NSRange()
        _ = try #require(view.textStorage).attributes(at: 0, longestEffectiveRange: &range,
                                                      in: NSRange(location: 0, length: 13))
        #expect(range.length == 13)

        view.codeColors = nil
        #expect(try inks(view, NSRange(location: 0, length: 13)) == (false, false))
        #expect(try inks(makeEditor("let name = 12", colored: false), NSRange(location: 0, length: 13)) == (false, false))
    }

    @Test("colors follow typing and undo")
    func typingAndUndo() throws {
        @MainActor final class Undo: NSObject, NSTextViewDelegate {
            let manager = UndoManager()
            func undoManager(for view: NSTextView) -> UndoManager? { manager }
        }
        let undo = Undo()
        let view = makeEditor("let a\nlet b")
        view.delegate = undo
        let below = NSRange(location: 6, length: 3)
        #expect(try inks(view, below) == (true, false))
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("/*", replacementRange: NSRange(location: 0, length: 0))
        #expect(try inks(view, NSRange(location: 8, length: 3)) == (false, true))
        undo.manager.undo()
        #expect(view.string == "let a\nlet b")
        #expect(try inks(view, below) == (true, false))
        #expect(!undo.manager.canUndo)
    }

    @Test("what an edit recolors is redrawn, and no more")
    func redraws() throws {
        let view = makeEditor("let a\nlet b\nlet c\nlet d")
        _ = view.takeRecoloredRect()
        view.insertText("x", replacementRange: NSRange(location: 11, length: 0))
        // Finding the rect lays the text out, which can resize the view, so the lines are measured after.
        let redrawn = try #require(view.takeRecoloredRect())
        let lines = view.lineRects(for: NSRange(location: 0, length: 24))
        try #require(lines.count == 4)
        // AppKit reports an edit up to the end of its paragraph, so the line below can be redrawn too.
        #expect(redrawn.minY == lines[1].minY && redrawn.maxY >= lines[1].maxY, "\(redrawn) in \(lines)")
        #expect(redrawn.maxY <= lines[2].maxY, "\(redrawn) in \(lines)")
        #expect(view.takeRecoloredRect() == nil)
        view.insertText("/*", replacementRange: NSRange(location: 0, length: 0))
        let all = try #require(view.takeRecoloredRect())
        #expect(all.minY == lines[0].minY && all.maxY >= lines[3].maxY, "\(all) in \(lines)")
    }

    @Test("turning colors off and on while a long text is read, with an edit between, leaves the right colors")
    func toggledWhileReading() async throws {
        let line = "let a = 1\n"
        let view = makeEditor(String(repeating: line, count: 20_000))
        let colors = view.codeColors
        view.codeColors = nil
        view.string = "/* let\nlet */ let"
        view.codeColors = colors
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            #expect(try inks(view, NSRange(location: 7, length: 3)) == (false, true))
        }
        #expect(try inks(view, NSRange(location: 14, length: 3)) == (true, false))
        view.insertText("x", replacementRange: NSRange(location: 1, length: 1))
        #expect(try inks(view, NSRange(location: 7, length: 3)) == (true, false))
    }

    @Test("a text that's too large in bytes stays plain when colors are turned off and on, until it's replaced")
    func tooLarge() async throws {
        let count = SyntaxHighlighter.maxTextLength / 3
        let view = makeEditor("let a\n" + String(repeating: String(repeating: "\u{6F22}", count: 99) + "\n",
                                                          count: count / 99))
        func becomes(_ red: Bool) async throws {
            var settled = false
            for _ in 0..<500 where !settled {
                try await Task.sleep(for: .milliseconds(20))
                settled = try inks(view, NSRange(location: 0, length: 3)) == (red, false)
            }
            #expect(settled)
        }
        try await becomes(false)
        let colors = view.codeColors
        view.codeColors = nil
        view.codeColors = colors
        try await becomes(false)
        view.string = "let a\n" + String(repeating: "b = 1\n", count: count / 6)
        try await becomes(true)
    }

    @Test("a long text is colored to its end, with what's typed meanwhile")
    func longText() async throws {
        let line = "let a = 1\n"
        let view = makeEditor(String(repeating: line, count: 20_000))
        view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// typed\n")
        let last = NSRange(location: 9 + line.utf16.count * 19_999, length: 3)
        var colored = false
        for _ in 0..<500 where !colored {
            try await Task.sleep(for: .milliseconds(20))
            colored = try inks(view, last) == (true, false)
        }
        #expect(colored)
        #expect(try inks(view, NSRange(location: 0, length: 8)) == (false, true))
        #expect(try inks(view, NSRange(location: 9, length: 3)) == (true, false))
    }
}
