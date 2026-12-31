import Foundation

/// What the app and its drawing process (`Drawing/`) say to each other. Both compile this file.
///
/// Formulas and diagrams come from documents anyone could have written, and the packages that draw them
/// can crash on a broken one. So they are drawn in a process of their own, which can't reach the user's files
/// or the network, and which stops itself when a drawing takes too long or too much memory.
@objc(DrawingService)
protocol DrawingService {
    /// Draws `source`, and replies with nil if it can't be drawn. The picture comes back as plain pixels, which
    /// the app checks and shows without decoding anything: 4 bytes each, sRGB, premultiplied, alpha last.
    /// `baseline` is how far down the line of text goes, in points, and `memory` what the process holds, in bytes.
    func draw(_ kind: String, source: String, isInline: Bool, isDisplay: Bool, isDark: Bool, fontSize: Double,
              reply: @escaping @Sendable (_ pixels: Data?, _ width: Int, _ height: Int, _ baseline: Double,
                                         _ memory: UInt64) -> Void)

    /// Ends the process. It never replies: the connection breaks once the process is gone. macOS starts a new one for
    /// the next drawing.
    func quit(reply: @escaping @Sendable () -> Void)
}

enum DrawingLimits {
    static let serviceName = "app.differentialis.Differentialis.Drawing"
    /// Pixels to a point.
    static let scale = 2.0
    static let maximumSide = 8_000
    static let maximumPixels = 4_000_000
    /// For a formula in a line of text, which can't wrap. A larger one shows its source.
    static let maximumInlineWidth = 1_200
    static let maximumInlineHeight = 400
    /// How long the process gives one drawing before it stops itself, and how long the app waits, which
    /// leaves time for the process to start again after a crash.
    static let seconds = 3.0
    static let patience = 20.0
    /// For one drawing, on top of what earlier ones left behind, so that it isn't stopped because of them.
    static let maximumMemory: UInt64 = 1 << 30
    /// Once the process holds this much between drawings, the app has it start afresh. After a dozen
    /// large diagrams it holds about 40 MB in all. macOS starts a process no sooner than ten seconds after the last, so this shouldn't happen often.
    static let restartMemory: UInt64 = 256 << 20

    /// Whether a picture of this size may be made or shown.
    static func allows(width: Int, height: Int, isInline: Bool = false) -> Bool {
        if isInline, width > maximumInlineWidth || height > maximumInlineHeight { return false }
        return (1...maximumSide).contains(width) && (1...maximumSide).contains(height) && width * height <= maximumPixels
    }
}
