import Foundation

/// One step in an alignment produced by the Myers diff algorithm.
enum Edit: Equatable {
    case equal(Int, Int)   // a[aIndex] aligns with b[bIndex]
    case delete(Int)       // a[aIndex] removed
    case insert(Int)       // b[bIndex] added
}

/// Upper bound on the edit distance one search explores before giving up; the span is then split at
/// its unique lines (`uniqueAnchors`), or emitted as a block replacement when it has none. The backtrace stores one diagonal band
/// per step, so peak memory is ~`budget²` ints — this cap keeps that under a few hundred MB even
/// for pathological (large, wholly dissimilar) inputs, which would otherwise grow without bound
/// and OOM-kill the app. An edited line costs two, so about 2,000 edited lines reach it.
let myersMaxEditDistance = 4096

/// The least each part of a split span may explore. Parts share one more full search's worth of work
/// between them (`diffSpan`'s `work`): a few hard parts can use it, but a rewritten file with
/// hundreds of parts with nothing in common, which would take many seconds at a full search each,
/// soon drops to this.
private let myersMinSplitEditDistance = 512

/// How many times an over-budget span is split again, so nested anchors can't repeat the work at
/// every level without end.
private let myersMaxSplitDepth = 8

/// Opt-in early exit for diffs whose result will be thrown away once their task is cancelled.
///
/// Inside `withValue(true)`, `myersDiff` checks `Task.isCancelled` as it searches and, once the
/// task is cancelled, stops and emits the rest as a block replacement: a valid but non-minimal
/// diff, which the caller must discard. Off by default, because most diffs feed state that is
/// kept even when the task that started them goes away (a merge load belongs to its session);
/// those must always run to the end. Not inherited by `Task.detached`, so each cancellable
/// background job opts in where it starts (`offMainCancellable`).
enum DiffCancellation {
    @TaskLocal static var enabled = false

    /// True when the current diff should stop: it opted in and its task was cancelled.
    static var shouldStop: Bool { enabled && Task.isCancelled }
}

/// Myers' O(ND) shortest-edit-script diff over any `Hashable` element.
/// Used for both line-level and character-level diffing.
///
/// Two guards keep it safe on large or wholly-dissimilar inputs (see `myersMaxEditDistance`):
/// common prefix/suffix are trimmed before the search, and the search abandons once the edit
/// distance exceeds the budget. The span is then split at elements that occur exactly once on each
/// side, in the same order (as in a patience diff), and each part between them is diffed on its own,
/// from a shared allowance; a part with no such element becomes a block replacement. Either way the result is valid,
/// if not always minimal. A task cancelled inside `DiffCancellation` goes straight to the block
/// replacement.
func myersDiff<T: Hashable>(_ a: [T], _ b: [T]) -> [Edit] {
    let aN = a.count
    let bN = b.count
    if aN == 0 && bN == 0 { return [] }

    var edits: [Edit] = []
    edits.reserveCapacity(max(aN, bN))
    var work = myersMaxEditDistance * myersMaxEditDistance
    diffSpan(a, b, 0..<aN, 0..<bN, splits: 0, work: &work, into: &edits)
    return edits
}

/// Appends the edits (in original-index space) between `a[aSpan]` and `b[bSpan]`. `work` is what the
/// parts of a split span have left to spend, in squared edit distance (what a search costs).
private func diffSpan<T: Hashable>(_ a: [T], _ b: [T], _ aSpan: Range<Int>, _ bSpan: Range<Int>,
                                   splits: Int, work: inout Int, into edits: inout [Edit]) {
    // Trim the common prefix and suffix; they align 1:1 and shrink the search dramatically for
    // the typical case of two mostly-similar files.
    var aLo = aSpan.lowerBound, bLo = bSpan.lowerBound
    var aHi = aSpan.upperBound, bHi = bSpan.upperBound
    while aLo < aHi && bLo < bHi && a[aLo] == b[bLo] {
        edits.append(.equal(aLo, bLo))
        aLo += 1; bLo += 1
    }
    while aHi > aLo && bHi > bLo && a[aHi - 1] == b[bHi - 1] { aHi -= 1; bHi -= 1 }

    let maxEdits = splits == 0 ? myersMaxEditDistance
        : max(myersMinSplitEditDistance, Int(Double(max(work, 0)).squareRoot()))
    let search = myersCore(a, b, aLo: aLo, aHi: aHi, bLo: bLo, bHi: bHi, maxEdits: maxEdits, into: &edits)
    if splits > 0 { work -= search.distance * search.distance }
    if !search.finished {
        // Edit distance exceeded the budget, or the task was cancelled.
        let anchors = splits < myersMaxSplitDepth && !DiffCancellation.shouldStop
            ? uniqueAnchors(a, b, aLo..<aHi, bLo..<bHi) : []
        if anchors.isEmpty {
            // Too dissimilar to diff cheaply: a valid block replacement (delete all of A, insert
            // all of B) rather than a hang.
            for i in aLo..<aHi { edits.append(.delete(i)) }
            for j in bLo..<bHi { edits.append(.insert(j)) }
        } else {
            var aNext = aLo, bNext = bLo
            for anchor in anchors {
                diffSpan(a, b, aNext..<anchor.a, bNext..<anchor.b, splits: splits + 1, work: &work, into: &edits)
                edits.append(.equal(anchor.a, anchor.b))
                aNext = anchor.a + 1; bNext = anchor.b + 1
            }
            diffSpan(a, b, aNext..<aHi, bNext..<bHi, splits: splits + 1, work: &work, into: &edits)
        }
    }

    for i in 0..<(aSpan.upperBound - aHi) { edits.append(.equal(aHi + i, bHi + i)) }
}

