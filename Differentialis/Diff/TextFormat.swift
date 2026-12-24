import Foundation

/// Any remaining `<<<<<<<` or `>>>>>>>` conflict marker at column 0 (exact 7-char marker or
/// followed by a space label, matching git's marker syntax). A standalone `=======` line is
/// intentionally ignored because it is ordinary content in Markdown and reStructuredText.
func containsConflictMarkers(_ text: String) -> Bool {
    text.components(separatedBy: .newlines).contains { line in
        line == "<<<<<<<" || line.hasPrefix("<<<<<<< ")
            || line == ">>>>>>>" || line.hasPrefix(">>>>>>> ")
    }
}

/// How the two texts' line endings and final newlines differ, in words for the format banner.
func textFormatDifferences(_ a: String, _ b: String,
                           leftAbsent: Bool = false, rightAbsent: Bool = false) -> [String] {
    if leftAbsent || rightAbsent { return [] }
    let aStyle = ThreeWayMerge.lineStyle(of: a)
    let bStyle = ThreeWayMerge.lineStyle(of: b)
    var differences: [String] = []

    var aEndings = lineEndingSequence(in: a)
    var bEndings = lineEndingSequence(in: b)
    // A missing final newline is reported separately. Remove that one unmatched terminator before
    // comparing styles so the UI does not describe the same difference twice.
    if aStyle.finalNewline != bStyle.finalNewline {
        if aStyle.finalNewline { aEndings.removeLast() }
        if bStyle.finalNewline { bEndings.removeLast() }
    }
    let aKinds = Set(aEndings)
    let bKinds = Set(bEndings)
    // Files that use one ending throughout can still differ in how many lines they have (blank lines
    // or filtered text being ignored); that isn't a difference in line endings.
    if aEndings != bEndings, aKinds.union(bKinds).count > 1 {
        if aKinds.count == 1, bKinds.count == 1,
           let aEnding = aKinds.first, let bEnding = bKinds.first {
            differences.append("Line endings: A uses \(lineEndingName(aEnding)); B uses \(lineEndingName(bEnding)).")
        } else {
            differences.append("Line ending sequences differ between A and B.")
        }
    }
    if aStyle.finalNewline != bStyle.finalNewline {
        differences.append(aStyle.finalNewline
                           ? "A has a final newline; B does not."
                           : "B has a final newline; A does not.")
    }
    return differences
}

private func lineEndingSequence(in text: String) -> [String] {
    var result: [String] = []
    var pendingCR = false
    for scalar in text.unicodeScalars {
        if pendingCR {
            if scalar.value == 0x0A {
                result.append("\r\n")
                pendingCR = false
                continue
            }
            result.append("\r")
            pendingCR = false
        }
        if scalar.value == 0x0D {
            pendingCR = true
        } else if scalar.value == 0x0A {
            result.append("\n")
        }
    }
    if pendingCR { result.append("\r") }
    return result
}

private func lineEndingName(_ ending: String) -> String {
    switch ending {
    case "\r\n": return "CRLF"
    case "\r": return "CR"
    default: return "LF"
    }
}
