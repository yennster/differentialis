import Foundation

/// Syntax tokens for text being edited. An edit re-reads only the lines it touches, and the lines below
/// them for as long as what carries over from line to line (an opened comment) differs, so typing
/// costs the same in a large file as in a small one.
///
/// Offsets are UTF-16, like the text view's, and lines end where `LineDiff.split` ends them.
struct EditorSyntax: Sendable {
    /// UTF-16 units an edit may read at once. Past that, `isComplete` is false and the caller makes
    /// new tokens for the whole text off the main actor.
    static let editBudget = 20_000

    let language: SyntaxLanguage
    private let grammar: SyntaxGrammar
    /// Where each line starts. Text that ends in a line break has an empty last line here.
    private var starts = [0]
    /// Each line's tokens, in UTF-16 offsets from its start.
    private var tokens: [[SyntaxToken]] = [[]]
    /// What each line leaves open for the next.
    private var ends: [SyntaxLineState] = [.normal]
    private var length = 0
    /// False once an edit ran out of budget: some lines have no colors, or those from before it.
    private(set) var isComplete = true

    /// Tokens for empty text.
    init(language: SyntaxLanguage) {
        self.language = language
        grammar = SyntaxGrammar.grammar(for: language)
    }

    /// Tokens for all of `text`; nil when it's too large to highlight.
    init?(text: String, language: SyntaxLanguage) {
        guard text.utf8.count <= SyntaxHighlighter.maxTextLength else { return nil }
        self.init(language: language)
        let units = Array(text.utf16)
        replace(EditedSpan(old: 0..<0, newLength: units.count), budget: .max) { Array(units[$0]) }
    }

    /// Follows an edit, and returns the lines whose colors changed or moved within them. `units` reads the
    /// text as it is after the edit.
    @discardableResult
    mutating func replace(_ edit: EditedSpan, budget: Int = editBudget,
                          units: (Range<Int>) -> [UInt16]) -> Range<Int> {
        let delta = edit.delta
        var first = line(at: edit.old.lowerBound)
        // An LF typed after a CR becomes part of the line break above.
        if first > 0, starts[first] == edit.old.lowerBound { first -= 1 }
        let last = line(at: edit.old.upperBound)
        let isLastLine = last + 1 == starts.count
        let start = starts[first]
        let end = (isLastLine ? length : starts[last + 1]) + delta
        length += delta

        let changed = units(start..<end)
        var newStarts = Self.lineStarts(in: changed).map { $0 + start }
        // The line break that ends the last changed line starts the line below it, which is still there.
        if !isLastLine, newStarts.last == end { newStarts.removeLast() }

        var state = first > 0 ? ends[first - 1] : .normal
        var previousEnd = ends[last]
        var spent = 0
        var newTokens: [[SyntaxToken]] = []
        var newEnds: [SyntaxLineState] = []
        newTokens.reserveCapacity(newStarts.count)
        newEnds.reserveCapacity(newStarts.count)
        for (offset, lineStart) in newStarts.enumerated() {
            let lineEnd = offset + 1 < newStarts.count ? newStarts[offset + 1] : end
            guard spend(lineEnd - lineStart, of: budget, state: state, spent: &spent) else {
                newTokens.append([])
                newEnds.append(state)
                continue
            }
            newTokens.append(read(changed[(lineStart - start)..<(lineEnd - start)], line: first + offset,
                                  state: &state))
            newEnds.append(state)
        }
        let replaced = first...last
        starts.replaceSubrange(replaced, with: newStarts)
        tokens.replaceSubrange(replaced, with: newTokens)
        ends.replaceSubrange(replaced, with: newEnds)
        var next = first + newStarts.count
        if delta != 0 {
            for index in next..<starts.count { starts[index] += delta }
        }

        while next < starts.count, state != previousEnd {
            let lineEnd = next + 1 < starts.count ? starts[next + 1] : length
            guard spend(lineEnd - starts[next], of: budget, state: state, spent: &spent) else { break }
            previousEnd = ends[next]
            tokens[next] = read(units(starts[next]..<lineEnd)[...], line: next, state: &state)
            ends[next] = state
            next += 1
        }
        return start..<(next < starts.count ? starts[next] : length)
    }

    /// The characters around `offset` that share a color, and which; nil for the normal text color.
    func run(at offset: Int) -> (range: Range<Int>, kind: SyntaxTokenKind?) {
        let line = line(at: offset)
        let start = starts[line]
        var end = line + 1 < starts.count ? starts[line + 1] : max(length, offset + 1)
        var plainStart = start
        for token in tokens[line] {
            let range = (start + token.range.lowerBound)..<(start + token.range.upperBound)
            if range.contains(offset) { return (range, token.kind) }
            if range.lowerBound > offset {
                end = range.lowerBound
                break
            }
            plainStart = range.upperBound
        }
        return (plainStart..<end, nil)
    }

    /// The index of the line `offset` is on.
    private func line(at offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Takes a line of `length` from the budget. Once one doesn't fit, nothing after it does.
    private mutating func spend(_ length: Int, of budget: Int, state: SyntaxLineState, spent: inout Int) -> Bool {
        let cost = length > SyntaxHighlighter.maxLineLength + 2 && !state.readsLongLines ? 1 : length + 1
        guard spent <= budget, cost <= budget else {
            isComplete = false
            spent = .max
            return false
        }
        spent = min(spent, .max - cost) + cost
        return true
    }

    private func read(_ units: ArraySlice<UInt16>, line: Int, state: inout SyntaxLineState) -> [SyntaxToken] {
        var units = units
        if units.last == 0x0A { units.removeLast() }
        if units.last == 0x0D { units.removeLast() }
        // Too long to color, and nothing open that it could close.
        if units.count > SyntaxHighlighter.maxLineLength, !state.readsLongLines { return [] }
        let text = String(decoding: units, as: UTF16.self)
        let tokens = SyntaxHighlighter.tokenize(line: text, isFirst: line == 0, grammar: grammar, state: &state)
        if tokens.isEmpty || text.utf8.count == units.count { return tokens }
        // Past ASCII, a Character can be several UTF-16 units.
        var offsets = [0]
        offsets.reserveCapacity(units.count + 1)
        for character in text { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }
        return tokens.map {
            SyntaxToken(range: offsets[$0.range.lowerBound]..<offsets[$0.range.upperBound], kind: $0.kind)
        }
    }

    private static func lineStarts(in units: [UInt16]) -> [Int] {
        var starts = [0]
        for (index, unit) in units.enumerated() {
            if unit == 0x0A || (unit == 0x0D && (index + 1 == units.count || units[index + 1] != 0x0A)) {
                starts.append(index + 1)
            }
        }
        return starts
    }
}

/// A stretch of text that was replaced: where it was, and how long what replaced it is (UTF-16).
struct EditedSpan: Equatable, Sendable {
    var old: Range<Int>
    var newLength: Int

    var delta: Int { newLength - old.count }

    /// This edit and one made after it, as one edit.
    func followed(by next: EditedSpan) -> EditedSpan {
        let lower = min(old.lowerBound, next.old.lowerBound)
        let upper = max(old.lowerBound + newLength, next.old.upperBound)
        return EditedSpan(old: lower..<(upper - delta), newLength: upper - lower + next.delta)
    }
}
