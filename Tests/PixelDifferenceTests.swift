import Testing
import Foundation
@testable import Differentialis

/// Changed-pixel counting with a tolerance, behind Difference mode's info bar (issue #28).
@Suite("Changed-pixel count")
struct PixelDifferenceTests {
    /// A `width × height` RGBA16 buffer of one opaque gray, as 8-bit `value` scaled to 16 bits.
    private func gray(_ value: UInt8, pixels: Int) -> [UInt16] {
        let v = UInt16(value) * 257
        return Array(repeating: [v, v, v, UInt16.max], count: pixels).flatMap { $0 }
    }

    @Test("Identical bitmaps have no changed or differing pixels")
    func identical() {
        let a = gray(120, pixels: 16)
        let stats = PixelDifference.stats(a, a, threshold: 0)
        #expect(stats == PixelDifferenceStats(changedPixels: 0, differingPixels: 0, comparedPixels: 16, threshold: 0))
        #expect(stats.changedFraction == 0)
        #expect(stats.summary(sizesDiffer: false) == "Pixel-identical")
        #expect(stats.summary(sizesDiffer: true) == "Overlap is pixel-identical")
    }

    @Test("One changed pixel is counted, whichever channel changed")
    func onePixel() {
        let a = gray(120, pixels: 16)
        for channel in 0..<4 {
            var b = a
            b[5 * 4 + channel] -= 257   // one 8-bit step in one channel of pixel 5
            let stats = PixelDifference.stats(a, b, threshold: 0)
            #expect(stats.changedPixels == 1, "channel \(channel)")
            #expect(stats.differingPixels == 1)
            #expect(stats.changedFraction == 1.0 / 16)
        }
    }

    @Test("Changes within the tolerance are suppressed; larger ones are still counted")
    func thresholdSuppression() {
        let a = gray(100, pixels: 10)
        var b = a
        // Pixel 0: 2/255 (noise). Pixel 1: 3/255. Pixel 2: 40/255 (a real edit).
        b[0] = UInt16(102) * 257
        b[4] = UInt16(103) * 257
        b[8 + 1] = UInt16(140) * 257
        let onePercent = PixelDifference.threshold(forTolerance: 0.01)
        #expect(onePercent == 655)
        let stats = PixelDifference.stats(a, b, threshold: onePercent)
        #expect(stats.changedPixels == 2)
        #expect(stats.differingPixels == 3)
        let strict = PixelDifference.stats(a, b, threshold: PixelDifference.threshold(forTolerance: 0.25))
        #expect(strict.changedPixels == 0 && strict.differingPixels == 3)
        #expect(strict.summary(sizesDiffer: false) == "Identical within tolerance")
    }

    @Test("Tolerance maps to a 16-bit threshold and is clamped to 0–25%")
    func thresholdMapping() {
        #expect(PixelDifference.threshold(forTolerance: 0) == 0)
        #expect(PixelDifference.threshold(forTolerance: -1) == 0)
        #expect(PixelDifference.threshold(forTolerance: .nan) == 0)
        #expect(PixelDifference.threshold(forTolerance: 0.25) == 16384)
        #expect(PixelDifference.threshold(forTolerance: 1) == 16384)
    }

    @Test("Summary reads as a grouped count and a two-decimal percentage")
    func summaryText() {
        let locale = Locale(identifier: "en_US")
        let stats = PixelDifferenceStats(changedPixels: 1284, differingPixels: 2000,
                                         comparedPixels: 305_714, threshold: 0)
        #expect(stats.summary(sizesDiffer: false, locale: locale) == "1,284 px differ (0.42%)")
        #expect(stats.summary(sizesDiffer: true, locale: locale) == "1,284 px differ in the overlap (0.42%)")
        let tiny = PixelDifferenceStats(changedPixels: 1, differingPixels: 1, comparedPixels: 4_000_000, threshold: 0)
        #expect(tiny.summary(sizesDiffer: false, locale: locale) == "1 px differs (<0.01%)")
        let almostAll = PixelDifferenceStats(changedPixels: 99_999, differingPixels: 99_999,
                                             comparedPixels: 100_000, threshold: 0)
        #expect(almostAll.summary(sizesDiffer: false, locale: locale) == "99,999 px differ (>99.99%)")
        let all = PixelDifferenceStats(changedPixels: 4, differingPixels: 4, comparedPixels: 4, threshold: 0)
        #expect(all.summary(sizesDiffer: false, locale: locale) == "4 px differ (100.00%)")
    }
}
