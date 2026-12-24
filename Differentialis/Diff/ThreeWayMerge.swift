import Foundation

enum MergeResolution: String, Hashable {
    case unchanged
    case takeLeft
    case takeRight
    case takeBoth      // both sides' lines: their shared edit, or left then right when the user picks Both
    case takeBothRightFirst // the user picked Both with Right's lines before Left's
    case takeBase      // the user kept the ancestor's lines for a changed or conflicting hunk
    case autoMerged    // a simple conflict's word-level merge: both sides' edits to the same lines
    case conflict
}

/// A contiguous region of a three-way merge.
struct MergeHunk: Identifiable, Hashable {
    let id = UUID()
    var resolution: MergeResolution
    var baseLines: [String]
    var leftLines: [String]
    var rightLines: [String]
    /// The resolved output lines (editable in the UI).
    var chosen: [String]
    /// Whether a conflict has been resolved by the user.
    var resolved: Bool
    /// For a conflict whose sides change different parts of the same lines, those lines with both
    /// sides' edits applied (`ThreeWayMerge.simpleMerge`); nil for any other hunk. Kept after the
    /// conflict is resolved, so `.autoMerged` stays on offer if another choice is made first.
    var autoMerged: [String]? = nil
    /// This one-sided edit sits right against an edit only the other side made. Both were merged,
    /// where git would report a conflict, so Review points it out until the person makes a choice
    /// there (`ThreeWayMerge.nearbyPlaces`). It never counts as a conflict.
    var hasNearbyEdit = false

    var isConflict: Bool { resolution == .conflict }
    var isChange: Bool { resolution != .unchanged }

    /// Resolve this hunk to one source's lines. Choosing Base records `.takeBase` rather than
    /// `.unchanged`, so the hunk stays a visible, re-choosable change instead of turning into
    /// context. `.unchanged` and `.conflict` are not choices and leave the hunk as it is.
    mutating func choose(_ source: MergeResolution) {
        switch source {
        case .takeLeft: chosen = leftLines
        case .takeRight: chosen = rightLines
        // Identical edits on both sides are one change, so taking Both must not duplicate it.
        case .takeBoth: chosen = ExactText.equal(leftLines, rightLines) ? leftLines : leftLines + rightLines
        case .takeBothRightFirst:
            chosen = ExactText.equal(leftLines, rightLines) ? rightLines : rightLines + leftLines
        case .takeBase: chosen = baseLines
        case .autoMerged:
            // Only a simple conflict has a word-level merge to take.
            guard let autoMerged else { return }
            chosen = autoMerged
        case .unchanged, .conflict: return
        }
        resolution = source
        resolved = true
    }
}

struct TextLineStyle: Hashable {
    var ending: String
    var finalNewline: Bool

    var label: String {
        let name: String
        switch ending {
        case "\r\n": name = "CRLF"
        case "\r": name = "CR"
        default: name = "LF"
        }
        return "\(name) · \(finalNewline ? "final newline" : "no final newline")"
    }
}

extension TextLineStyle {
    /// The line endings a merge can write, as the line-ending menu lists them.
    static let endings: [(name: String, ending: String)] = [("LF", "\n"), ("CRLF", "\r\n"), ("CR", "\r")]
}

struct MergeLineStyleDecision: Hashable {
    var selected: TextLineStyle
    var base: TextLineStyle
    var left: TextLineStyle
    var right: TextLineStyle
    var hasConflict: Bool
}

private extension MergeHunk {
    /// Context: the same lines on every side.
    static func unchanged(_ lines: [ExactText]) -> MergeHunk {
        let text = lines.map(\.text)
        return MergeHunk(resolution: .unchanged, baseLines: text, leftLines: text, rightLines: text,
                         chosen: text, resolved: true)
    }
}

enum ThreeWayMerge {
    /// One contiguous edit expressed in the common ancestor's coordinate space.
    private struct BaseChange: Hashable {
        var range: Range<Int>
        var replacement: [ExactText]
        /// The whole same-length rewrite this one-line change was split from (see `changes`), or
        /// `range` itself. Not part of equality: the same one-line edit is the same change whether
        /// or not its side also rewrote the lines next to it.
        var block: Range<Int>

