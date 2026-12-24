import Foundation

/// Syntax tokens for a merge's hunks, by hunk id. Each side is tokenized as the whole file it is,
/// so a comment or string that starts in one hunk still colors the next. The tokens are made once per
/// load: taking the side of a conflict that doesn't open such a comment leaves the lines after it
/// colored as they were, and an edit inside a comment that only the other side opened looks like code.
struct MergeSyntax: Sendable {
    private struct Lines: Sendable {
        var left: [[SyntaxToken]]
        var base: [[SyntaxToken]]
        var right: [[SyntaxToken]]
        var autoMerged: [[SyntaxToken]] = []
    }

    private var hunks: [UUID: Lines] = [:]

    /// The languages of a merge's sides. A side that names none borrows another's.
    struct Languages: Hashable, Sendable {
        let left, base, right: SyntaxLanguage

        /// Nil when no side names a language, and neither does `fallback` (the output file's).
        init?(left: SyntaxLanguage?, base: SyntaxLanguage?, right: SyntaxLanguage?, fallback: SyntaxLanguage?) {
            guard let any = left ?? right ?? base ?? fallback else { return nil }
            self.left = left ?? any
            self.base = base ?? any
            self.right = right ?? any
        }
    }

    /// Nil when a side is too large to highlight. Choices already made in `hunks` don't matter.
    init?(hunks: [MergeHunk], languages: Languages) {
        func tokens(_ language: SyntaxLanguage, _ lines: (MergeHunk) -> [String]) -> [ArraySlice<[SyntaxToken]>]? {
            let parts = hunks.map(lines)
            let size = parts.reduce(0) { $0 + $1.reduce(0) { $0 + $1.utf8.count + 1 } }
            guard size <= SyntaxHighlighter.maxTextLength else { return nil }
            var rest = SyntaxHighlighter.tokenize(lines: parts.flatMap { $0 }, language: language)[...]
            return parts.map { part in
                defer { rest = rest.dropFirst(part.count) }
                return rest.prefix(part.count)
            }
        }
        guard let left = tokens(languages.left, \.leftLines), let base = tokens(languages.base, \.baseLines),
              let right = tokens(languages.right, \.rightLines) else { return nil }
        for (index, hunk) in hunks.enumerated() {
            self.hunks[hunk.id] = Lines(left: Array(left[index]), base: Array(base[index]), right: Array(right[index]))
        }
        // A word-level merge is in neither side: read it in its place in Left.
        if hunks.contains(where: { $0.autoMerged != nil }),
           let merged = tokens(languages.left, { $0.autoMerged ?? $0.leftLines }) {
            for (index, hunk) in hunks.enumerated() where hunk.autoMerged != nil {
                self.hunks[hunk.id]?.autoMerged = Array(merged[index])
            }
        }
    }

    /// Tokens for a line (0-based) of one part of `hunk`; empty when there are none.
    func tokens(for hunk: MergeHunk, part: MergeSearchPart, line: Int) -> [SyntaxToken] {
        guard let lines = hunks[hunk.id] else { return [] }
        /// The line in `first` with `second` after it, without joining them for every line drawn.
        func pick(_ first: [[SyntaxToken]], _ second: [[SyntaxToken]] = []) -> [SyntaxToken] {
            if first.indices.contains(line) { return first[line] }
            return second.indices.contains(line - first.count) ? second[line - first.count] : []
        }
        switch part {
        case .left: return pick(lines.left)
        case .base: return pick(lines.base)
        case .right: return pick(lines.right)
        case .chosen:
            switch hunk.resolution {
            case .unchanged:
                // Where only Right's edit above colors this line differently (it opened a comment),
                // follow Right. That's what the merge has, unless a conflict took another side.
                let left = pick(lines.left)
                return left == pick(lines.base) ? pick(lines.right) : left
            case .takeLeft, .conflict: return pick(lines.left)
            case .takeRight: return pick(lines.right)
            case .takeBase: return pick(lines.base)
            case .autoMerged: return pick(lines.autoMerged)
            // Both takes sides that are the same once, which is as many lines as the first.
            case .takeBoth: return pick(lines.left, lines.right)
            case .takeBothRightFirst: return pick(lines.right, lines.left)
            }
        }
    }
}
