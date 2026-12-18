import Testing
import Foundation
@testable import Differentialis

/// The shared sideways offset of an unwrapped line list (View ▸ Wrap Lines off).
@Suite("Unwrapped line scrolling")
@MainActor
struct HorizontalScrollTests {
    @Test func rangeComesFromTheColumnThatOverflowsMost() {
        let scroll = HorizontalScroll()
        #expect(scroll.maxOffset == 0)
        #expect(scroll.visibleFraction == 1)

        // A split diff: the left half is narrower but its widest line overflows less.
        scroll.noteViewport(width: 300, column: "left")
        scroll.noteLine(width: 500, column: "left")
        scroll.noteViewport(width: 400, column: "right")
        scroll.noteLine(width: 1_000, column: "right")
        #expect(scroll.maxOffset == 600)
        #expect(scroll.visibleFraction == 0.4)

        // Only a wider line grows a column; a shorter one never shrinks it.
        scroll.noteLine(width: 200, column: "right")
        #expect(scroll.maxOffset == 600)
    }

    @Test func offsetStaysInRange() {
        let scroll = HorizontalScroll()
        scroll.noteViewport(width: 100, column: "lines")
        scroll.noteLine(width: 250, column: "lines")
        scroll.scroll(by: -20)
        #expect(scroll.offset == 0)
        scroll.scroll(by: 60)
        #expect(scroll.offset == 60)
        scroll.scroll(to: 1_000)
        #expect(scroll.offset == 150)
    }

    @Test func fittingLinesDontScroll() {
        let scroll = HorizontalScroll()
        scroll.noteViewport(width: 400, column: "lines")
        scroll.noteLine(width: 120, column: "lines")
        #expect(scroll.maxOffset == 0)
        scroll.scroll(by: 50)
        #expect(scroll.offset == 0)
    }

    @Test func revealScrollsOnlyWhenTheSpanIsOffScreen() {
        let scroll = HorizontalScroll()
        scroll.noteViewport(width: 200, column: "right")
        scroll.noteLine(width: 1_000, column: "right")
        // Already visible: stays put.
        scroll.reveal(x: 50, width: 20, column: "right")
        #expect(scroll.offset == 0)
        // Past the right edge: brought in, a quarter of the way from the left.
        scroll.reveal(x: 600, width: 20, column: "right")
        #expect(scroll.offset == 550)
        // Back near the start: all the way left.
        scroll.reveal(x: 10, width: 20, column: "right")
        #expect(scroll.offset == 0)
        // A line that hasn't reported yet: far enough to show the span, past the learned range.
        scroll.reveal(x: 1_500, width: 30, column: "right")
        #expect(scroll.offset == 1_354)
    }

    @Test func resetForgetsWidthsButKeepsThePlaceUntilLinesReport() async {
        let scroll = HorizontalScroll()
        scroll.noteViewport(width: 100, column: "lines")
        scroll.noteLine(width: 500, column: "lines")
        scroll.scroll(to: 300)
        let generation = scroll.generation

        scroll.reset()
        #expect(scroll.generation != generation)
        #expect(scroll.maxOffset == 0)
        // The lines report again in the same pass, before the offset is clamped.
        scroll.noteViewport(width: 100, column: "lines")
        scroll.noteLine(width: 450, column: "lines")
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(scroll.offset == 300)

        // A wider window: the place is clamped to what's left to scroll.
        scroll.noteViewport(width: 400, column: "lines")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(scroll.offset == 50)
    }
}
