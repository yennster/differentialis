import Foundation

enum CharDiff {
    /// Lines longer than this skip character-level diffing: the intra-line highlight isn't
    /// legible on very long lines and the quadratic-in-edit-distance search isn't worth it.
    static let maxLineLength = 2_000
}

/// Result of an intra-line diff: the changed ranges to highlight on each side, in character offsets
/// (`WordDiff`), plus a rough similarity ratio by characters.
struct CharDiffResult {
    var left: [Range<Int>]
    var right: [Range<Int>]
    var similarity: Double   // in [0, 1]
}

/// Intra-line diff. The similarity counts matching characters, so which lines pair up doesn't depend
/// on how changes are highlighted. Text in `excluded` (text filter matches) is never highlighted.
func charDiff(_ a: String, _ b: String,
              excluded: (left: [Range<Int>], right: [Range<Int>]) = ([], [])) -> CharDiffResult {
    let aChars = Array(a)
    let bChars = Array(b)

    // Long lines: skip the char diff and estimate similarity from shared prefix/suffix length so
    // the "modified vs replaced" decision still works without highlighting.
    if max(aChars.count, bChars.count) > CharDiff.maxLineLength {
        return CharDiffResult(left: [], right: [], similarity: cheapSimilarity(aChars, bChars))
    }

    // By bytes: `Character ==` treats canonically equivalent "é" and "e\u{301}" as equal, which
    // would leave an NFC/NFD-only change with nothing highlighted.
    let aExact = aChars.map(ExactCharacter.init), bExact = bChars.map(ExactCharacter.init)
    let highlights = WordDiff.highlights(aExact, bExact, excluded: excluded)
    return CharDiffResult(left: highlights.left, right: highlights.right, similarity: similarity(aExact, bExact))
}

/// Rough similarity ratio in [0, 1] based on shared characters, without working out highlights.
func similarity(_ a: String, _ b: String) -> Double {
    let aChars = Array(a), bChars = Array(b)
    if max(aChars.count, bChars.count) > CharDiff.maxLineLength { return cheapSimilarity(aChars, bChars) }
    return similarity(aChars.map(ExactCharacter.init), bChars.map(ExactCharacter.init))
}

private func similarity(_ a: [ExactCharacter], _ b: [ExactCharacter]) -> Double {
    let total = max(a.count, b.count)
    guard total > 0 else { return 1 }
    var equal = 0
    for case .equal in myersDiff(a, b) { equal += 1 }
    return Double(equal) / Double(total)
}

/// Cheap similarity estimate for lines too long to diff: common prefix + suffix over max length.
private func cheapSimilarity(_ a: [Character], _ b: [Character]) -> Double {
    if a.isEmpty && b.isEmpty { return 1 }
    let n = a.count, m = b.count
    var prefix = 0
    while prefix < n && prefix < m && a[prefix] == b[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < (n - prefix) && suffix < (m - prefix) && a[n - 1 - suffix] == b[m - 1 - suffix] { suffix += 1 }
    let shared = prefix + suffix
    let total = max(n, m)
    return total == 0 ? 1 : Double(shared) / Double(total)
}
