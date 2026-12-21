import Foundation

/// One row of merge Review's lazy list: a whole conflict card, or a run of up to
/// `MergeReviewLayout.chunkLines` lines of an unchanged stretch or a resolved card.
///
/// A lazy stack only skips rows that are off screen, so a hunk drawn as one row lays out every
/// line it has: a 10,000-line file with one conflict built ~10,000 line views at once on open.
/// Splitting long hunks into short rows keeps that to the lines near the viewport.
struct MergeReviewRow: Identifiable, Equatable {
    /// The row's scroll and list identity. A hunk's first row uses the hunk's own id, so
    /// scrolling to a hunk lands on its top.
    let id: UUID
    let hunkIndex: Int
    let hunkID: UUID
    /// The lines of the hunk's `chosen` this row draws. Empty for a conflict card, which draws
    /// its Left and Right columns whole.
    let lines: Range<Int>
    /// The row holds the hunk's top (a card's header), and its bottom.
    let isFirst: Bool
    let isLast: Bool
    /// The part of the hunk's overview ruler item this row covers, in that item's units; nil when
    /// the row is the whole hunk.
    let units: Range<Double>?
}

enum MergeReviewLayout {
    /// Lines per row of a long hunk: few enough that laying out one row is instant, enough that
    /// the list doesn't hold a row per line.
    static let chunkLines = 50

    /// Review's rows for `hunks`, in order.
    static func rows(_ hunks: [MergeHunk], chunkLines: Int = chunkLines) -> [MergeReviewRow] {
        precondition(chunkLines > 0)
        var rows: [MergeReviewRow] = []
        rows.reserveCapacity(hunks.count)
        for (index, hunk) in hunks.enumerated() {
            // Conflict cards stay one row: their two columns sit side by side and wrap
            // independently, so they can't be cut at the same line.
            let header: Int
            if hunk.resolution == .unchanged {
                header = 0
            } else if hunk.isConflict && !hunk.resolved {
                rows.append(MergeReviewRow(id: hunk.id, hunkIndex: index, hunkID: hunk.id, lines: 0..<0,
                                           isFirst: true, isLast: true, units: nil))
                continue
            } else {
                header = OverviewRuler.mergeChangeHeaderLines
            }
            let count = hunk.chosen.count
            let chunks = max(1, (count + chunkLines - 1) / chunkLines)
            if chunks == 1 {
                rows.append(MergeReviewRow(id: hunk.id, hunkIndex: index, hunkID: hunk.id, lines: 0..<count,
                                           isFirst: true, isLast: true, units: nil))
                continue
            }
            for chunk in 0..<chunks {
                let lower = chunk * chunkLines
                let upper = min(lower + chunkLines, count)
                // Same units as `OverviewRuler.merge`: the header counts toward the first row.
                let unitsLower = chunk == 0 ? 0 : header + lower
                rows.append(MergeReviewRow(id: rowID(hunk: hunk.id, chunk: chunk), hunkIndex: index,
                                           hunkID: hunk.id, lines: lower..<upper,
                                           isFirst: chunk == 0, isLast: chunk == chunks - 1,
                                           units: Double(unitsLower)..<Double(header + upper)))
            }
        }
        return rows
    }

    /// The id of the row that draws `line` of a hunk's `part`, to bring it into the lazy list
    /// before scrolling to the line itself. A conflict's columns are in its one row.
    static func rowID(hunk: UUID, part: MergeSearchPart, line: Int,
                      chunkLines: Int = chunkLines) -> UUID {
        guard part == .chosen, line >= chunkLines else { return hunk }
        return rowID(hunk: hunk, chunk: line / chunkLines)
    }

    /// The id of a hunk's `chunk`th row: the hunk's id for the first, and a stable id derived
    /// from it for the rest, so a row keeps its identity (and scroll target) across renders.
    static func rowID(hunk: UUID, chunk: Int) -> UUID {
        guard chunk > 0 else { return hunk }
        var bytes = hunk.uuid
        let c = UInt32(truncatingIfNeeded: chunk)
        // The last four bytes are random in a v4 UUID, so mixing the chunk in there keeps the
        // version and variant bits intact and can't collide with the hunk's other rows.
        bytes.12 ^= UInt8(truncatingIfNeeded: c >> 24)
        bytes.13 ^= UInt8(truncatingIfNeeded: c >> 16)
        bytes.14 ^= UInt8(truncatingIfNeeded: c >> 8)
        bytes.15 ^= UInt8(truncatingIfNeeded: c)
        return UUID(uuid: bytes)
    }
}