        init(range: Range<Int>, replacement: [ExactText], block: Range<Int>? = nil) {
            self.range = range
            self.replacement = replacement
            self.block = block ?? range
        }

        static func == (lhs: BaseChange, rhs: BaseChange) -> Bool {
            lhs.range == rhs.range && lhs.replacement == rhs.replacement
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(range)
            hasher.combine(replacement)
        }
    }

    /// Produce merge hunks from a common ancestor (`base`) and two edited versions.
    static func merge(base: String, left: String, right: String) -> [MergeHunk] {
        // Distinguish a 0-byte empty side ([]) from a 1-line newline ("\n" -> [""]), so choosing
        // an empty base or side writes 0 bytes even when another side carries a final newline.
        // Lines compare by bytes: canonically equivalent NFC and NFD text is still an edit.
        let b = base.isEmpty ? [] : LineDiff.split(base).map(ExactText.init)
        let l = left.isEmpty ? [] : LineDiff.split(left).map(ExactText.init)
        let r = right.isEmpty ? [] : LineDiff.split(right).map(ExactText.init)

        let leftMatch = equalMatches(myersDiff(b, l))
        let rightMatch = equalMatches(myersDiff(b, r))
        let stable = Set(leftMatch.keys).intersection(rightMatch.keys).sorted()

        var hunks: [MergeHunk] = []
        var unchanged: [ExactText] = []
        var prevB = -1, prevL = -1, prevR = -1

        func flushUnchanged() {
            guard !unchanged.isEmpty else { return }
            hunks.append(.unchanged(unchanged))
            unchanged = []
        }

        func classify(_ baseSlice: [ExactText], _ leftSlice: [ExactText], _ rightSlice: [ExactText]) {
            if baseSlice.isEmpty && leftSlice.isEmpty && rightSlice.isEmpty { return }
            flushUnchanged()
            let leftChanged = leftSlice != baseSlice
            let rightChanged = rightSlice != baseSlice
            let resolution: MergeResolution
            let chosen: [ExactText]
            var resolved = true
            if !leftChanged && !rightChanged {
                resolution = .unchanged; chosen = baseSlice
            } else if leftChanged && !rightChanged {
                resolution = .takeLeft; chosen = leftSlice
            } else if !leftChanged && rightChanged {
                resolution = .takeRight; chosen = rightSlice
            } else if leftSlice == rightSlice {
                resolution = .takeBoth; chosen = leftSlice
            } else if let compatible = compatibleHunks(base: baseSlice, left: leftSlice, right: rightSlice) {
                // There was no common stable anchor inside this region, but the edits themselves
                // touch disjoint base ranges (or are exactly the same). Apply both rather than
                // turning adjacent independent edits into a false conflict.
                hunks.append(contentsOf: compatible)
                return
            } else {
                resolution = .conflict; chosen = leftSlice; resolved = false
            }
            let baseLines = baseSlice.map(\.text), leftLines = leftSlice.map(\.text)
            let rightLines = rightSlice.map(\.text)
            // Offered, never applied: the person opts in with Resolve Simple Conflicts.
            let autoMerged = resolution == .conflict
                ? simpleMerge(base: baseLines, left: leftLines, right: rightLines) : nil
            hunks.append(MergeHunk(resolution: resolution,
                                   baseLines: baseLines, leftLines: leftLines, rightLines: rightLines,
                                   chosen: chosen.map(\.text), resolved: resolved,
                                   autoMerged: autoMerged))
        }

        for sb in stable {
            let sl = leftMatch[sb]!
            let sr = rightMatch[sb]!
            classify(Array(b[(prevB + 1)..<sb]),
                     Array(l[(prevL + 1)..<sl]),
                     Array(r[(prevR + 1)..<sr]))
            unchanged.append(b[sb])
            prevB = sb; prevL = sl; prevR = sr
        }
        classify(Array(b[(prevB + 1)..<b.count]),
                 Array(l[(prevL + 1)..<l.count]),
                 Array(r[(prevR + 1)..<r.count]))
        flushUnchanged()
        return hunks
    }

