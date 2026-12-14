import Foundation

enum MergeResolution: String, Hashable {
    case unchanged
    case takeLeft
    case takeRight
    case takeBoth      // both sides' lines: their shared edit, or left then right when the user picks Both
    case takeBothRightFirst // the user picked Both with Right's lines before Left's
    case takeBase      // the user kept the ancestor's lines for a changed or conflicting hunk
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
            hunks.append(MergeHunk(resolution: resolution,
                                   baseLines: baseSlice.map(\.text), leftLines: leftSlice.map(\.text),
                                   rightLines: rightSlice.map(\.text),
                                   chosen: chosen.map(\.text), resolved: resolved))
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
        return hunks
    }

    /// Convert a Myers edit script into replacement ranges in base coordinates.
    private static func changes(from base: [ExactText], to edited: [ExactText]) -> [BaseChange] {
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
            if range.count == replacement.count, range.count > 1 {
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

    var isEmpty: Bool { left.isEmpty && right.isEmpty }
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
        var result = MergeConflictHighlights()
        guard !left.isEmpty || !right.isEmpty else { return result }
        // Lines from `LineDiff.split` never hold a terminator, so joining with LF and splitting
        // again gives back the same lines, except that one trailing blank line is dropped. That
        // is harmless: a blank line has nothing to highlight and every earlier line keeps its
        // index. An empty side is absent, not one blank line.
        let rows = LineDiff.rows(left.joined(separator: "\n"), right.joined(separator: "\n"),
                                 options: LineMatchOptions(),
                                 leftAbsent: left.isEmpty, rightAbsent: right.isEmpty)
        for row in rows {
            switch row.kind {
            case .equal:
                continue
            case .modified:
                if let number = row.leftNumber, !row.leftHighlights.isEmpty {
                    result.left[number - 1] = row.leftHighlights
                }
                if let number = row.rightNumber, !row.rightHighlights.isEmpty {
                    result.right[number - 1] = row.rightHighlights
                }
            case .deleted:
                if let number = row.leftNumber, let text = row.leftText, !text.isEmpty {
                    result.left[number - 1] = [0..<text.count]
                }
            case .inserted:
                if let number = row.rightNumber, let text = row.rightText, !text.isEmpty {
                    result.right[number - 1] = [0..<text.count]
                }
            }
        }
        return result
    }

    /// Highlights for every conflict in a freshly merged `hunks`, by hunk id. Call it before any
    /// choice is made: a resolved conflict no longer says it was one, and undo can bring its card
    /// back. Hunks that merged cleanly have no Left/Right card and get none.
    static func conflictHighlights(for hunks: [MergeHunk]) -> [UUID: MergeConflictHighlights] {
        var result: [UUID: MergeConflictHighlights] = [:]
        for hunk in hunks where hunk.isConflict {
            let highlights = conflictHighlights(left: hunk.leftLines, right: hunk.rightLines)
            if !highlights.isEmpty { result[hunk.id] = highlights }
        }
        return result
    }
}
