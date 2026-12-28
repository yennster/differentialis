import Foundation

/// Takes GitHub's footnotes out of a document's source: `[^name]` in the text, and the notes themselves,
/// `[^name]: Text`, which move to the end as they do on GitHub. `restore` turns the markers left in
/// their place back into numbered references and notes.
struct MarkdownFootnotes: Sendable {
    private enum Marker { case reference(note: Int), start(note: Int) }

    private(set) var markdown = ""
    /// In the order they are numbered: first the order they are referred to in, then any others.
    private(set) var names: [String] = []
    private var markers: MarkdownMarkers
    private var kinds: [Marker] = []

    private static let maximumName = 200

    init(_ text: String) {
        markers = MarkdownMarkers(for: text)
        markdown = text
        guard text.contains("[^") else { return }
        var notes: [String: [String]] = [:]
        let body = Self.takeNotes(text, &notes)
        guard !notes.isEmpty else { return }
        var numbers: [String: Int] = [:]
        var result = [marked(body, notes, &numbers)]
        // A note can refer to other notes, which are numbered after those before it.
        var next = 0
        func addNotes() {
            while next < names.count {
                kinds.append(.start(note: next))
                let start = markers.add("[^\(names[next])]:")
                result += [start, marked((notes[names[next]] ?? []).joined(separator: "\n"), notes, &numbers)]
                next += 1
            }
        }
        addNotes()
        for name in notes.keys.sorted() where numbers[name] == nil {
            numbers[name] = names.count
            names.append(name)
            addNotes()
        }
        markdown = result.joined(separator: "\n\n")
    }

    /// Takes the notes out of the text. Another note with the same name stays in the text as it is
    /// written: which one counts isn't for the reader to guess.
    private static func takeNotes(_ text: String, _ notes: inout [String: [String]]) -> String {
        var body: [String] = []
        var fence = MarkdownFence()
        /// The note being read, the code in it, and the blank lines since its last text.
        var current: String?
        var inner = MarkdownFence()
        var blanks = 0
        for line in LineDiff.split(text) {
            let bytes = ArraySlice(Array(line.utf8))
            if let name = current {
                if line.allSatisfy(\.isWhitespace) {
                    blanks += 1
                    continue
                }
                let isIndented = line.hasPrefix("    ") || line.hasPrefix("\t")
                if isIndented || blanks == 0 && !inner.isOpen && definition(line) == nil && isPlainText(bytes) {
                    let content = line.hasPrefix("\t") ? String(line.dropFirst())
                        : isIndented ? String(line.dropFirst(4)) : line
                    notes[name]? += Array(repeating: "", count: blanks) + [content]
                    blanks = 0
                    let bytes = ArraySlice(Array(content.utf8))
                    inner.begin(bytes)
                    inner.read(bytes)
                    continue
                }
                body += Array(repeating: "", count: max(1, blanks))
                current = nil
                blanks = 0
            }
            fence.begin(bytes)
            if !fence.isOpen, let (name, content) = definition(line), notes[name] == nil {
                current = name
                notes[name] = [content]
                body.append("")
                inner = MarkdownFence()
                inner.read(ArraySlice(Array(content.utf8)))
                continue
            }
            fence.read(bytes)
            body.append(line)
        }
        return body.joined(separator: "\n")
    }

    /// Whether a line goes on with the paragraph before it, rather than starting something else.
    private static func isPlainText(_ line: ArraySlice<UInt8>) -> Bool {
        let text = line.drop { $0 == 0x20 }
        guard let first = text.first else { return false }
        if MarkdownFence.listMarker(text) != nil { return false }
        if "#><|=:".utf8.contains(first) { return false }
        return !"`~-*_".utf8.contains(first) || text.prefix(3).count(where: { $0 == first }) < 3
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

    /// The text with a marker for each reference to a note there is, outside fenced code. A fence left
    /// open is closed, so that it doesn't take in the notes after it.
    private mutating func marked(_ text: String, _ notes: [String: [String]], _ numbers: inout [String: Int]) -> String {
        var fence = MarkdownFence()
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices {
            let bytes = ArraySlice(Array(lines[index].utf8))
            fence.begin(bytes)
            let wasOpen = fence.isOpen
            fence.read(bytes)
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
                kinds.append(.reference(note: number))
                line += markers.add(String(reference[..<after.startIndex])) + after
            }
            lines[index] = line
        }
        if let closing = fence.closing { lines.append(closing) }
        return lines.joined(separator: "\n")
    }

    // MARK: - Putting them back

    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard !names.isEmpty else { return blocks }
        var result: [MarkdownBlock] = []
        var note: (number: Int, isStart: Bool)?
        for block in blocks {
            if let only = markers.only(block), only.count == 1, case .start(let number) = kinds[only[0]] {
                note = (number, true)
                continue
            }
            var block = markers.replacing(in: block) { marker, span in
                guard case .reference(let note) = kinds[marker] else { return span }
                var span = span
                span.text = String(note + 1)
                span.note = names[note]
                return span
            }
            if let open = note {
                block.containers.insert(.note(number: open.number + 1, isStart: open.isStart), at: 0)
                note = (open.number, false)
            }
            result.append(block)
        }
        return result
    }
}