    /// The merged output. `lineEnding` and `finalNewline` let callers reproduce the source file's
    /// exact terminator style instead of always emitting LF with no trailing newline (which
    /// rewrites every line of a CRLF file and drops the final newline). Unresolved conflicts are
    /// written as standard git-style `<<<<<<< / ======= / >>>>>>>` markers so nothing is silently
    /// dropped; pass `markConflicts: false` only when conflicts are known to be resolved.
    /// `labels` name the two sides after the markers, as git names its branches
    /// (`<<<<<<< Ours`, `>>>>>>> Theirs`); see `conflictMarkerLabels`.
    static func mergedText(_ hunks: [MergeHunk],
                           lineEnding: String = "\n",
                           finalNewline: Bool = false,
                           markConflicts: Bool = true,
                           labels: (left: String, right: String) = ("left", "right")) -> String {
        var lines: [String] = []
        for hunk in hunks {
            if markConflicts, hunk.isConflict, !hunk.resolved {
                lines.append("<<<<<<< \(labels.left)")
                lines.append(contentsOf: hunk.leftLines)
                lines.append("=======")
                lines.append(contentsOf: hunk.rightLines)
                lines.append(">>>>>>> \(labels.right)")
            } else {
                lines.append(contentsOf: hunk.chosen)
            }
        }
        let body = lines.joined(separator: lineEnding)
        // `lines == [""]` represents a file containing exactly one newline. Its joined body is
        // empty, but it still needs the terminator. An actually empty merge has no lines at all.
        return finalNewline && !lines.isEmpty ? body + lineEnding : body
    }

    /// `text` with every terminator (CRLF, CR, or LF) rewritten as `ending`, so a hand-edited
    /// result saves with one consistent line style. With `finalNewline`, non-empty text that
    /// doesn't end in a terminator gets one; an existing trailing terminator is never removed,
    /// since that would delete a line the user typed.
    static func normalizingLineEndings(_ text: String, to ending: String,
                                       finalNewline: Bool) -> String {
        let terminator = ending.unicodeScalars
        var output = String.UnicodeScalarView()
        var afterCR = false
        var endsWithTerminator = false
        // Scalars, not Characters: Swift treats "\r\n" as a single Character.
        for scalar in text.unicodeScalars {
            if afterCR {
                afterCR = false
                // The LF half of a CRLF; its terminator was already written for the CR.
                if scalar == "\n" { continue }
            }
            switch scalar {
            case "\r":
                output.append(contentsOf: terminator)
                afterCR = true
                endsWithTerminator = true
            case "\n":
                output.append(contentsOf: terminator)
                endsWithTerminator = true
            default:
                output.append(scalar)
                endsWithTerminator = false
            }
        }
        if finalNewline && !output.isEmpty && !endsWithTerminator {
            output.append(contentsOf: terminator)
        }
        return String(output)
    }

    /// Labels for the `<<<<<<<` and `>>>>>>>` markers, from the two sides' names. Each is one line
    /// (any run of whitespace, line breaks included, becomes a single space, so a label can't end
    /// the marker line early or start a new one), falls back to `left`/`right` when nothing is left,
    /// and when both read the same, each gets its side added so the markers still tell them
    /// apart.
    static func conflictMarkerLabels(left: String, right: String) -> (left: String, right: String) {
        func clean(_ name: String, fallback: String) -> String {
            let words = name.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            return words.isEmpty ? fallback : words.joined(separator: " ")
        }
        let left = clean(left, fallback: "left"), right = clean(right, fallback: "right")
        // Canonical equality on purpose: these are for people to read, and NFC and NFD spellings of
        // one name look the same.
        guard left == right else { return (left, right) }
        return ("\(left) (left)", "\(right) (right)")
    }

    static func conflictCount(_ hunks: [MergeHunk]) -> Int {
        hunks.filter { $0.isConflict && !$0.resolved }.count
    }

