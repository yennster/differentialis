import SwiftUI
import AppKit

/// A file text diff's Edit presentation: the two files side by side in editors you can type in,
/// painted with the live diff, with a side that can't be edited (a git snapshot, a file without
/// write access) shown read-only. `TextComparisonView` owns the text, the analysis, and the
/// actions; this only lays them out.
struct FileTextEditPane: View {
    struct Side {
        var text: Binding<String>
        /// Why the side can't be typed in; nil for an editable file.
        var readOnlyReason: String?
        /// The file's own line ending, for Return and pasted text.
        var typedLineEnding: String?
        var canInsert: ((String) -> Bool)?
        var language: SyntaxLanguage?
    }

    let a: Side
    let b: Side
    var analysis: PastedTextAnalysis?
    var currentHunk: Int?
    let controller: PastedTextEditorController
    @Binding var splitFraction: Double
    var canCopy: (TwoWayMerge.Direction) -> Bool
    var copy: (TwoWayMerge.Direction) -> Void
    var onCaretMove: (PastedTextSide, Int) -> Void

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                column(.a)
                    .frame(width: max(0, (geo.size.width * splitFraction - 0.5).rounded()))
                Rectangle().fill(.primary.opacity(0.06)).frame(width: 1)
                column(.b)
            }
            .overlay(alignment: .topLeading) {
                ColumnSplitHandle(fraction: $splitFraction, width: geo.size.width)
            }
        }
        .background(Theme.well)
    }

    private func info(_ side: PastedTextSide) -> Side { side == .a ? a : b }

    private func column(_ which: PastedTextSide) -> some View {
        let side = info(which)
        return VStack(spacing: 0) {
            columnHeader(which, side)
            Divider().opacity(0.4)
            DiffTextEditor(side: which,
                           text: side.text,
                           decorations: (which == .a ? analysis?.a : analysis?.b) ?? EditorDecorations(),
                           currentHunk: currentHunk,
                           style: .current(for: which),
                           controller: controller,
                           onCaretMove: { onCaretMove(which, $0) },
                           isEditable: side.readOnlyReason == nil,
                           typedLineEnding: side.typedLineEnding,
                           canInsert: side.canInsert,
                           codeColors: .current(for: side.language))
        }
    }

    /// Whether the side takes typing, and the button that copies the current change across,
    /// on the inner edge next to the side it sends the change to.
    private func columnHeader(_ which: PastedTextSide, _ side: Side) -> some View {
        HStack(spacing: 10) {
            if which == .b { copyButton(.bToA) }
            if which == .b { Spacer(minLength: 8) }
            if let reason = side.readOnlyReason {
                Label("Read-only", systemImage: "lock")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .help(reason)
                    .accessibilityLabel("\(which == .a ? "A" : "B") is read-only. \(reason)")
            } else {
                Label("Editable", systemImage: "pencil")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .help("Type to change this file; Save (⌘S) writes it.")
            }
            if which == .a { Spacer(minLength: 8) }
            if which == .a { copyButton(.aToB) }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.ultraThinMaterial)
    }

    private func copyButton(_ direction: TwoWayMerge.Direction) -> some View {
        let enabled = canCopy(direction)
        return Button {
            copy(direction)
        } label: {
            HStack(spacing: 5) {
                if direction == .bToA { Image(systemName: "arrow.left") }
                Text(direction == .aToB ? "Copy to B" : "Copy to A")
                if direction == .aToB { Image(systemName: "arrow.right") }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(enabled ? Theme.brand : Color.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(direction == .aToB
              ? "Replace B’s side of the current change with A’s lines (⌥⌘→)"
              : "Replace A’s side of the current change with B’s lines (⌥⌘←)")
    }
}
