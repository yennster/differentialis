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
    /// Outputs of one cell and of all of them, and text of one output and of all of them. They are shared
    /// out evenly. What is past them isn't shown, but counts as a change if it differs.
    static let maximumOutputs = 200
    static let maximumTotalOutputs = 20_000
    static let maximumOutputBytes = 20_000
    static let maximumTotalBytes = 200_000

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
        let perCell = min(Self.maximumOutputs, max(4, Self.share(Self.maximumTotalOutputs, of: cells.count)))
        let total = cells.reduce(0) { $0 + min(perCell, (($1 as? [String: Any])?["outputs"] as? [Any])?.count ?? 0) }
        let limit = min(Self.maximumOutputBytes, max(200, Self.share(Self.maximumTotalBytes, of: total)))
        self.cells = try cells.map { cell in
            guard let cell = cell as? [String: Any], let type = cell["cell_type"] as? String,
                  let source = Self.text(cell["source"]) else { throw Failure.notANotebook }
            var result = Cell(kind: type == "markdown" ? .markdown : type == "code" ? .code : .raw, source: source)
            if result.kind == .code {
                result.count = cell["execution_count"] as? Int
                // Anything but a list is one output that can't be read.
                let outputs = cell["outputs"].map { $0 as? [Any] ?? [$0] } ?? []
                result.outputs = NotebookOutput.read(outputs, count: perCell, limit: limit)
            }
            if let attachments = cell["attachments"] as? [String: Any], !attachments.isEmpty {
                result.outputs.append(NotebookOutput(hidden: attachments, kinds: attachments.keys.sorted()))
            }
            return result
        }
    }

    /// An even share, the same for about as many: one more cell shouldn't cut the others elsewhere.
    private static func share(_ total: Int, of count: Int) -> Int {
        var parts = 1
        while parts < count { parts *= 2 }
        return total / parts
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
            case .markdown:
                blocks += try markdown(cell.source)
                blocks += cell.outputs.map { MarkdownBlock(content: .output($0)) }
            case .raw:
                blocks.append(MarkdownBlock(content: .code(language: nil, cell.source)))
                blocks += cell.outputs.map { MarkdownBlock(content: .output($0)) }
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
    /// Stands for the whole output, so that a redrawn picture or a change past a limit counts, and where
    /// the text was cut doesn't.
    var fingerprint: Int

    private static let maximumKinds = 20

    init(text: String) {
        self.text = text
        fingerprint = Self.fingerprint(text)
    }

    /// Names what can't be shown.
    init(hidden: Any, kinds: [String]) {
        self.kinds = kinds.prefix(Self.maximumKinds).map {
            let name = Self.clean(String($0.prefix(80)))
            return name.allSatisfy(\.isWhitespace) ? "Unnamed" : name
        }
        if kinds.count > Self.maximumKinds { self.kinds.append("\(kinds.count - Self.maximumKinds) more") }
        fingerprint = Self.fingerprint(hidden)
    }

    /// Reads a cell's outputs, up to `count`, each with up to `limit` bytes of text.
    static func read(_ values: [Any], count: Int, limit: Int) -> [NotebookOutput] {
        var result: [NotebookOutput] = []
        // Printing in pieces isn't a change: neighboring streams read as one.
        var stream = ""
        func add(_ text: String, _ hidden: [String: Any] = [:]) {
            var cleaned = clean(text)[...]
            while cleaned.last?.isNewline == true { cleaned.removeLast() }
            var output = hidden.isEmpty ? NotebookOutput(text: "") : NotebookOutput(hidden: hidden, kinds: hidden.keys.sorted())
            output.fingerprint = fingerprint([String(cleaned), hidden] as [Any])
            output.text = String(cleaned)
            if output.text.utf8.count > limit {
                output.text = String(cleaned.unicodeScalars.prefix(limit)) + "\n…"
            }
            if !output.plain.isEmpty { result.append(output) }
        }
        func endStream() {
            if !stream.isEmpty { add(stream) }
            stream = ""
        }
        for (index, value) in values.enumerated() {
            guard result.count < count else {
                endStream()
                let rest = values.count - index
                result.append(NotebookOutput(hidden: values[index...].map(withoutCount), kinds: ["\(rest) more output\(rest == 1 ? "" : "s")"]))
                return result
            }
            let output = value as? [String: Any] ?? [:]
            let type = output["output_type"] as? String
            if type == "stream", let text = Notebook.text(output["text"]) {
                stream += text
                continue
            }
            endStream()
            if type == "error", let name = output["ename"] as? String, let message = output["evalue"] as? String,
               let trace = (output["traceback"] as? [String])?.joined(separator: "\n") ?? Notebook.text(output["traceback"] ?? "") {
                add([name + ": " + message, trace].filter { !$0.isEmpty }.joined(separator: "\n"))
            } else if type == "execute_result" || type == "display_data", var data = output["data"] as? [String: Any] {
                let text = Notebook.text(data["text/plain"])
                if text != nil { data["text/plain"] = nil }
                add(text ?? "", data)
            } else {
                result.append(NotebookOutput(hidden: withoutCount(value), kinds: [type.map { "Unreadable " + $0 } ?? "Unreadable output"]))
            }
        }
        endStream()
        return result
    }

    /// An output as saved, less the number that changes with every run.
    private static func withoutCount(_ value: Any) -> Any {
        guard var output = value as? [String: Any] else { return value }
        output["execution_count"] = nil
        return output
    }

    /// What marks count in.
    var plain: String {
        ([text] + (kinds.isEmpty ? [] : [kinds.joined(separator: ", ")])).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The part of `plain` that stands for what isn't shown.
    var hiddenRange: Range<Int> {
        let count = plain.count
        return max(0, count - max(1, kinds.joined(separator: ", ").count))..<count
    }

    /// A hash of JSON values. Not written out as JSON again, which Foundation can refuse with a crash.
    private static func fingerprint(_ value: Any) -> Int {
        var hasher = Hasher()
        var rest: [Any] = [value]
        while let next = rest.popLast() {
            switch next {
            case let text as String:
                hasher.combine(0)
                hasher.combine(ExactText(text))
            case let list as [Any]:
                hasher.combine(1)
                hasher.combine(list.count)
                rest += list
            case let object as [String: Any]:
                hasher.combine(2)
                hasher.combine(object.count)
                for key in object.keys.sorted() { rest += [object[key] ?? 0, key] }
            case let number as NSNumber:
                hasher.combine(3)
                hasher.combine(number.stringValue)
            default: hasher.combine(4)
            }
        }
        return hasher.finalize()
    }

    /// Text without terminal colors and other control characters.
    static func clean(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        enum State { case text, escape, sequence }
        var state = State.text
        var wasReturn = false
        for scalar in text.unicodeScalars {
            switch state {
            case .escape where scalar == "[":
                state = .sequence
                continue
            case .sequence:
                if (0x20...0x3F).contains(scalar.value) { continue }
                state = .text
                if (0x40...0x7E).contains(scalar.value) { continue }
            case .escape, .text: state = .text
            }
            if scalar == "\u{1B}" { state = .escape; continue }
            // A progress bar goes back to the start of its line. Its steps show as lines, so none is lost.
            let isAfterReturn = wasReturn
            wasReturn = scalar == "\r"
            if scalar == "\n", isAfterReturn { continue }
            let shown: Unicode.Scalar = scalar == "\r" ? "\n" : scalar
            guard shown.value >= 0x20 && !(0x7F...0x9F).contains(shown.value) || shown == "\n" || shown == "\t" else { continue }
            result.append(shown)
        }
        return String(result)
    }
}