    /// The dominant line terminator of `text` and whether it ends with a newline, so merged output
    /// can round-trip the original file's style.
    static func lineStyle(of text: String) -> TextLineStyle {
        var crlfCount = 0
        var crCount = 0
        var lfCount = 0
        var pendingCR = false

        // Count terminators without counting the LF half of CRLF twice. Streaming the scalars keeps
        // this bounded for large files and also handles Swift's single-Character CRLF grapheme.
        for scalar in text.unicodeScalars {
            if pendingCR {
                if scalar.value == 0x0A {
                    crlfCount += 1
                    pendingCR = false
                    continue
                }
                crCount += 1
                pendingCR = false
            }
            if scalar.value == 0x0D {
                pendingCR = true
            } else if scalar.value == 0x0A {
                lfCount += 1
            }
        }
        if pendingCR { crCount += 1 }

        let dominant = max(crlfCount, crCount, lfCount)
        let ending: String
        if dominant == 0 { ending = "\n" }
        else if crlfCount == dominant { ending = "\r\n" }
        else if crCount == dominant { ending = "\r" }
        else { ending = "\n" }
        // Check unicode scalars, not graphemes: Swift treats "\r\n" as one Character, so
        // hasSuffix("\n") is false on a CRLF file even though it ends with a newline.
        let last = text.unicodeScalars.last
        let finalNewline = last == "\n" || last == "\r"
        return TextLineStyle(ending: ending, finalNewline: finalNewline)
    }

    /// Merge the file-wide line-ending style with the same three-way rules as content. A style
    /// changed on only one side wins; matching changes deduplicate. When both sides choose
    /// different styles, keep the left style as a preview but require an explicit UI resolution.
    static func lineStyleDecision(base: String, left: String, right: String) -> MergeLineStyleDecision {
        let baseStyle = lineStyle(of: base)
        let leftStyle = lineStyle(of: left)
        let rightStyle = lineStyle(of: right)

        let selected: TextLineStyle
        let conflict: Bool
        if leftStyle == rightStyle {
            selected = leftStyle
            conflict = false
        } else if leftStyle == baseStyle {
            selected = rightStyle
            conflict = false
        } else if rightStyle == baseStyle {
            selected = leftStyle
            conflict = false
        } else {
            selected = leftStyle
            conflict = true
        }
        return MergeLineStyleDecision(selected: selected, base: baseStyle,
                                      left: leftStyle, right: rightStyle,
                                      hasConflict: conflict)
    }

    /// If both sides' edits are compatible, return independently resolved hunks; otherwise return
    /// nil. Empty ranges are insertions. An insertion exactly at an edited range's boundary is
    /// independent, while one inside that range overlaps it.
    private static func compatibleHunks(base: [ExactText], left: [ExactText], right: [ExactText]) -> [MergeHunk]? {
        let leftChanges = changes(from: base, to: left)
        let rightChanges = changes(from: base, to: right)

        // A same-length rewrite is split into one-line changes, so an insertion between two of
        // its lines touches none of them. It still lands inside a block the other side rewrote as
        // a whole, which is a conflict, not two independent edits. The block is Myers' whole
        // replacement run, so when Myers falls back to one block replacement for over-budget
        // inputs, an insertion anywhere inside that span conflicts too: the safe direction.
        func insertsInsideBlock(_ insertions: [BaseChange], _ edits: [BaseChange]) -> Bool {
            let blocks = Set(edits.map(\.block).filter { $0.count > 1 })
            return insertions.contains { change in
                change.range.isEmpty && blocks.contains {
                    change.range.lowerBound > $0.lowerBound && change.range.lowerBound < $0.upperBound
                }
            }
        }
        if insertsInsideBlock(leftChanges, rightChanges) || insertsInsideBlock(rightChanges, leftChanges) {
            return nil
        }

        // Changes on either individual side are ordered and non-overlapping, so a two-pointer scan
        // is enough to find every cross-side overlap without a quadratic all-pairs comparison.
        var li = 0
        var ri = 0
        while li < leftChanges.count && ri < rightChanges.count {
            let l = leftChanges[li]
            let r = rightChanges[ri]
            if overlaps(l.range, r.range) {
                guard l == r else { return nil }
                li += 1
                ri += 1
            } else if l.range.upperBound <= r.range.lowerBound {
                li += 1
            } else if r.range.upperBound <= l.range.lowerBound {
                ri += 1
            } else {
                // Defensive fallback: every non-overlap should have a strict ordering above.
                return nil
            }
        }

        var all = leftChanges.map { ($0, MergeResolution.takeLeft) }
        var indices = Dictionary(uniqueKeysWithValues: leftChanges.enumerated().map { ($1, $0) })
        for change in rightChanges {
            if let index = indices[change] {
                all[index].1 = .takeBoth
            } else {
                indices[change] = all.count
                all.append((change, .takeRight))
            }
        }
        all.sort {
            if $0.0.range.lowerBound != $1.0.range.lowerBound {
                return $0.0.range.lowerBound < $1.0.range.lowerBound
            }
            if $0.0.range.isEmpty != $1.0.range.isEmpty {
                return $0.0.range.isEmpty   // insertion before an edit starting at the same boundary
            }
            return $0.0.range.upperBound < $1.0.range.upperBound
        }

        var hunks: [MergeHunk] = []
        var cursor = 0
        for (change, resolution) in all {
            guard change.range.lowerBound >= cursor else { return nil }
            if cursor < change.range.lowerBound {
                hunks.append(.unchanged(Array(base[cursor..<change.range.lowerBound])))
            }

            let original = base[change.range].map(\.text)
            let replacement = change.replacement.map(\.text)
            let leftLines = resolution == .takeRight ? original : replacement
            let rightLines = resolution == .takeLeft ? original : replacement
            hunks.append(MergeHunk(resolution: resolution,
                                   baseLines: original, leftLines: leftLines, rightLines: rightLines,
                                   chosen: replacement, resolved: true))
            cursor = change.range.upperBound
        }
        if cursor < base.count {
            hunks.append(.unchanged(Array(base[cursor..<base.count])))
        }
        markNearbyEdits(in: &hunks)
        return hunks
    }

