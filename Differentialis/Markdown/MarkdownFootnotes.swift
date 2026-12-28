import Foundation

/// Takes GitHub's footnotes out of a document's source: `[^name]` in the text, and the notes themselves,
/// `[^name]: Text`, which move to the end as they do on GitHub. `restore` turns the markers left in
/// their place back into numbered references and notes.
struct MarkdownFootnotes: Sendable {
    private(set) var markdown = ""
    /// In the order they are numbered: first the order they are referred to in, then any others.
    private(set) var names: [String] = []
    /// Each reference as it was written, for one inside code.
    private var references: [(note: Int, source: String)] = []
    private var marker = ""

    private static let maximumName = 200

    init(_ text: String) {
        guard text.contains("[^") else { markdown = text; return }
        repeat { marker = "note" + String(UInt64.random(in: .min ... .max), radix: 36) + "x" } while text.contains(marker)
        var notes: [String: [String]] = [:]
        let body = Self.takeNotes(text, &notes)
        guard !notes.isEmpty else { markdown = text; return }
        var numbers: [String: Int] = [:]
        markdown = marked(body, notes, &numbers)
        // A note can refer to other notes, which are numbered after those before it.
        var next = 0
        func addNote() {
            let content = marked(notes[names[next]]!.joined(separator: "\n"), notes, &numbers)
            markdown += "\n\n\(marker)n\(next)\n\n\(content)"
            next += 1
        }
        while next < names.count { addNote() }
        for name in notes.keys.sorted() where numbers[name] == nil {
            numbers[name] = names.count
            names.append(name)
            while next < names.count { addNote() }
        }
    }

    /// Takes the notes out of the text. The first of several with one name counts.
    private static func takeNotes(_ text: String, _ notes: inout [String: [String]]) -> String {
        var body: [String] = []
        var fence = MarkdownFence()
        /// The note being read, and the blank lines since its last text.
        var current: String?
        var isRepeated = false
        var blanks = 0
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        func add(_ line: String, to name: String) { if !isRepeated { notes[name]?.append(line) } }
        for line in LineDiff.split(text) {
            if !fence.isOpen, let (name, content) = definition(line) {
                current = name
                isRepeated = notes[name] != nil
                blanks = 0
                if !isRepeated { notes[name] = [content] }
                body.append("")
                fence.read(ArraySlice(Array(content.utf8)))
                continue
            }
            if let name = current {
                if isBlank(line), !fence.isOpen { blanks += 1; continue }
                let isIndented = line.hasPrefix("    ") || line.hasPrefix("\t")
                if isIndented || blanks == 0 {
                    for _ in 0..<blanks { add("", to: name) }
                    blanks = 0
                    let content = line.hasPrefix("\t") ? String(line.dropFirst())
                        : isIndented ? String(line.dropFirst(4)) : line
                    add(content, to: name)
                    fence.read(ArraySlice(Array(content.utf8)))
                    continue
                }
                current = nil
                blanks = 0
                fence = MarkdownFence()
                body.append("")
            }
            fence.read(ArraySlice(Array(line.utf8)))
            body.append(line)
        }
        return body.joined(separator: "\n")
    }

    /// `[^name]: Text` at the start of a line.
    private static func definition(_ line: String) -> (name: String, content: String)? {
        let rest = line.drop { $0 == " " }
        guard line.count - rest.count <= 3, rest.hasPrefix("[^"), let (name, after) = name(rest),
              after.first == ":" else { return nil }
        return (name, String(after.dropFirst().drop { $0 == " " || $0 == "\t" }))
    }

    /// The name in `[^name]` at the start of `text`, and the text after it.
    private static func name(_ text: Substring) -> (String, Substring)? {
        let start = text.dropFirst(2)
        guard let end = start.prefix(maximumName + 1).firstIndex(where: { $0 == "]" || $0 == "[" || $0.isWhitespace }),
              start[end] == "]", end > start.startIndex else { return nil }
        return (start[..<end].lowercased(), start[start.index(after: end)...])
    }

    /// The text with a marker for each reference to a note there is, outside fenced code.
    private mutating func marked(_ text: String, _ notes: [String: [String]], _ numbers: inout [String: Int]) -> String {
        var fence = MarkdownFence()
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices {
            let wasOpen = fence.isOpen
            fence.read(ArraySlice(Array(lines[index].utf8)))
            guard !wasOpen, !fence.isOpen, lines[index].contains("[^") else { continue }
            let parts = lines[index].components(separatedBy: "[^")
            var line = parts[0]
            for (part, before) in zip(parts.dropFirst(), parts) {
                let reference = "[^" + part
                guard !before.hasSuffix("\\"), let (name, after) = Self.name(reference[...]), notes[name] != nil else {
                    line += reference
                    continue
                }
                let number = numbers[name] ?? names.count
                if number == names.count {
                    numbers[name] = number
                    names.append(name)
                }
                line += "\(marker)r\(references.count)z\(after)"
                references.append((number, String(reference[..<after.startIndex])))
            }
            lines[index] = line
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Putting them back

    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard !names.isEmpty else { return blocks }
        var result: [MarkdownBlock] = []
        var note: (number: Int, isStart: Bool)?
        for block in blocks {
            if case .paragraph(let text) = block.content, text.spans.count == 1, let word = text.spans.first?.text,
               word.hasPrefix(marker + "n"), let number = Int(word.dropFirst(marker.count + 1)) {
                note = (number, true)
                continue
            }
            var block = block
            switch block.content {
            case .heading(let level, let text): block.content = .heading(level: level, restore(text))
            case .paragraph(let text): block.content = .paragraph(restore(text))
            case .code(let language, let text): block.content = .code(language: language.map(written), written(text))
            case .html(let text): block.content = .html(written(text))
            case .table(var table):
                table.rows = table.rows.map { $0.map(restore) }
                block.content = .table(table)
            case .rule, .component, .output: break
            }
            if let open = note {
                block.containers.insert(.note(number: open.number + 1, isStart: open.isStart), at: 0)
                note = (open.number, false)
            }
            result.append(block)
        }
        return result
    }

    /// The text cut at each marker: what is before it, and the reference it stands for.
    private func pieces(_ text: String) -> [(text: String, reference: Int?)] {
        let parts = text.components(separatedBy: marker + "r")
        var pieces: [(text: String, reference: Int?)] = [(parts[0], nil)]
        for part in parts.dropFirst() {
            let digits = part.prefix { $0 != "z" }
            if let index = Int(digits), references.indices.contains(index) {
                pieces.append((references[index].source, index))
            }
            pieces.append((String(part[digits.endIndex...].dropFirst()), nil))
        }
        return pieces
    }

    private func written(_ text: String) -> String {
        text.contains(marker) ? pieces(text).map(\.text).joined() : text
    }

    private func restore(_ text: MarkdownText) -> MarkdownText {
        var result = MarkdownText()
        for span in text.spans {
            var span = span
            span.link = span.link.map(written)
            span.image = span.image.map(written)
            guard span.text.contains(marker), span.image == nil, span.style.isDisjoint(with: [.code, .html]) else {
                span.text = written(span.text)
                result.append(span)
                continue
            }
            for piece in pieces(span.text) {
                var part = span
                part.text = piece.text
                if let index = piece.reference {
                    let note = references[index].note
                    part.text = String(note + 1)
                    part.note = names[note]
                }
                result.append(part)
            }
        }
        return result
    }
}
