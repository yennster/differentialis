import Foundation

/// One pixel's color, held as the premultiplied 16-bit channels Difference compares.
struct PixelColor: Equatable, Sendable {
    var r: UInt16
    var g: UInt16
    var b: UInt16
    var a: UInt16

    /// The channels as a color picker shows them: 0–255, not multiplied by alpha.
    var bytes: (r: Int, g: Int, b: Int, a: Int) {
        (Self.byte(r, alpha: a), Self.byte(g, alpha: a), Self.byte(b, alpha: a), (Int(a) + 128) / 257)
    }

    /// "#RRGGBBAA"
    var hex: String {
        let c = bytes
        return "#" + [c.r, c.g, c.b, c.a].map { value in
            let digits = String(value, radix: 16, uppercase: true)
            return digits.count < 2 ? "0" + digits : digits
        }.joined()
    }

    private static func byte(_ channel: UInt16, alpha: UInt16) -> Int {
        guard alpha > 0 else { return 0 }
        return min(255, (Int(channel) * 255 + Int(alpha) / 2) / Int(alpha))
    }
}

/// How B's color differs from A's in each channel.
struct PixelColorDelta: Equatable, Sendable {
    enum Channel: Equatable, Sendable {
        case steps(Int)
        /// A change too small for 0–255 to show, as 16-bit images can have. Difference counts it.
        case underOneStep

        var isChanged: Bool { self != .steps(0) }

        /// "+12", "−7", "0", or "<1"
        var text: String {
            switch self {
            case .steps(0): return "0"
            case .steps(let n): return n > 0 ? "+\(n)" : "\u{2212}\(-n)"
            case .underOneStep: return "<1"
            }
        }
    }

    let r: Channel
    let g: Channel
    let b: Channel
    let a: Channel

    init(from old: PixelColor, to new: PixelColor) {
        let o = old.bytes, n = new.bytes
        // Different alphas alone make equal colors' premultiplied channels differ.
        let sameAlpha = old.a == new.a
        func channel(_ from: Int, _ to: Int, isExact: Bool) -> Channel {
            from == to && !isExact ? .underOneStep : .steps(to - from)
        }
        r = channel(o.r, n.r, isExact: !sameAlpha || old.r == new.r)
        g = channel(o.g, n.g, isExact: !sameAlpha || old.g == new.g)
        b = channel(o.b, n.b, isExact: !sameAlpha || old.b == new.b)
        a = channel(o.a, n.a, isExact: sameAlpha)
    }

    var isChanged: Bool { [r, g, b, a].contains(where: \.isChanged) }

    /// "−4 +80 +60 0"
    var text: String { [r, g, b, a].map(\.text).joined(separator: " ") }
}