    /// Sets `hasNearbyEdit` on each Left and Right edit with no unchanged line between them. An edit
    /// both sides made between the two doesn't separate them; next to only one side's edits it
    /// marks nothing, since that side already saw the lines together.
    private static func markNearbyEdits(in hunks: inout [MergeHunk]) {
        var previous: Int?
        for index in hunks.indices {
            switch hunks[index].resolution {
            case .takeLeft, .takeRight:
                if let previous, hunks[previous].resolution != hunks[index].resolution {
                    hunks[previous].hasNearbyEdit = true
                    hunks[index].hasNearbyEdit = true
                }
                previous = index
            case .takeBoth: break
            default: previous = nil
            }
        }
    }

    /// Each place where both sides edited nearby lines: runs of marked hunks (`hasNearbyEdit`),
    /// together with shared edits between them.
    static func nearbyPlaces(in hunks: [MergeHunk]) -> [ClosedRange<Int>] {
        var places: [ClosedRange<Int>] = []
        var joins = false
        for (index, hunk) in hunks.enumerated() {
            if hunk.hasNearbyEdit {
                if joins, let last = places.last {
                    places[places.count - 1] = last.lowerBound...index
                } else {
                    places.append(index...index)
                }
                joins = true
            } else if hunk.resolution != .takeBoth {
                joins = false
            }
        }
        return places
    }

    /// Convert a Myers edit script into replacement ranges in base coordinates. With `splitting`,
    /// same-length multi-line replacements become one-line changes that remember their `block`.
    private static func changes(from base: [ExactText], to edited: [ExactText],
                                splitting: Bool = true) -> [BaseChange] {
        var result: [BaseChange] = []
        var baseCursor = 0
        var editedCursor = 0
        var changeBaseStart: Int?
        var changeEditedStart: Int?

        func beginChange() {
            guard changeBaseStart == nil else { return }
            changeBaseStart = baseCursor
            changeEditedStart = editedCursor
        }

        func flushChange() {
            guard let baseStart = changeBaseStart, let editedStart = changeEditedStart else { return }
            let range = baseStart..<baseCursor
            let replacement = Array(edited[editedStart..<editedCursor])
            if splitting, range.count == replacement.count, range.count > 1 {
                // Myers has no stable anchor inside a run where every adjacent line changed, so it
                // reports the whole run as one replacement. Split same-length replacements into
                // line-sized edits; this lets a change shared by both sides coexist with an
                // additional adjacent change made on only one side.
                for offset in 0..<range.count {
                    let index = range.lowerBound + offset
                    guard base[index] != replacement[offset] else { continue }
                    result.append(BaseChange(range: index..<(index + 1),
                                             replacement: [replacement[offset]], block: range))
                }
            } else {
                result.append(BaseChange(range: range, replacement: replacement))
            }
            changeBaseStart = nil
            changeEditedStart = nil
        }

        for edit in myersDiff(base, edited) {
            switch edit {
            case let .equal(baseIndex, editedIndex):
                flushChange()
                baseCursor = baseIndex + 1
                editedCursor = editedIndex + 1
            case let .delete(baseIndex):
                beginChange()
                baseCursor = baseIndex + 1
            case let .insert(editedIndex):
                beginChange()
                editedCursor = editedIndex + 1
            }
        }
        flushChange()
        return result
    }

