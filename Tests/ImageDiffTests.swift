import Testing
import AppKit
import CoreGraphics
import Synchronization
@testable import Differentialis

/// `ImageDiffRenderer` works in pixel space on a top-left-aligned canvas (issue #18).
@Suite("Image difference alignment")
struct ImageDiffTests {
    private struct RGBA: Equatable { var r, g, b, a: UInt8 }

    /// A deterministic, non-uniform bitmap so any misalignment produces visible differences.
    /// Rows `0..<patternHeight` (top-down) hold the pattern; any extra rows/columns are white.
    private func makeImage(width: Int, height: Int, patternWidth: Int, patternHeight: Int) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<min(height, patternHeight) {
            for x in 0..<min(width, patternWidth) {
                let i = (y * width + x) * 4
                pixels[i] = UInt8((x * 37 + y * 11) % 256)
                pixels[i + 1] = UInt8((x * 5 + y * 53) % 256)
                pixels[i + 2] = UInt8((x * y + 17) % 256)
                pixels[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Reads `image` back as top-down RGBA8 rows.
    private func pixels(of image: CGImage) -> [[RGBA]] {
        let w = image.width, h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (0..<h).map { y in
            (0..<w).map { x in
                let i = (y * w + x) * 4
                return RGBA(r: buffer[i], g: buffer[i + 1], b: buffer[i + 2], a: buffer[i + 3])
            }
        }
    }

    private func isBlack(_ p: RGBA) -> Bool { p.r <= 1 && p.g <= 1 && p.b <= 1 }

    @Test("Padding at the bottom differs only in the padded strip")
    func bottomPadding() throws {
        let a = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        let b = makeImage(width: 40, height: 32, patternWidth: 40, patternHeight: 30)
        let diff = try #require(ImageDiffRenderer.difference(a, b, amplify: false))
        #expect(diff.width == 40)
        #expect(diff.height == 32)

        let rows = pixels(of: diff)
        for y in 0..<30 {
            for x in 0..<40 {
                #expect(isBlack(rows[y][x]), "overlap pixel (\(x), \(y)) should match: \(rows[y][x])")
            }
        }
        for y in 30..<32 {
            for x in 0..<40 {
                #expect(!isBlack(rows[y][x]) && rows[y][x].a == 255,
                        "padded pixel (\(x), \(y)) should be hatched: \(rows[y][x])")
            }
        }
    }

    @Test("Padding on the right (and argument order) is handled the same way")
    func rightPadding() throws {
        let wide = makeImage(width: 45, height: 30, patternWidth: 40, patternHeight: 30)
        let narrow = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        let diff = try #require(ImageDiffRenderer.difference(wide, narrow, amplify: false))
        #expect(diff.width == 45)
        #expect(diff.height == 30)

        let rows = pixels(of: diff)
        for y in 0..<30 {
            for x in 0..<40 { #expect(isBlack(rows[y][x])) }
            for x in 40..<45 { #expect(!isBlack(rows[y][x])) }
        }
    }

    @Test("An image both wider and taller hatches the right and bottom strips")
    func widerAndTaller() throws {
        let big = makeImage(width: 30, height: 25, patternWidth: 20, patternHeight: 20)
        let small = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 20)
        let diff = try #require(ImageDiffRenderer.difference(small, big, amplify: false))
        #expect(diff.width == 30 && diff.height == 25)
        let rows = pixels(of: diff)
        for y in 0..<25 {
            for x in 0..<30 {
                let inOverlap = x < 20 && y < 20
                #expect(isBlack(rows[y][x]) == inOverlap, "pixel (\(x), \(y)): \(rows[y][x])")
            }
        }
    }

    @Test("The amplified (on-screen) path keeps the canvas size and highlights real changes")
    func amplified() throws {
        let a = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 20)
        let b = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 10) // bottom half white
        let diff = try #require(ImageDiffRenderer.difference(a, b, amplify: true))
        #expect(diff.width == 20 && diff.height == 20)
        let rows = pixels(of: diff)
        func brightness(_ p: RGBA) -> Int { Int(p.r) + Int(p.g) + Int(p.b) }
        let unchanged = rows[0..<10].joined().map(brightness).max() ?? 0
        let changed = rows[10..<20].joined().map(brightness).reduce(0, +) / 200
        #expect(changed > unchanged, "changed rows should glow brighter than matching rows")
    }

    @Test("Identical images of the same size produce no difference and no hatch")
    func identicalImages() throws {
        let a = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 20)
        let diff = try #require(ImageDiffRenderer.difference(a, a, amplify: false))
        #expect(pixels(of: diff).joined().allSatisfy(isBlack))
    }