/// Elements that occur exactly once in `a[aSpan]` and once in `b[bSpan]`: the longest run of them
/// that is in the same order on both sides.
private func uniqueAnchors<T: Hashable>(_ a: [T], _ b: [T], _ aSpan: Range<Int>,
                                        _ bSpan: Range<Int>) -> [(a: Int, b: Int)] {
    /// Each element's only index in `span`, or -1 for one that occurs more than once.
    func soleIndices(_ items: [T], _ span: Range<Int>) -> [T: Int] {
        var indices: [T: Int] = [:]
        indices.reserveCapacity(span.count)
        for index in span where indices.updateValue(index, forKey: items[index]) != nil {
            indices[items[index]] = -1
        }
        return indices
    }
    let inA = soleIndices(a, aSpan)
    let inB = soleIndices(b, bSpan)
    var pairs: [(a: Int, b: Int)] = []
    for i in aSpan where inA[a[i]] == i {
        if let j = inB[a[i]], j >= 0 { pairs.append((i, j)) }
    }

    // Longest increasing run of B indices, by patience sorting: `tails[n]` is the pair ending the
    // best run of n + 1 found so far, and `previous` links each pair to the one before it.
    var tails: [Int] = []
    var previous = [Int](repeating: -1, count: pairs.count)
    for index in pairs.indices {
        var low = 0, high = tails.count
        while low < high {
            let middle = (low + high) / 2
            if pairs[tails[middle]].b < pairs[index].b { low = middle + 1 } else { high = middle }
        }
        if low > 0 { previous[index] = tails[low - 1] }
        if low == tails.count { tails.append(index) } else { tails[low] = index }
    }
    var anchors: [(a: Int, b: Int)] = []
    var next = tails.last ?? -1
    while next >= 0 {
        anchors.append(pairs[next])
        next = previous[next]
    }
    return anchors.reversed()
}

/// Entries in the search's `v` array for ranges of `n` and `m` elements. Step d only reads and
/// writes diagonals -d...d, so the array spans the edit budget, not n + m: a 500k-line pair
/// needs ~8k entries instead of a million.
func myersWorkingSize(_ n: Int, _ m: Int, maxEdits: Int = myersMaxEditDistance) -> Int {
    2 * min(n + m, maxEdits) + 1
}

/// Runs the Myers middle-snake search over the sub-ranges `a[aLo..<aHi]` / `b[bLo..<bHi]`,
/// appending edits (in original-index space) to `edits`. Not `finished`, with nothing
/// appended, when the edit distance exceeds `maxEdits` or the task was cancelled; `distance` is how
/// far it searched.
private func myersCore<T: Equatable>(_ a: [T], _ b: [T],
                                     aLo: Int, aHi: Int, bLo: Int, bHi: Int,
                                     maxEdits: Int, into edits: inout [Edit]) -> (finished: Bool, distance: Int) {
    let n = aHi - aLo
    let m = bHi - bLo
    if n == 0 && m == 0 { return (true, 0) }
    if n == 0 { for j in 0..<m { edits.append(.insert(bLo + j)) }; return (true, 0) }
    if m == 0 { for i in 0..<n { edits.append(.delete(aLo + i)) }; return (true, 0) }

    let budget = min(n + m, maxEdits)
    let offset = budget
    var v = [Int](repeating: 0, count: myersWorkingSize(n, m, maxEdits: maxEdits))
    // Store only the active diagonal band [-d, d] per step, not the whole `v` — bounds memory to
    // ~budget² instead of O((n+m)·budget).
    var trace: [[Int]] = []
    trace.reserveCapacity(budget + 1)

    var reached = false
    outer: for d in 0...budget {
        // Once per step: the check costs nothing next to the step itself.
        if DiffCancellation.shouldStop { break }
        trace.append(Array(v[(offset - d)...(offset + d)]))
        for k in stride(from: -d, through: d, by: 2) {
            var x: Int
            if k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) {
                x = v[offset + k + 1]          // move down  → insertion
            } else {
                x = v[offset + k - 1] + 1      // move right → deletion
            }
            var y = x - k
            while x < n && y < m && a[aLo + x] == b[bLo + y] { x += 1; y += 1 }
            v[offset + k] = x
            if x >= n && y >= m { reached = true; break outer }
        }
    }

    guard reached else { return (false, trace.count) }

    // Backtrack over the stored bands. Each band `trace[d]` holds v[offset-d ... offset+d] as it
    // was at the top of step d, so v[offset+k] == band[k + d]; out-of-band diagonals read as 0,
    // matching the untouched `v` in the classic full-array formulation.
    var local: [Edit] = []
    var x = n
    var y = m
    for d in stride(from: trace.count - 1, through: 0, by: -1) {
        let band = trace[d]
        func bandVal(_ kk: Int) -> Int {
            let idx = kk + d
            return (idx >= 0 && idx < band.count) ? band[idx] : 0
        }
        let k = x - y
        let prevK: Int
        if k == -d || (k != d && bandVal(k - 1) < bandVal(k + 1)) {
            prevK = k + 1
        } else {
            prevK = k - 1
        }
        let prevX = bandVal(prevK)
        let prevY = prevX - prevK

        while x > prevX && y > prevY {
            local.append(.equal(aLo + x - 1, bLo + y - 1))
            x -= 1
            y -= 1
        }
        if d > 0 {
            if x == prevX {
                local.append(.insert(bLo + y - 1))
                y -= 1
            } else {
                local.append(.delete(aLo + x - 1))
                x -= 1
            }
        }
    }
    edits.append(contentsOf: local.reversed())
    return (true, trace.count)
}
