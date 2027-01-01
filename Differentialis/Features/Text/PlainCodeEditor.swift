import SwiftUI
import AppKit

/// An editable plain-text code view. SwiftUI's `TextEditor` follows the system text settings, so
/// on a default install it turns typed quotes into curly quotes and `--` into an em dash; this
/// view turns every substitution off, like the paste editors, so the text is saved as typed.
struct PlainCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont
    /// Spaces per tab stop.
    var tabWidth: Int = DisplayLine.defaultTabWidth
    var accessibilityLabel: String
    /// Lets the owning view run Find and Go to Line in this editor.
    var handle: CodeEditorHandle? = nil
    /// Shows a line-number gutter (the merge Result, whose lines Go to Line counts).
    var showsLineNumbers = false
    /// Breaks long lines at the editor's width; off, it scrolls sideways (View ▸ Wrap Lines).
    var wrapsLines = true
    /// See `DiffTextView.codeColors`.
    var codeColors: EditorCodeColors? = nil
    @Environment(\.appFileDrop) private var fileDrop

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// The gutter's font and the editor's font and tab stops. Invisibles stay off: this is the
    /// exact text being saved, not a diff.
    @MainActor
    private var gutterStyle: DiffEditorStyle {
        var style = DiffEditorStyle.current(for: .a)
        style.font = font
        style.gutterFont = DiffEditorStyle.codeFont(max(8, font.pointSize - 1.5))
        style.tabWidth = tabWidth
        style.showInvisibles = false
        style.wrapsLines = wrapsLines
        return style
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        // TextKit 1, like the paste editors, so the line-number ruler can read line geometry.
        let textView = DiffTextView.make()
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.setWrapsLines(wrapsLines)
        textView.configureForPlainCode()
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.string = text
        textView.font = font
        textView.applyTabWidth(tabWidth, font: font)
        context.coordinator.appliedTabStops = TabStops(width: tabWidth, font: font)
        textView.delegate = context.coordinator
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        if showsLineNumbers {
            textView.style = gutterStyle
            context.coordinator.appliedGutter = TabStops(width: tabWidth, font: font)
            let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
            scrollView.verticalRulerView = ruler
            scrollView.hasVerticalRuler = true
            scrollView.rulersVisible = true
            ruler.updateThickness()
            // The ruler draws only the visible lines, so it redraws as the text scrolls.
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(context.coordinator,
                                                   selector: #selector(Coordinator.boundsDidChange(_:)),
                                                   name: NSView.boundsDidChangeNotification,
                                                   object: scrollView.contentView)
        }
        textView.fileDrop = fileDrop
        textView.codeColors = codeColors
        handle?.attach(textView)
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if let diffView = textView as? DiffTextView, diffView.fileDrop != fileDrop { diffView.fileDrop = fileDrop }
        // Re-attaching also retries a request made before the editor was in a window.
        if let handle, handle.textView !== textView || handle.hasPendingRequest { handle.attach(textView) }
        // Compare code units, not Strings: String equality treats precomposed and decomposed
        // characters as equal, but they save as different bytes.
        if !(textView.string as NSString).isEqual(to: text) {
            // A change made outside the editor (Reset from Review, a new merge) is adopted wholesale.
            // Its undo history was recorded against the old text, so drop it rather than let an
            // undo edit the wrong range of the new text.
            // Close any open typing action first, or the next keystroke would extend the one just
            // removed and undo would skip it.
            textView.breakUndoCoalescing()
            textView.string = text
            textView.font = font
            // New text arrives without the tab stops; set them again.
            textView.applyTabWidth(tabWidth, font: font)
            context.coordinator.appliedTabStops = TabStops(width: tabWidth, font: font)
            context.coordinator.textUndoManager.removeAllActions()
            (textView as? DiffTextView)?.lineNumberRuler?.updateThickness()
        } else if textView.font != font {
            textView.font = font
        }
        // Keeps the gutter's font in step with the code font. Only when that changes: a new style
        // re-lays out the decorations and the ruler, too much for every keystroke.
        let gutter = TabStops(width: tabWidth, font: font)
        if showsLineNumbers, context.coordinator.appliedGutter != gutter,
           let diffView = textView as? DiffTextView {
            diffView.style = gutterStyle
            context.coordinator.appliedGutter = gutter
        }
        (textView as? DiffTextView)?.codeColors = codeColors
        textView.setWrapsLines(wrapsLines)
        let tabStops = TabStops(width: tabWidth, font: font)
        if context.coordinator.appliedTabStops != tabStops {
            textView.applyTabWidth(tabWidth, font: font)
            context.coordinator.appliedTabStops = tabStops
        }
    }

    struct TabStops: Equatable {
        var width: Int
        var font: NSFont
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainCodeEditor
        /// The editor's own undo stack, so no undo action outlives this text view on the window's
        /// shared undo manager.
        let textUndoManager = UndoManager()
        /// The tab width and font the editor's tab stops were last set for.
        var appliedTabStops: TabStops?
        /// The font and tab width the line-number gutter's style was last built for.
        var appliedGutter: TabStops?

        init(_ parent: PlainCodeEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { textUndoManager }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let string = textView.string
            if !(string as NSString).isEqual(to: parent.text) { parent.text = string }
            (textView as? DiffTextView)?.lineNumberRuler?.updateThickness()
        }

        @objc func boundsDidChange(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView,
                  let scrollView = clip.superview as? NSScrollView else { return }
            scrollView.verticalRulerView?.needsDisplay = true
        }
    }
}

/// A reference to a mounted `PlainCodeEditor`'s text view, so its owner can run Find and Go to
/// Line in it from the menu. A request made before the editor is on screen (say, Go to Line while
/// merge Review is showing) waits for it.
@MainActor
final class CodeEditorHandle {
    private(set) weak var textView: NSTextView?
    private var pendingLine: Int?
    private var pendingFinderAction: NSTextFinder.Action?

    var hasPendingRequest: Bool { pendingLine != nil || pendingFinderAction != nil }

    func attach(_ textView: NSTextView) {
        self.textView = textView
        guard hasPendingRequest else { return }
        // The view isn't in a window yet while SwiftUI is still mounting it.
        Task { @MainActor [weak self] in self?.runPending() }
    }

    /// Selects and scrolls to 1-based `line` (clamped to the text) and focuses the editor.
    func goToLine(_ line: Int) {
        pendingLine = line
        runPending()
    }

    /// Scrolls the editor's selection into the middle of its view (Find ▸ Jump to Selection).
    func jumpToSelection() {
        guard let textView else { NSSound.beep(); return }
        textView.centerSelectionInVisibleArea(nil)
    }

    /// Runs a text-finder action (show the find bar, next or previous match) in the editor.
    func perform(_ action: NSTextFinder.Action) {
        pendingFinderAction = action
        runPending()
    }

    private func runPending() {
        guard let textView, let window = textView.window else { return }
        // Showing the find or replace bar focuses the editor; next/previous match and Use
        // Selection leave focus alone, so typing in the find field isn't interrupted.
        if pendingLine != nil || pendingFinderAction == .showFindInterface
            || pendingFinderAction == .showReplaceInterface {
            window.makeFirstResponder(textView)
        }
        if let line = pendingLine {
            pendingLine = nil
            let range = TextSearch.utf16Range(ofLine: line, in: textView.string)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            if range.length > 0 { textView.showFindIndicator(for: range) }
        }
        if let action = pendingFinderAction {
            pendingFinderAction = nil
            TextFinderCommand.perform(action, on: textView)
        }
    }
}