    @Test("A 2x (144 dpi) image and a 1x image with the same pixels compare one-to-one")
    func mixedResolution() throws {
        let cg = makeImage(width: 24, height: 16, patternWidth: 24, patternHeight: 16)

        let retinaRep = NSBitmapImageRep(cgImage: cg)
        retinaRep.size = NSSize(width: 12, height: 8)   // 144 dpi: half as many points as pixels
        let retina = NSImage(size: retinaRep.size)
        retina.addRepresentation(retinaRep)
        let standard = NSImage(cgImage: cg, size: NSSize(width: 24, height: 16))

        #expect(retina.pixelSize == CGSize(width: 24, height: 16))
        let decoded = try #require(ImageDiffRenderer.cgImage(from: retina))
        #expect(decoded.width == 24 && decoded.height == 16)

        let diff = try #require(ImageDiffRenderer.difference(retina, standard, amplify: false))
        #expect(diff.pixelSize == CGSize(width: 24, height: 16))
        let rendered = try #require(ImageDiffRenderer.cgImage(from: diff))
        #expect(pixels(of: rendered).joined().allSatisfy(isBlack))
    }

    @Test("The rendered image reports its real pixel size, not one scaled for a Retina screen")
    func renderedImageKeepsItsPixelSize() throws {
        let cg = makeImage(width: 12, height: 8, patternWidth: 12, patternHeight: 8)
        let image = ImageDiffRenderer.bitmapImage(cg)
        let rendered = try #require(ImageDiffRenderer.difference(image, image))
        #expect(rendered.pixelSize == CGSize(width: 12, height: 8))
        // Only a bitmap rep keeps that size on a 2x screen, which the CI Mac doesn't have.
        #expect(rendered.representations.allSatisfy { $0 is NSBitmapImageRep })
    }

