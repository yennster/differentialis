import Foundation

/// Moves added and removed blocks to where they line up with the code's structure.
///
/// A block that starts with the same lines that follow it (or ends with the ones before it) can
/// slide past them and still be a correct diff of the same size. Myers takes whatever position it
/// lands on, so an added function can appear to start at the previous function's closing brace.
/// This pass over the edit script picks a position the way git's indent heuristic is described to:
/// join blocks that can meet, and otherwise don't start with a closing brace, and prefer edges before
/// lightly indented lines and next to blank lines. The scoring is this app's own.
enum ChangeSlider {
    /// The furthest a block is slid in each direction, so repetitive files stay cheap.
    static let maximumSlide = 200
    /// How far past a block's edge blank lines are followed to the next line with text.
    private static let maximumBlankRun = 20

    /// A run of changes between two unchanged lines: the lines removed and the lines added.
    private struct Block {
        var a: Range<Int>
        var b: Range<Int>

        var isDeletion: Bool { b.isEmpty }
        var isInsertion: Bool { a.isEmpty }
        /// Lines on one side only. Only such a block slides; a replacement stays where it is.
        var isPure: Bool { isDeletion || isInsertion }

        func shifted(by offset: Int) -> Block {
            Block(a: a.lowerBound + offset..<a.upperBound + offset,
                  b: b.lowerBound + offset..<b.upperBound + offset)
        }

        /// This block and `next`, which must start where this one ends.
        func joined(with next: Block) -> Block {
            Block(a: a.lowerBound..<next.a.upperBound, b: b.lowerBound..<next.b.upperBound)
        }
    }

    /// `edits`, an alignment of `a` and `b`, with its blocks moved. As many lines stay unchanged as
    /// before. Blocks slide only past lines equal under `==`, which may be stricter than what
    /// `edits` matched by, so relaxed matching never pairs a line with a worse partner. Each block's
    /// deletions come before its insertions. `gapAbove` tells whether lines left out of `a` (true) or
    /// `b` (false) came right before the line at an index; such a gap counts as a blank line.
    static func slide<Line: Equatable>(_ edits: [Edit], _ a: [Line], _ b: [Line],
                                       gapAbove: (_ inA: Bool, _ index: Int) -> Bool = { _, _ in false },
                                       text: (Line) -> Substring) -> [Edit] {
        var blocks = blocks(of: edits)
        var result: [Block] = []
        result.reserveCapacity(blocks.count)

        blockLoop: for index in blocks.indices {
            var block = blocks[index]
            let next = index + 1 < blocks.count ? blocks[index + 1] : nil
            while block.isPure {
                let lines = block.isDeletion ? a : b
                let span = block.isDeletion ? block.a : block.b
                let previous = result.last
                // The unchanged lines on either side: as many in A as in B.
                let roomAbove = block.a.lowerBound - (previous?.a.upperBound ?? 0)
                let roomBelow = (next?.a.lowerBound ?? a.count) - block.a.upperBound

                var up = 0
                while up < min(roomAbove, maximumSlide),
                      lines[span.lowerBound - up - 1] == lines[span.upperBound - up - 1] { up += 1 }
                var down = 0
                while down < min(roomBelow, maximumSlide),
                      lines[span.lowerBound + down] == lines[span.upperBound + down] { down += 1 }

                // Two additions, or two removals, that can meet are one block, which may slide on.
                if let previous, up == roomAbove, previous.isPure, previous.isDeletion == block.isDeletion {
                    block = previous.joined(with: block.shifted(by: -up))
                    result.removeLast()
                    continue
                }
                // A removal and an addition that can meet are a replacement.
                if let next, down == roomBelow, next.isPure {
                    blocks[index + 1] = block.shifted(by: down).joined(with: next)
                    continue blockLoop
                }
                if let previous, up == roomAbove, previous.isPure {
                    result[result.count - 1] = previous.joined(with: block.shifted(by: -up))
                    continue blockLoop
                }
                // Rows pair a replacement's lines from the top, so new lines must not be put in
                // front of the ones already there.
                if next != nil, down == roomBelow { down -= 1 }

                let offset = bestOffset(from: -up, to: down, span, lines,
                                        gapAbove: { gapAbove(block.isDeletion, $0) }, text: text)
                block = block.shifted(by: offset)
                if let previous, offset == -roomAbove {
                    result[result.count - 1] = previous.joined(with: block)
                    continue blockLoop
                }
                break
            }
            result.append(block)
        }
        return self.edits(for: result, aCount: a.count, bCount: b.count)
    }

    // MARK: - Scoring

    /// What makes a block's edge a poor place to cut, in the order the two are compared.
    private struct Cost {
        /// The block starts with a line that closes something above it.
        var closers = 0
        var indent = 0
        var penalty = 0

