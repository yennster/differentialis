import Testing
@testable import Differentialis

@Suite("Display line: tab expansion and invisibles")
struct DisplayLineTests {
    @Test func tabsExpandToColumnAlignedStops() {
        // A tab runs to the next multiple of the width, not a fixed number of spaces.
        #expect(DisplayLine("\tx", tabWidth: 4, showInvisibles: false).text == "    x")
        #expect(DisplayLine("ab\tx", tabWidth: 4, showInvisibles: false).text == "ab  x")
        #expect(DisplayLine("abcd\tx", tabWidth: 4, showInvisibles: false).text == "abcd    x")
        #expect(DisplayLine("a\t\tb", tabWidth: 2, showInvisibles: false).text == "a   b")
        #expect(DisplayLine("abc\tx", tabWidth: 8, showInvisibles: false).text == "abc     x")
    }

    @Test func linesWithoutTabsAreUnchanged() {
        let line = DisplayLine("let x = 1", tabWidth: 4, showInvisibles: false)
        #expect(line.text == "let x = 1")
        #expect(line.map(4..<5) == 4..<5)
        #expect(line.marks.isEmpty && line.trailingMarks.isEmpty)
    }

    @Test func rangesMapPastExpandedTabs() {
        // "\tfoo\tbar" at width 4: foo at columns 4–6, the second tab 7–8, bar 8–10.
        let line = DisplayLine("\tfoo\tbar", tabWidth: 4, showInvisibles: false)
        #expect(line.text == "    foo bar")
        #expect(line.map(1..<4) == 4..<7)
        #expect(line.map(5..<8) == 8..<11)
        // A range covering a tab covers its whole expansion.
        #expect(line.map(0..<1) == 0..<4)
        #expect(line.map([1..<4, 5..<8]) == [4..<7, 8..<11])
        // Out-of-range ends clamp to the line.
        #expect(line.map(5..<99) == 8..<11)
    }

    @Test func wideCharactersCountAsOneColumn() {
        // Offsets are Characters, so an emoji or a combined letter is one column.
        let line = DisplayLine("é👍🏽\tx", tabWidth: 4, showInvisibles: false)
        #expect(line.text == "é👍🏽  x")
        #expect(line.map(3..<4) == 4..<5)
    }

    @Test func invisiblesMarkSpacesAndTabs() {
        let line = DisplayLine("a b\tc", tabWidth: 4, showInvisibles: true)
        #expect(line.text == "a·b→c")
        #expect(line.marks == [1..<2, 3..<4])
        #expect(line.trailingMarks.isEmpty)

        let wide = DisplayLine("\tx", tabWidth: 4, showInvisibles: true)
        #expect(wide.text == "→   x")
        #expect(wide.marks == [0..<4])
    }

    @Test func trailingWhitespaceIsMarkedSeparately() {
        let line = DisplayLine("  x \t", tabWidth: 4, showInvisibles: true)
        #expect(line.text == "··x·→   ")
        #expect(line.marks == [0..<2])
        #expect(line.trailingMarks == [3..<8])

        // A whitespace-only line is all trailing.
        let blank = DisplayLine("   ", tabWidth: 4, showInvisibles: true)
        #expect(blank.marks.isEmpty)
        #expect(blank.trailingMarks == [0..<3])
    }

    @Test func invisiblesAndTabsMapTogether() {
        // "a\t b" at width 4: the tab runs columns 1–3, the space is column 4.
        let line = DisplayLine("a\t b", tabWidth: 4, showInvisibles: true)
        #expect(line.text == "a→  ·b")
        #expect(!line.isOneToOne)
        #expect(line.marks == [1..<5])
        #expect(line.map(3..<4) == 5..<6)
        #expect(line.map(1..<3) == 1..<5)
        #expect(DisplayLine("a b", tabWidth: 4, showInvisibles: true).isOneToOne)
    }

    @Test func combiningMarkAfterATabSharesItsLastColumn() {
        // Drawn, the mark joins the expansion's last space, so it has no column of its own.
        for showInvisibles in [false, true] {
            let line = DisplayLine("\t\u{301}ab", tabWidth: 4, showInvisibles: showInvisibles)
            #expect(line.text.count == 6)
            #expect(!line.isOneToOne)
            #expect(line.map(2..<3) == 4..<5)
            #expect(line.map(0..<4) == 0..<6)
        }
    }

    @Test func tabWidthBelowOneIsTreatedAsOne() {
        #expect(DisplayLine("a\tb", tabWidth: 0, showInvisibles: false).text == "a b")
    }
}

@Suite("Line endings per line")
struct LineEndingTests {
    @Test func oneEntryPerSplitLine() {
        let samples = ["", "a", "a\n", "a\nb", "a\r\nb\r\n", "a\rb", "\n", "\n\n", "a\r", "a\r\n\nb\r",
                       "x\r\r\ny"]
        for text in samples {
            #expect(LineEnding.endings(in: text).count == LineDiff.split(text).count, "\(text.debugDescription)")
        }
    }

    @Test func endingsByKind() {
        #expect(LineEnding.endings(in: "a\r\nb\nc\rd") == [.crlf, .lf, .cr, nil])
        #expect(LineEnding.endings(in: "a\n") == [.lf])
        #expect(LineEnding.endings(in: "") == [nil])
        #expect(LineEnding.endings(in: "a\r") == [.cr])
        #expect(LineEnding.endings(in: "\r\n\r\n") == [.crlf, .crlf])
    }

    @Test func labelForBothSides() {
        #expect(LineEnding.label(.lf, .lf) == "LF")
        #expect(LineEnding.label(.crlf, .lf) == "CRLF → LF")
        #expect(LineEnding.label(nil, .lf) == "none → LF")
        #expect(LineEnding.label(nil, nil) == nil)
    }

    @Test func unifiedLabelByWhichSidesTheLineHolds() {
        #expect(LineEnding.label(left: .crlf, right: .lf, hasLeft: true, hasRight: true) == "CRLF → LF")
        #expect(LineEnding.label(left: .crlf, right: .lf, hasLeft: true, hasRight: false) == "CRLF")
        #expect(LineEnding.label(left: .crlf, right: .lf, hasLeft: false, hasRight: true) == "LF")
        #expect(LineEnding.label(left: nil, right: nil, hasLeft: false, hasRight: false) == nil)
    }
}