    // MARK: - Simple conflicts

    /// The longest line, in UTF-8 bytes on any side, that a simple-conflict merge tokenizes. Every
    /// conflict is tried on each load, before anyone asks, so this keeps a line's token diffs small.
    static let simpleMergeMaxLineBytes = 2_000

    /// A conflict's lines with both sides' edits applied, when every side has the same number of
    /// lines and, line by line, Left and Right change different words: the conflicts JetBrains
    /// calls simple. Nil when any line can't be merged that way, so a hunk is offered whole or not
    /// at all. Equality is by UTF-8 bytes, like the line merge.
    static func simpleMerge(base: [String], left: [String], right: [String]) -> [String]? {
        guard !base.isEmpty, base.count == left.count, base.count == right.count else { return nil }
        // Lines pair by index only when each side edited them in place. A side that deleted one
        // line and added another keeps its count but matches a base line at another index; pairing
        // by index would then move the other side's edit onto a line it never touched.
        func editedInPlace(_ side: [String]) -> Bool {
            myersDiff(base.map(ExactText.init), side.map(ExactText.init)).allSatisfy {
                if case let .equal(i, j) = $0 { return i == j }
                return true
            }
        }
        guard editedInPlace(left), editedInPlace(right) else { return nil }
        var merged: [String] = []
        merged.reserveCapacity(base.count)
        for index in base.indices {
            guard let line = simpleMergeLine(base: base[index], left: left[index], right: right[index])
            else { return nil }
            merged.append(line)
        }
        return merged
    }

    /// One line of `simpleMerge`: a three-way merge of its words. Each side's edits are runs of
    /// words, spaces, and punctuation replaced in the base line; they combine only when every edit
    /// on one side is separated from every edit on the other by at least one token neither side
    /// touched. Edits that touch or overlap, including two insertions at the same place, are a
    /// real conflict, unless both sides made exactly the same edit.
    static func simpleMergeLine(base: String, left: String, right: String) -> String? {
        if left.hasSameBytes(as: base) { return right }
        if right.hasSameBytes(as: base) || left.hasSameBytes(as: right) { return left }
        guard base.utf8.count <= simpleMergeMaxLineBytes, left.utf8.count <= simpleMergeMaxLineBytes,
              right.utf8.count <= simpleMergeMaxLineBytes else { return nil }
        let b = tokens(base), l = tokens(left), r = tokens(right)
        // Unsplit: a run of rewritten tokens is one edit, so nothing from the other side can land
        // between two of its tokens. Myers' over-budget fallback is one large edit, which overlaps:
        // the safe direction.
        let leftChanges = changes(from: b, to: l, splitting: false)
        let rightChanges = changes(from: b, to: r, splitting: false)

        func separated(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
            a.upperBound < b.lowerBound || b.upperBound < a.lowerBound
        }
        var combined: [BaseChange] = []
        var li = 0, ri = 0
        while li < leftChanges.count || ri < rightChanges.count {
            guard li < leftChanges.count else { combined.append(rightChanges[ri]); ri += 1; continue }
            guard ri < rightChanges.count else { combined.append(leftChanges[li]); li += 1; continue }
            let x = leftChanges[li], y = rightChanges[ri]
            if x == y {
                combined.append(x); li += 1; ri += 1
            } else if !separated(x.range, y.range) {
                return nil
            } else if x.range.upperBound < y.range.lowerBound {
                combined.append(x); li += 1
            } else {
                combined.append(y); ri += 1
            }
        }

        var output = ""
        var cursor = 0
        for change in combined {
            // Each side's own edits are ordered and disjoint; separation keeps the sides apart.
            guard change.range.lowerBound >= cursor else { return nil }
            for token in b[cursor..<change.range.lowerBound] { output += token.text }
            for token in change.replacement { output += token.text }
            cursor = change.range.upperBound
        }
        for token in b[cursor...] { output += token.text }
        return output
    }

