import Foundation

/// A Jupyter notebook (`.ipynb`, format 4) read for the preview. Its code is never run, and output that
/// isn't text, such as HTML, scripts, and pictures, is named rather than shown.
struct Notebook: Sendable {
    enum Kind: Hashable, Sendable { case markdown, code, raw }

    struct Cell: Hashable, Sendable {
        var kind: Kind
        var source: String
        /// The number beside a code cell that was run. It changes with every run, so it is no change by itself.
        var count: Int?
        var outputs: [NotebookOutput] = []
    }

    enum Failure: Error { case notANotebook, tooLarge }

    /// Saved pictures make notebooks far larger than their text.
    static let maximumBytes = 50_000_000
    static let maximumCells = 5_000
    /// Outputs of one cell; the rest are counted.
    static let maximumOutputs = 200
    static let maximumOutputBytes = 100_000

    var cells: [Cell]
    /// The language of its code cells, as its kernel names it.
    var language: String?

    init(_ data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        // Foundation refuses JSON nested over 512 deep.
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cells = root["cells"] as? [Any] else { throw Failure.notANotebook }
        guard cells.count <= Self.maximumCells else { throw Failure.tooLarge }
        let metadata = root["metadata"] as? [String: Any]
        let name = (metadata?["language_info"] as? [String: Any])?["name"]
            ?? (metadata?["kernelspec"] as? [String: Any])?["language"]
        language = (name as? String).flatMap { $0.isEmpty || $0.count > 32 ? nil : $0.lowercased() }
        self.cells = try cells.map { cell in
            guard let cell = cell as? [String: Any], let type = cell["cell_type"] as? String,
                  let source = Self.text(cell["source"]) else { throw Failure.notANotebook }
            switch type {
            case "markdown": return Cell(kind: .markdown, source: source)
            case "code":
                let outputs = cell["outputs"] as? [Any] ?? []
                var read = outputs.prefix(Self.maximumOutputs).compactMap { NotebookOutput($0) }
                if outputs.count > Self.maximumOutputs {
                    read.append(NotebookOutput(text: "\(outputs.count - Self.maximumOutputs) more outputs"))
                }
                return Cell(kind: .code, source: source, count: cell["execution_count"] as? Int,
                            outputs: NotebookOutput.joined(read))
            default: return Cell(kind: .raw, source: source)
            }
        }
    }

    /// Text is saved as one string or as a list of lines.
    static func text(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        return (value as? [Any]).flatMap { lines in
            let texts = lines.compactMap { $0 as? String }
            return texts.count == lines.count ? texts.joined() : nil
        }
    }

    /// The notebook as one list of blocks. `markdown` reads the text of a Markdown cell.
    func blocks(markdown: (String) throws -> [MarkdownBlock]) rethrows -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        for cell in cells {
            switch cell.kind {
            case .markdown: blocks += try markdown(cell.source)
            case .raw: blocks.append(MarkdownBlock(content: .code(language: nil, cell.source)))
            case .code:
                if !cell.source.isEmpty || !cell.outputs.isEmpty {
                    blocks.append(MarkdownBlock(containers: [.cell(count: cell.count)],
                                                content: .code(language: language, cell.source)))
                }
                blocks += cell.outputs.map { MarkdownBlock(containers: [.cell(count: nil)], content: .output($0)) }
            }
        }
        return blocks
    }
}

/// What a code cell printed or returned, as text.
struct NotebookOutput: Hashable, Sendable {
    var text = ""
    /// What else the output holds, by type, such as `image/png`.
    var kinds: [String] = []
    /// Stands for the content of those, so that a redrawn picture counts as a change.
    var fingerprint: Int?
    var isStream = false

    init(text: String) { self.text = Self.clean(text) }

    init?(_ value: Any) {
        guard let output = value as? [String: Any] else { return nil }
        switch output["output_type"] as? String {
        case "stream":
            text = Self.clean(Notebook.text(output["text"]) ?? "")
            isStream = true
        case "error":
            let parts = [output["ename"], output["evalue"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            text = Self.clean(parts.joined(separator: ": "))
        case "execute_result", "display_data":
            guard let data = output["data"] as? [String: Any] else { return nil }
            text = Self.clean(Notebook.text(data["text/plain"]) ?? "")
            let others = data.keys.filter { $0 != "text/plain" }.sorted().prefix(20)
            kinds = others.map { String($0.prefix(80)) }
            if !others.isEmpty {
                var hasher = Hasher()
                for kind in others {
                    hasher.combine(kind)
                    if let text = Notebook.text(data[kind]) {
                        hasher.combine(text)
                    } else if let json = data[kind].flatMap({ try? JSONSerialization.data(withJSONObject: [$0], options: .sortedKeys) }) {
                        hasher.combine(json)
                    }
                }
                fingerprint = hasher.finalize()
            }
        default: return nil
        }
        if text.isEmpty, kinds.isEmpty { return nil }
    }

    /// What marks count in.
    var plain: String { ([text] + (kinds.isEmpty ? [] : [kinds.joined(separator: ", ")])).filter { !$0.isEmpty }.joined(separator: "\n") }

    /// Printing in pieces isn't a change: neighboring streams read as one.
    static func joined(_ outputs: [NotebookOutput]) -> [NotebookOutput] {
        var result: [NotebookOutput] = []
        for output in outputs {
            if output.isStream, let last = result.last, last.isStream {
                if last.text.utf8.count < Notebook.maximumOutputBytes { result[result.count - 1].text += output.text }
            } else {
                result.append(output)
            }
        }
        return result.map { output in
            var output = output
            output.text = String(output.text.reversed().drop { $0.isNewline }.reversed())
            return output
        }
    }

    /// Text without terminal colors and other control characters, and cut where it's enormous.
    static func clean(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var size = 0
        enum State { case text, escape, sequence }
        var state = State.text
        for scalar in text.unicodeScalars {
            switch state {
            case .escape: state = scalar == "[" ? .sequence : .text
            case .sequence: if (0x40...0x7E).contains(scalar.value) { state = .text }
            case .text:
                if scalar == "\u{1B}" { state = .escape; continue }
                guard scalar.value >= 0x20 && !(0x7F...0x9F).contains(scalar.value) || scalar == "\n" || scalar == "\t" else { continue }
                result.append(scalar)
                size += 1
                if size >= Notebook.maximumOutputBytes { return String(result) + "\n…" }
            }
        }
        return String(result)
    }
}