        static func + (lhs: Cost, rhs: Cost) -> Cost {
            Cost(closers: lhs.closers + rhs.closers, indent: lhs.indent + rhs.indent,
                 penalty: lhs.penalty + rhs.penalty)
        }

        static func <= (lhs: Cost, rhs: Cost) -> Bool {
            (lhs.closers, lhs.indent, lhs.penalty) <= (rhs.closers, rhs.indent, rhs.penalty)
        }
    }

    /// The best of the block's positions; the lowest one when several are as good.
    private static func bestOffset<Line>(from first: Int, to last: Int, _ span: Range<Int>, _ lines: [Line],
                                         gapAbove: (Int) -> Bool, text: (Line) -> Substring) -> Int {
        guard first < last else { return first }
        var best = first
        var bestCost: Cost?
        for offset in first...last {
            var cost = edgeCost(before: span.lowerBound + offset, lines, gapAbove: gapAbove, text: text)
                + edgeCost(before: span.upperBound + offset, lines, gapAbove: gapAbove, text: text)
            if isCloser(text(lines[span.lowerBound + offset])) { cost.closers = 1 }
            if bestCost.map({ cost <= $0 }) ?? true {
                best = offset
                bestCost = cost
            }
        }
        return best
    }

    /// The cost of a block edge between `lines[index - 1]` and `lines[index]`.
    private static func edgeCost<Line>(before index: Int, _ lines: [Line], gapAbove: (Int) -> Bool,
                                       text: (Line) -> Substring) -> Cost {
        func indentation(_ range: some Sequence<Int>) -> (indent: Int?, blanks: Int) {
            var blanks = 0
            for index in range {
                if let indent = indent(of: text(lines[index])) { return (indent, blanks) }
                blanks += 1
                if blanks == maximumBlankRun { break }
            }
            return (nil, blanks)
        }
        let below = indentation(index..<lines.count)
        let above = indentation((0..<index).reversed())
        // The start and end of the file are as good as a line at the margin.
        var cost = Cost(indent: below.indent ?? 0)
        if above.blanks > 0 || gapAbove(index) {
            return cost
        } else if below.blanks > 0 || index == 0 || index == lines.count {
            cost.penalty = 1
        } else {
            cost.penalty = 3
        }
        if let before = above.indent, let after = below.indent, above.blanks + below.blanks == 0 {
            // The line below leaves what the lines above are inside of, or is the first inside it.
            if after < before { cost.penalty += 2 }
            if after > before { cost.penalty -= 1 }
        }
        return cost
    }

    /// Whether a line only closes what earlier lines opened: `}`, `});`, `end`, `#endif`.
    private static func isCloser(_ line: Substring) -> Bool {
        let content = line.drop(while: \.isWhitespace)
        guard let first = content.utf8.first else { return false }
        if first == UInt8(ascii: "#") { return content.hasPrefix("#endif") }
        if first == UInt8(ascii: "e") { return content.prefix(while: { !$0.isWhitespace }) == "end" }
        return content.utf8.allSatisfy { "})];, \t\r".utf8.contains($0) }
    }

    /// The width of a line's leading whitespace, with tab stops every 8 columns; nil for a blank line.
    private static func indent(of line: Substring) -> Int? {
        var width = 0
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: " "): width += 1
            case UInt8(ascii: "\t"): width += 8 - width % 8
            case UInt8(ascii: "\r"), 0x0B, 0x0C: continue
            default: return width
            }
        }
        return nil
    }

    // MARK: - Edit scripts

    private static func blocks(of edits: [Edit]) -> [Block] {
        var blocks: [Block] = []
        var a = 0, b = 0
        var open: (a: Int, b: Int)?
        func close() {
            if let start = open { blocks.append(Block(a: start.a..<a, b: start.b..<b)) }
            open = nil
        }
        for edit in edits {
            switch edit {
            case .equal:
                close()
                a += 1
                b += 1
            case .delete:
                if open == nil { open = (a, b) }
                a += 1
            case .insert:
                if open == nil { open = (a, b) }
                b += 1
            }
        }
        close()
        return blocks
    }

    private static func edits(for blocks: [Block], aCount: Int, bCount: Int) -> [Edit] {
        var edits: [Edit] = []
        edits.reserveCapacity(max(aCount, bCount))
        var a = 0, b = 0
        for block in blocks + [Block(a: aCount..<aCount, b: bCount..<bCount)] {
            while a < block.a.lowerBound {
                edits.append(.equal(a, b))
                a += 1
                b += 1
            }
            edits += block.a.map(Edit.delete)
            edits += block.b.map(Edit.insert)
            a = block.a.upperBound
            b = block.b.upperBound
        }
        return edits
    }
}