    /// A line split into runs of word characters (letters, digits, `_`), runs of whitespace, and
    /// single punctuation or symbol characters. Joining the tokens gives back the line's exact bytes.
    static func tokens(_ line: String) -> [ExactText] {
        enum Kind { case word, space, other }
        func kind(_ character: Character) -> Kind {
            if character.isLetter || character.isNumber || character == "_" { return .word }
            return character.isWhitespace ? .space : .other
        }
        var result: [ExactText] = []
        var current = ""
        var currentKind = Kind.other
        for character in line {
            let next = kind(character)
            if !current.isEmpty, next == currentKind, next != .other {
                current.append(character)
            } else {
                if !current.isEmpty { result.append(ExactText(current)) }
                current = String(character)
                currentKind = next
            }
        }
        if !current.isEmpty { result.append(ExactText(current)) }
        return result
    }

    private static func overlaps(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
        if a.isEmpty && b.isEmpty { return a.lowerBound == b.lowerBound }
        if a.isEmpty { return a.lowerBound > b.lowerBound && a.lowerBound < b.upperBound }
        if b.isEmpty { return b.lowerBound > a.lowerBound && b.lowerBound < a.upperBound }
        return a.lowerBound < b.upperBound && b.lowerBound < a.upperBound
    }

    private static func equalMatches(_ edits: [Edit]) -> [Int: Int] {
        var map: [Int: Int] = [:]
        for case let .equal(i, j) in edits { map[i] = j }
        return map
    }
}

/// Where one hunk's lines land in the generated Result (`ThreeWayMerge.mergedText` with conflict
/// markers), as 1-based line numbers, so Review can number its lines the way Result and Go to
/// Line do.
struct MergeResultLines: Hashable {
    /// The hunk's first output line. For an unresolved conflict this is its `<<<<<<<` marker.
    var start: Int
    /// The first Left line of an unresolved conflict (just after the `<<<<<<<` marker).
    var left: Int
    /// The first Right line of an unresolved conflict (just after the `=======` marker).
    var right: Int
    /// How many Result lines the hunk occupies, markers included.
    var count: Int
}

/// Changed characters between the two sides of a conflict, by 0-based line index within each
/// side. Ranges are `Character` offsets, the same coordinates as `DiffRow` highlights.
struct MergeConflictHighlights: Hashable {
    var left: [Int: [Range<Int>]] = [:]
    var right: [Int: [Range<Int>]] = [:]
    /// With Show Base on, each side's own edit: Left's lines against Base's, Right's against
    /// Base's, and the Base characters either side changed. Empty when Base is (add/add): every
    /// line would be new, so Left against Right says more.
    var leftFromBase: [Int: [Range<Int>]] = [:]
    var rightFromBase: [Int: [Range<Int>]] = [:]
    var base: [Int: [Range<Int>]] = [:]

    var isEmpty: Bool {
        left.isEmpty && right.isEmpty && leftFromBase.isEmpty && rightFromBase.isEmpty && base.isEmpty
    }
}

extension ThreeWayMerge {
    /// The Result line numbers of every hunk, in order, matching `mergedText` with markers.
    static func resultLines(_ hunks: [MergeHunk]) -> [MergeResultLines] {
        var next = 1
        return hunks.map { hunk in
            let lines: MergeResultLines
            if hunk.isConflict && !hunk.resolved {
                // <<<<<<< · left lines · ======= · right lines · >>>>>>>
                lines = MergeResultLines(start: next, left: next + 1,
                                         right: next + 2 + hunk.leftLines.count,
                                         count: hunk.leftLines.count + hunk.rightLines.count + 3)
            } else {
                lines = MergeResultLines(start: next, left: next, right: next, count: hunk.chosen.count)
            }
            next += lines.count
            return lines
        }
    }

