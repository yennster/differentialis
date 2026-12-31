/// Who is drawn next, of those waiting for the drawing process. Formulas go first: they are quick, and it is
/// diagrams that break the process. But a diagram goes after every few of them, or a document full of slow
/// formulas would hold back the diagrams in every window.
struct MarkdownDrawingQueue<Turn> {
    static var maximumFormulasInARow: Int { 4 }

    private var formulas: [Turn] = []
    private var diagrams: [Turn] = []
    private var formulasInARow = 0

    mutating func add(_ turn: Turn, for kind: MarkdownDrawing.Kind) {
        switch kind {
        case .math: formulas.append(turn)
        case .mermaid: diagrams.append(turn)
        }
    }

    mutating func next() -> Turn? {
        if !diagrams.isEmpty, formulas.isEmpty || formulasInARow >= Self.maximumFormulasInARow { return diagrams.removeFirst() }
        return formulas.isEmpty ? nil : formulas.removeFirst()
    }

    /// The process was asked for one. A turn that needn't ask it, such as one scrolled away since, doesn't count.
    mutating func willDraw(_ kind: MarkdownDrawing.Kind) {
        formulasInARow = kind == .math ? formulasInARow + 1 : 0
    }
}
