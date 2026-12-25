import Testing
@testable import Differentialis

@Suite("Line-number gutter sizing")
struct LineNumberGutterTests {
    @Test func digitsGrowPastThreeOnly() {
        #expect(LineNumberGutter.digits(forMaxLine: 0) == 3)
        #expect(LineNumberGutter.digits(forMaxLine: 7) == 3)
        #expect(LineNumberGutter.digits(forMaxLine: 999) == 3)
        #expect(LineNumberGutter.digits(forMaxLine: 1_000) == 4)
        #expect(LineNumberGutter.digits(forMaxLine: 12_000) == 5)
        #expect(LineNumberGutter.digits(forMaxLine: 100_000) == 6)
    }

    @Test func widthScalesWithDigitsAndFont() {
        #expect(LineNumberGutter.width(digits: 3, digitWidth: 6) == 20)
        #expect(LineNumberGutter.width(digits: 5, digitWidth: 6) == 32)
        // Rounded up to whole points, so a fractional digit width never clips.
        #expect(LineNumberGutter.width(digits: 5, digitWidth: 6.3) == 34)
        // Never narrower than the minimum digits.
        #expect(LineNumberGutter.width(digits: 1, digitWidth: 6) == 20)
    }

    @Test func splitGutterKeepsItsMinimum() {
        #expect(LineNumberGutter.splitWidth(numberWidth: 20) == 46)
        #expect(LineNumberGutter.splitWidth(numberWidth: 34) == 47.5)
    }

    @Test func copyArrowsNeverReachTheNumber() {
        #expect(LineNumberGutter.splitWidth(numberWidth: 22, copyArrows: 0) == 46)
        #expect(LineNumberGutter.splitWidth(numberWidth: 22, copyArrows: 1) == 54)
        #expect(LineNumberGutter.splitWidth(numberWidth: 22, copyArrows: 2) == 71)
        for arrows in 1...2 {
            for digits in 3...7 {
                let number = LineNumberGutter.width(digits: digits, digitWidth: 6.3)
                let gutter = LineNumberGutter.splitWidth(numberWidth: number, copyArrows: arrows)
                let numberStart = gutter - LineNumberGutter.splitTrailing - number
                let arrowsEnd = LineNumberGutter.copyArrowInset + Double(arrows) * LineNumberGutter.copyArrowWidth
                #expect(numberStart > arrowsEnd)
            }
        }
    }

    @Test func maxLineNumberReadsBothSides() {
        // A file that lost lines at the end: A's numbers run past B's.
        let rows = LineDiff.rows((1...12_000).map(String.init).joined(separator: "\n"), "1\n2\n3")
        #expect(LineNumberGutter.maxLineNumber(in: rows) == 12_000)
        #expect(LineNumberGutter.maxLineNumber(in: LineDiff.rows("a", "a\nb\nc")) == 3)
        #expect(LineNumberGutter.maxLineNumber(in: []) == 0)
    }
}