    /// What differs between a conflict's Left and Right lines. Lines are aligned as the text diff
    /// aligns them: a similar pair highlights only its changed characters, and a line with no
    /// counterpart on the other side is highlighted whole.
    static func conflictHighlights(left: [String], right: [String]) -> MergeConflictHighlights {
        let (left, right) = changedCharacters(left, right)
        return MergeConflictHighlights(left: left, right: right)
    }

    /// What differs between a conflict's sides, Left and Right each against Base as well as
    /// against each other. Base's highlights are the characters either side changed, merged.
    static func conflictHighlights(base: [String], left: [String], right: [String]) -> MergeConflictHighlights {
        var result = conflictHighlights(left: left, right: right)
        guard !base.isEmpty else { return result }
        let (baseByLeft, leftFromBase) = changedCharacters(base, left)
        let (baseByRight, rightFromBase) = changedCharacters(base, right)
        result.leftFromBase = leftFromBase
        result.rightFromBase = rightFromBase
        result.base = baseByLeft.merging(baseByRight) { coalesced($0 + $1) }
        return result
    }

    /// Changed characters between two runs of lines, by 0-based line index within each.
    private static func changedCharacters(_ a: [String], _ b: [String])
        -> (a: [Int: [Range<Int>]], b: [Int: [Range<Int>]]) {
        var resultA: [Int: [Range<Int>]] = [:], resultB: [Int: [Range<Int>]] = [:]
        guard !a.isEmpty || !b.isEmpty else { return (resultA, resultB) }
        // Lines from `LineDiff.split` never hold a terminator, so joining with LF and splitting
        // again gives back the same lines, except that one trailing blank line is dropped. That
        // is harmless: a blank line has nothing to highlight and every earlier line keeps its
        // index. An empty side is absent, not one blank line.
        let rows = LineDiff.rows(a.joined(separator: "\n"), b.joined(separator: "\n"),
                                 options: LineMatchOptions(),
                                 leftAbsent: a.isEmpty, rightAbsent: b.isEmpty)
        for row in rows {
            switch row.kind {
            case .equal:
                continue
            case .modified:
                if let number = row.leftNumber, !row.leftHighlights.isEmpty {
                    resultA[number - 1] = row.leftHighlights
                }
                if let number = row.rightNumber, !row.rightHighlights.isEmpty {
                    resultB[number - 1] = row.rightHighlights
                }
            case .deleted:
                if let number = row.leftNumber, let text = row.leftText, !text.isEmpty {
                    resultA[number - 1] = [0..<text.count]
                }
            case .inserted:
                if let number = row.rightNumber, let text = row.rightText, !text.isEmpty {
                    resultB[number - 1] = [0..<text.count]
                }
            }
        }
        return (resultA, resultB)
    }

    /// Ranges sorted and merged where they overlap or touch.
    static func coalesced(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// Highlights for every conflict in a freshly merged `hunks`, by hunk id. Call it before any
    /// choice is made: a resolved conflict no longer says it was one, and undo can bring its card
    /// back. Hunks that merged cleanly have no Left/Right card and get none. `againstBase` adds each
    /// side against Base (Show Base), which costs two more diffs per conflict, so it's only asked for
    /// while Show Base is on.
    static func conflictHighlights(for hunks: [MergeHunk], againstBase: Bool = false) -> [UUID: MergeConflictHighlights] {
        conflictHighlights(forConflicts: hunks.filter(\.isConflict), againstBase: againstBase)
    }

    /// Highlights for hunks that were conflicts when the merge loaded, whether or not they have been
    /// resolved since (undo can bring the card back), by hunk id.
    static func conflictHighlights(forConflicts hunks: [MergeHunk],
                                   againstBase: Bool) -> [UUID: MergeConflictHighlights] {
        var result: [UUID: MergeConflictHighlights] = [:]
        for hunk in hunks {
            let highlights = againstBase
                ? conflictHighlights(base: hunk.baseLines, left: hunk.leftLines, right: hunk.rightLines)
                : conflictHighlights(left: hunk.leftLines, right: hunk.rightLines)
            if !highlights.isEmpty { result[hunk.id] = highlights }
        }
        return result
    }
}
