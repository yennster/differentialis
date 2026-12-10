import Foundation

/// Sizes a diff's line-number columns to its widest line number, so 5+ digit numbers aren't
/// clipped and short files keep a narrow gutter.
enum LineNumberGutter {
    /// Columns are never narrower than this many digits.
    static let minimumDigits = 3

    /// The largest line number on either side of `rows`.
    static func maxLineNumber(in rows: [DiffRow]) -> Int {
        rows.reduce(0) { max($0, $1.leftNumber ?? 0, $1.rightNumber ?? 0) }
    }

    /// Digits needed to print every line number up to `maxLine`.
    static func digits(forMaxLine maxLine: Int) -> Int {
        max(minimumDigits, String(max(0, maxLine)).count)
    }

    /// Width of one number column: `digits` digits of the gutter font, plus a little slack so
    /// the last digit never touches what follows. Rounded up to whole points.
    static func width(digits: Int, digitWidth: Double) -> Double {
        (Double(max(minimumDigits, digits)) * digitWidth + 2).rounded(.up)
    }

    /// A split half's gutter for a number column `numberWidth` wide: the 2.5 pt change bar and
    /// 11 pt of padding, but never under the 46 pt it always was, so short files look the same.
    static func splitWidth(numberWidth: Double) -> Double {
        max(46, numberWidth + 2.5 + 11)
    }
}