    @Test("Uncovered canvas regions are the right strip and the strip under the overlap")
    func uncoveredRects() {
        let canvas = CGRect(x: 0, y: 0, width: 100, height: 80)
        // Overlap 60×50 pinned top-left (Core Image coordinates: bottom-left origin).
        let overlap = CGRect(x: 0, y: 30, width: 60, height: 50)
        let rects = ImageDiffRenderer.uncoveredRects(canvas: canvas, overlap: overlap)
        #expect(rects == [CGRect(x: 60, y: 0, width: 40, height: 80),
                          CGRect(x: 0, y: 0, width: 60, height: 30)])
        #expect(ImageDiffRenderer.uncoveredRects(canvas: canvas, overlap: canvas).isEmpty)
    }

    private func makeSolidImage(width: Int, height: Int, rgba: RGBA) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = rgba.r
            pixels[i + 1] = rgba.g
            pixels[i + 2] = rgba.b
            pixels[i + 3] = rgba.a
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    @Test("Subtle pixel changes glow instead of being crushed to pure black when amplified")
    func subtleChangesGlowWhenAmplified() throws {
        let a = makeSolidImage(width: 8, height: 8, rgba: RGBA(r: 100, g: 100, b: 100, a: 255))
        let b = makeSolidImage(width: 8, height: 8, rgba: RGBA(r: 108, g: 100, b: 100, a: 255))
        let diff = try #require(ImageDiffRenderer.difference(a, b, amplify: true))
        let pixel = pixels(of: diff)[0][0]
        #expect(pixel.r >= 40, "an 8/255 channel change should lift into visible brightness, got \(pixel)")
        #expect(pixel.g == 0 && pixel.b == 0 && pixel.a == 255)
    }

    @Test("Identical semi-transparent images produce pure black with no false glow")
    func identicalSemitransparentImagesAreBlack() throws {
        // 50% premultiplied white: previously CIDifferenceBlendMode produced bright non-black output.
        let translucent = makeSolidImage(width: 8, height: 8, rgba: RGBA(r: 128, g: 128, b: 128, a: 128))
        for amplify in [false, true] {
            let diff = try #require(ImageDiffRenderer.difference(translucent, translucent, amplify: amplify))
            #expect(pixels(of: diff).joined().allSatisfy { isBlack($0) && $0.a == 255 })
        }
    }

    @Test("Alpha-only changes on black pixels are visible instead of rendering black")
    func alphaOnlyDifferenceOnBlackIsVisible() throws {
        let transparent = makeSolidImage(width: 8, height: 8, rgba: RGBA(r: 0, g: 0, b: 0, a: 0))
        let opaqueBlack = makeSolidImage(width: 8, height: 8, rgba: RGBA(r: 0, g: 0, b: 0, a: 255))
        for amplify in [false, true] {
            let diff = try #require(ImageDiffRenderer.difference(transparent, opaqueBlack, amplify: amplify))
            let pixel = pixels(of: diff)[0][0]
            #expect(pixel.r == 255 && pixel.g == 255 && pixel.b == 255 && pixel.a == 255,
                    "alpha change from 0 to 255 should glow white, got \(pixel)")
        }
    }

    @Test("Display P3 changes outside the sRGB gamut are not clamped into a false match")
    func wideGamutDifferenceIsVisible() throws {
        // Pure P3 reds both lie outside sRGB: converted to 8-bit sRGB first, both clamp to the
        // same (255, 0, 0) and the change would vanish.
        func p3Red(_ red: UInt8) -> CGImage {
            let pixels: [UInt8] = Array(repeating: [red, 0, 0, 255], count: 16).flatMap { $0 }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            return CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let a = p3Red(255), b = p3Red(235)
        for amplify in [false, true] {
            let diff = try #require(ImageDiffRenderer.difference(a, b, amplify: amplify))
            #expect(!isBlack(pixels(of: diff)[0][0]), "an out-of-sRGB P3 change must not render black")
        }
        // Identical wide-gamut images still render black.
        let same = try #require(ImageDiffRenderer.difference(a, a, amplify: true))
        #expect(pixels(of: same).joined().allSatisfy(isBlack))
    }

    @Test("The render counts changed overlap pixels and darkens those within the tolerance")
    func changedPixelCountAndTolerance() throws {
        // 4×4 gray; B nudges pixel (0, 0) by 2/255 (noise) and pixel (3, 2) by 60/255 (an edit).
        var bytes = [UInt8](repeating: 100, count: 4 * 4 * 4)
        for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
        func image(_ data: [UInt8]) -> CGImage {
            let provider = CGDataProvider(data: Data(data) as CFData)!
            return CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        var edited = bytes
        edited[0] = 102
        edited[(2 * 4 + 3) * 4 + 1] = 160
        let a = image(bytes), b = image(edited)

        let exact = try #require(ImageDiffRenderer.differenceWithStats(a, b, amplify: false))
        #expect(exact.stats.changedPixels == 2 && exact.stats.differingPixels == 2)
        #expect(exact.stats.comparedPixels == 16)
        #expect(pixels(of: exact.image)[0][0] == RGBA(r: 2, g: 0, b: 0, a: 255), "exact render shows the 2/255 nudge")

        let tolerant = try #require(ImageDiffRenderer.differenceWithStats(a, b, amplify: true, tolerance: 0.02))
        #expect(tolerant.stats.changedPixels == 1 && tolerant.stats.differingPixels == 2)
        let rows = pixels(of: tolerant.image)
        #expect(rows[0][0] == RGBA(r: 0, g: 0, b: 0, a: 255), "noise within tolerance renders black")
        #expect(rows[2][3].g > 100, "the real edit still glows: \(rows[2][3])")
        // The plain `difference` call is the exact (tolerance 0) render.
        let plain = try #require(ImageDiffRenderer.difference(a, b, amplify: true))
        #expect(pixels(of: plain)[0][0].r > 0)
    }

    @Test("A size mismatch counts only the overlap, never the hatched strip")
    func changedPixelCountIgnoresHatch() throws {
        let a = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        let b = makeImage(width: 45, height: 32, patternWidth: 40, patternHeight: 30)
        let result = try #require(ImageDiffRenderer.differenceWithStats(a, b, amplify: false))
        #expect(result.image.width == 45 && result.image.height == 32)
        #expect(result.stats.comparedPixels == 40 * 30)
        #expect(result.stats.changedPixels == 0)
        #expect(result.stats.summary(sizesDiffer: true) == "Overlap is pixel-identical")
    }

    private func size(_ width: Double, _ height: Double, bits: Int = 32) -> DecodedSize {
        DecodedSize(width: width, height: height, bitsPerPixel: bits)
    }

    @Test("Memory counts both images, the comparison, and a canvas larger than the overlap")
    func renderMemory() {
        #expect(ImageDiffRenderer.renderBytes(size(10, 10), size(10, 10)) == 100 * (4 + 4 + 20))
        #expect(ImageDiffRenderer.renderBytes(size(10, 10, bits: 64), size(10, 10, bits: 1)) == 100 * (8 + 4 + 20))
        #expect(ImageDiffRenderer.renderBytes(size(10, 1), size(1, 10)) == 40 + 40 + 20 + 400)
    }

    @Test("A pair of 100-megapixel photos is still compared; 40,000-pixel squares are not")
    func memoryLimit() {
        let limit = Double(ImageDiffRenderer.maximumBytes)
        #expect(ImageDiffRenderer.renderBytes(size(11648, 8736), size(11648, 8736)) <= limit)
        #expect(ImageDiffRenderer.renderBytes(size(40000, 40000, bits: 1), size(40000, 40000, bits: 1)) > limit)
    }

    @Test("A pair over the limit is compared once the user allows it")
    func allowedPairIsCompared() throws {
        // A long strip each, whose pixels in common would need more than the limit.
        let provider = try #require(CGDataProvider(data: Data(count: 50_000_000) as CFData))
        let huge = try #require(CGImage(width: 200_000, height: 2_000, bitsPerComponent: 1, bitsPerPixel: 1,
                                        bytesPerRow: 25_000, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                        provider: provider,
                                        decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let image = ImageDiffRenderer.bitmapImage(huge)
        #expect(ImageDiffRenderer.isTooLarge(image, image))
        var polls = 0
        let stop = { polls += 1; return true }
        #expect(ImageDiffRenderer.differenceWithStats(huge, huge, shouldStop: stop) == nil)
        #expect(ImageDiffRenderer.differenceWithStats(image, image, shouldStop: stop) == nil)
        #expect(polls == 0, "refused before any work")
        #expect(ImageDiffRenderer.differenceWithStats(image, image, allowsAnySize: true, shouldStop: stop) == nil)
        #expect(polls == 1, "allowed, then stopped before decoding")

        let a = ImageDiffRenderer.bitmapImage(makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30))
        #expect(ImageDiffRenderer.differenceWithStats(a, a, maximumBytes: 1) == nil)
        let allowed = try #require(ImageDiffRenderer.differenceWithStats(a, a, allowsAnySize: true, maximumBytes: 1))
        #expect(allowed.stats.comparedPixels == 1200 && allowed.reduction == 1)
    }

    @Test("A result too large to draw is halved, and still shows and counts every change")
    func halvedOutput() throws {
        let a = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        var bytes = try #require(a.dataProvider?.data as Data?)
        bytes[(17 * 40 + 33) * 4] ^= 0x80
        let space = try #require(a.colorSpace)
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let b = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 160,
                                     space: space, bitmapInfo: a.bitmapInfo, provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let result = try #require(ImageDiffRenderer.differenceWithStats(a, b, maximumOutputPixels: 100))
        #expect(result.image.width == 10 && result.image.height == 8 && result.reduction == 4)
        #expect(result.stats.changedPixels == 1 && result.stats.comparedPixels == 1200)
        let rows = pixels(of: result.image)
        for y in 0..<8 {
            for x in 0..<10 { #expect(isBlack(rows[y][x]) == !(x == 33 / 4 && y == 17 / 4), "\(x), \(y)") }
        }

        // With sizes that differ, the hatch keeps its place on the halved canvas.
        let wide = makeImage(width: 80, height: 30, patternWidth: 40, patternHeight: 30)
        let hatched = try #require(ImageDiffRenderer.differenceWithStats(a, wide, maximumOutputPixels: 200))
        #expect(hatched.image.width == 20 && hatched.image.height == 8)
        let row = pixels(of: hatched.image)[3]
        #expect(isBlack(row[9]) && !isBlack(row[10]) && !isBlack(row[19]))
    }

    @Test("Pixels read in bands are the same as pixels read at once", arguments: [255, 0] as [UInt8])
    func bandedPixels(firstAlpha: UInt8) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let source = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        var bytes = try #require(source.dataProvider?.data as Data?)
        // Transparent where every band starts, once as a red glow, or an image without alpha.
        if firstAlpha == 0 { for y in 0..<30 { bytes.replaceSubrange(y * 160..<y * 160 + 4, with: [y == 0 ? 255 : 0, 0, 0, 0]) } }
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let alpha: CGImageAlphaInfo = firstAlpha == 0 ? .premultipliedLast : .noneSkipLast
        let image = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 160,
                                         space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                                         provider: provider,
                                         decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        func read(rowsPerBand rows: Int) -> [UInt16]? {
            ImageDiffRenderer.topLeftRGBA16(of: image, width: 37, height: 26, colorSpace: space,
                                            maximumBandBytes: rows * 37 * 8)
        }
        let whole = try #require(read(rowsPerBand: 26))
        #expect(whole[3] == UInt16(firstAlpha) * 257)
        for y in 0..<26 {
            // How a glow's color is read is up to Core Graphics.
            for x in 0..<37 where bytes[(y * 40 + x) * 4 + 3] != 0 || y > 0 {
                let expected = (0..<4).map { UInt16(bytes[(y * 40 + x) * 4 + $0]) * 257 }
                #expect(Array(whole[(y * 37 + x) * 4..<(y * 37 + x) * 4 + 4]) == expected, "\(x), \(y)")
            }
        }
        for rows in [1, 4, 25] { #expect(read(rowsPerBand: rows) == whole, "\(rows) rows a band") }
    }

    @Test("A band that Core Graphics leaves undrawn is a failure, not two identical images")
    func undrawnBand() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = makeImage(width: 40, height: 30, patternWidth: 40, patternHeight: 30)
        for undrawn in 0...3 {
            var band = 0
            let pixels = ImageDiffRenderer.topLeftRGBA16(of: image, width: 40, height: 30, colorSpace: space,
                                                         maximumBandBytes: 10 * 320, draw: { context, image, rect in
                if band != undrawn { context.draw(image, in: rect) }
                band += 1
            })
            #expect((pixels == nil) == (undrawn < 3), "band \(undrawn)")
        }
        var polls = 0
        #expect(ImageDiffRenderer.topLeftRGBA16(of: image, width: 40, height: 30, colorSpace: space,
                                                maximumBandBytes: 320, shouldStop: { polls += 1; return polls > 2 }) == nil)
        #expect(polls == 3, "stops between bands")
    }

    @Test("Results are halved only past what macOS draws")
    func outputHalvings() {
        func halvings(_ width: Double, _ height: Double) -> Int {
            ImageDiffRenderer.outputHalvings(canvas: CGSize(width: width, height: height))
        }
        #expect(halvings(16320, 12240) == 0 && halvings(20000, 10000) == 0)
        #expect(halvings(20001, 10000) == 1 && halvings(16384, 16384) == 1 && halvings(40000, 40000) == 2)
        #expect(halvings(0, 0) == 0 && halvings(.infinity, 5) == 0 && halvings(.nan, 5) == 0)
    }

    @Test("The memory bar shows what this Mac covers and what is missing")
    func memoryNeedShares() {
        let gigabyte = Double(1 << 30)
        let over = MemoryNeed(needed: 48 * gigabyte, installed: 16 * gigabyte)
        #expect(abs(over.shares.covered - 1.0 / 3) < 0.0001 && abs(over.shares.missing - 2.0 / 3) < 0.0001)
        let fits = MemoryNeed(needed: 6 * gigabyte, installed: 24 * gigabyte)
        #expect(fits.shares.covered == 0.25 && fits.shares.missing == 0)
        #expect(over.canBeAllowed && fits.canBeAllowed)
        #expect(MemoryNeed(needed: 64 * gigabyte, installed: 16 * gigabyte).canBeAllowed)
        #expect(!MemoryNeed(needed: 65 * gigabyte, installed: 16 * gigabyte).canBeAllowed)
        #expect(!MemoryNeed(needed: .nan, installed: 16 * gigabyte).canBeAllowed)
    }

    @Test("Memory amounts round up")
    func memoryNeedText() {
        let gigabyte = Double(1 << 30), locale = Locale(identifier: "en_US")
        #expect(MemoryNeed.text(4 * gigabyte + 1, locale: locale) == "4.1 GB")
        #expect(MemoryNeed.text(8 * gigabyte, locale: locale) == "8 GB")
        #expect(MemoryNeed.text(47.68 * gigabyte, locale: locale) == "48 GB")
    }

    @Test("Large work runs one call at a time")
    func oneAtATime() async {
        final class Counter: Sendable { let running = Atomic<Int>(0), most = Atomic<Int>(0) }
        let counter = Counter(), work = LargeWork("test")
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await work.run {
                        let now = counter.running.add(1, ordering: .relaxed).newValue
                        counter.most.max(now, ordering: .relaxed)
                        Thread.sleep(forTimeInterval: 0.01)
                        counter.running.subtract(1, ordering: .relaxed)
                    }
                }
            }
        }
        #expect(counter.most.load(ordering: .relaxed) == 1)
    }

    @Test("A render stops at every step, never building the canvas for nobody")
    func stopsAtEveryStep() {
        let wide = makeImage(width: 8, height: 1, patternWidth: 8, patternHeight: 1)
        let tall = makeImage(width: 1, height: 8, patternWidth: 1, patternHeight: 8)
        var polls = 0
        #expect(ImageDiffRenderer.differenceWithStats(wide, tall, shouldStop: { polls += 1; return false }) != nil)
        // Before and after each image, for the one shared row, and before the canvas.
        #expect(polls == 6)
        for step in 1...polls {
            var count = 0
            let result = ImageDiffRenderer.differenceWithStats(wide, tall, shouldStop: { count += 1; return count >= step })
            #expect(result == nil && count >= step)
        }
    }

    @Test("Images over the limit are refused before they are drawn")
    func hugeImagesAreRefused() {
        final class Drawn: @unchecked Sendable { var value = false }
        let drawn = Drawn()
        let huge = NSImage(size: CGSize(width: 100_000, height: 100_000), flipped: false) { _ in
            drawn.value = true
            return false
        }
        let small = ImageDiffRenderer.bitmapImage(makeImage(width: 4, height: 4, patternWidth: 4, patternHeight: 4))
        #expect(ImageDiffRenderer.isTooLarge(huge, small))
        #expect(ImageDiffRenderer.isTooLarge(small, huge))
        #expect(!ImageDiffRenderer.isTooLarge(small, small))
        #expect(ImageDiffRenderer.isTooLarge(small, small, besides: huge))
        #expect(ImageDiffRenderer.differenceWithStats(huge, small) == nil)
        #expect(!drawn.value)
    }

    @Test("A very wide image and a very tall one never build their enormous shared canvas")
    func hugeCanvasIsBounded() {
        let need = ImageDiffRenderer.renderBytes(size(60_000, 1), size(1, 60_000))
        #expect(need <= Double(ImageDiffRenderer.maximumOutputPixels * 4 + 1_000_000))
    }

    @Test("A render told to stop gives up instead of returning a partial image")
    func stoppedRenderReturnsNil() {
        let a = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 20)
        let b = makeImage(width: 20, height: 20, patternWidth: 20, patternHeight: 10)
        #expect(ImageDiffRenderer.differenceWithStats(a, b, shouldStop: { true }) == nil)
        var polls = 0
        // Stops partway through the rows, after decoding has finished.
        let partial = ImageDiffRenderer.differenceWithStats(a, b, shouldStop: {
            polls += 1
            return polls > 5
        })
        #expect(partial == nil)
        #expect(ImageDiffRenderer.differenceWithStats(a, b) != nil)
    }
}
