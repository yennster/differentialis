import Foundation

/// The per-pixel change test behind Difference mode's render and its changed-pixel count, so the
/// pixels that glow and the pixels that are counted can't disagree (issue #28).
///
/// Works on premultiplied RGBA buffers with 16 bits per channel, top-down rows, four channels per
/// pixel (what `ImageDiffRenderer` decodes both images into). A pixel's delta is its largest
/// per-channel difference, with the alpha difference folded into every color channel so a
/// transparent-vs-opaque change on a dark pixel still counts.
enum PixelDifference {
    /// The tolerance slider's range, as a fraction of full scale.
    static let toleranceRange: ClosedRange<Double> = 0...0.25

    /// The largest channel delta, in 16-bit units, that `tolerance` still treats as unchanged.
    /// Tolerance 0 is exact: any nonzero delta counts. Out-of-range tolerances are clamped.
    static func threshold(forTolerance tolerance: Double) -> Int {
        let clamped = min(max(tolerance.isFinite ? tolerance : 0, toleranceRange.lowerBound),
                          toleranceRange.upperBound)
        return Int((clamped * Double(UInt16.max)).rounded())
    }

    /// Whether a pixel whose largest channel delta is `delta` counts as changed (and glows) under
    /// `threshold`. The renderer and `stats` both decide with this.
    @inline(__always)
    static func isChanged(_ delta: Int, threshold: Int) -> Bool { delta > threshold }

    /// Per-channel deltas of pixel `pixel` (alpha folded into R, G, and B) and the largest of them.
    @inline(__always)
    static func deltas(_ a: UnsafeBufferPointer<UInt16>, _ b: UnsafeBufferPointer<UInt16>,
                       pixel: Int) -> (r: Int, g: Int, b: Int, max: Int) {
        let i = pixel * 4
        let da = abs(Int(a[i + 3]) - Int(b[i + 3]))
        let dr = max(abs(Int(a[i]) - Int(b[i])), da)
        let dg = max(abs(Int(a[i + 1]) - Int(b[i + 1])), da)
        let db = max(abs(Int(a[i + 2]) - Int(b[i + 2])), da)
        return (dr, dg, db, max(dr, dg, db))
    }

    /// Counts the pixels of two equally sized RGBA16 buffers whose delta exceeds `threshold`
    /// (see `threshold(forTolerance:)`), and those that differ at all.
    static func stats(_ a: [UInt16], _ b: [UInt16], threshold: Int) -> PixelDifferenceStats {
        precondition(a.count == b.count && a.count.isMultiple(of: 4), "buffers must be the same RGBA size")
        let pixelCount = a.count / 4
        var changed = 0
        var differing = 0
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                for pixel in 0..<pixelCount {
                    let delta = deltas(pa, pb, pixel: pixel).max
                    if delta > 0 { differing += 1 }
                    if isChanged(delta, threshold: threshold) { changed += 1 }
                }
            }
        }
        return PixelDifferenceStats(changedPixels: changed, differingPixels: differing,
                                    comparedPixels: pixelCount, threshold: threshold)
    }
}

/// How many pixels of the region both images cover changed, for Difference mode's info bar.
struct PixelDifferenceStats: Equatable, Sendable {
    /// Pixels whose delta exceeds the tolerance: the ones that glow and are reported.
    var changedPixels: Int
    /// Pixels with any delta at all, so "identical" and "identical within tolerance" read apart.
    var differingPixels: Int
    /// Pixels compared: the overlap of the two images (both pinned top-left).
    var comparedPixels: Int
    /// The 16-bit threshold the count used (`PixelDifference.threshold(forTolerance:)`).
    var threshold: Int

    /// Share of compared pixels that changed, 0...1.
    var changedFraction: Double {
        comparedPixels > 0 ? Double(changedPixels) / Double(comparedPixels) : 0
    }

    /// The info bar's summary, such as "1,284 px differ (0.42%)" or "Pixel-identical".
    /// `sizesDiffer` says the count covers only the overlap, since the rest is hatched, not compared.
    func summary(sizesDiffer: Bool, locale: Locale = .current) -> String {
        if differingPixels == 0 {
            return sizesDiffer ? "Overlap is pixel-identical" : "Pixel-identical"
        }
        if changedPixels == 0 {
            return sizesDiffer ? "Overlap is identical within tolerance" : "Identical within tolerance"
        }
        let count = changedPixels.formatted(.number.locale(locale))
        let verb = changedPixels == 1 ? "differs" : "differ"
        let where_ = sizesDiffer ? " in the overlap" : ""
        return "\(count) px \(verb)\(where_) (\(Self.percentText(changedFraction, locale: locale)))"
    }

    /// Two decimals, never rounding a real change down to "0%" or a partial one up to "100%".
    static func percentText(_ fraction: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Percent.percent.locale(locale).precision(.fractionLength(2))
        if fraction > 0 && fraction < 0.0001 { return "<" + 0.0001.formatted(style) }
        if fraction < 1 && fraction > 0.9999 { return ">" + 0.9999.formatted(style) }
        return fraction.formatted(style)
    }
}
