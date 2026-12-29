import AppKit
import SwiftUI
import Testing
@testable import Differentialis

/// The colors the pixel inspector reads, and that it points at the pixel the views draw there.
@Suite("Pixel inspector on real images")
struct PixelSamplerTests {
    private func space(_ name: CFString) -> CGColorSpace { CGColorSpace(name: name)! }

    /// `color(x, y)` gives each pixel's stored bytes: RGBA, not premultiplied.
    private func image(width: Int, height: Int, space: CGColorSpace? = nil,
                       color: (Int, Int) -> [UInt8]) -> NSImage {
        let bytes = (0..<height).flatMap { y in (0..<width).flatMap { x in color(x, y) } }
        let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                         space: space ?? self.space(CGColorSpace.sRGB),
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                         provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                         shouldInterpolate: false, intent: .defaultIntent)!
        return ImageDiffRenderer.bitmapImage(cg)
    }

    private func pattern(_ x: Int, _ y: Int) -> [UInt8] {
        [UInt8((x * 37 + y * 11) % 256), UInt8((x * 5 + y * 53) % 256), UInt8((x * y + 17) % 256), 255]
    }

    @Test("Values are the ones in the file, row 0 at the top")
    func fileValues() throws {
        let sampler = try PixelSampler(a: image(width: 9, height: 5, color: pattern),
                                                b: image(width: 4, height: 7) { x, y in [200, 100, 50, UInt8(40 * y)] })
        #expect(sampler.colorSpaceName == nil)
        for (x, y) in [(0, 0), (8, 0), (0, 4), (8, 4), (3, 2)] {
            let c = try #require(sampler.colors(at: PixelPoint(x: x, y: y)).a).bytes
            let p = pattern(x, y).map(Int.init)
            #expect(c == (p[0], p[1], p[2], 255), "(\(x), \(y))")
        }
        #expect(try #require(sampler.colors(at: PixelPoint(x: 1, y: 3)).b).hex == "#C8643278")
        // Only one side reaches these.
        #expect(sampler.colors(at: PixelPoint(x: 5, y: 1)).b == nil)
        #expect(sampler.colors(at: PixelPoint(x: 1, y: 6)).a == nil)
        #expect(sampler.colors(at: PixelPoint(x: -1, y: 0)).a == nil)
    }

    @Test("A pair in one color space keeps its values; a mixed pair is compared in Display P3")
    func colorSpaces() throws {
        let p3 = space(CGColorSpace.displayP3)
        let red = { (_: Int, _: Int) -> [UInt8] in [255, 0, 0, 255] }
        let same = try PixelSampler(a: image(width: 2, height: 2, space: p3, color: red),
                                             b: image(width: 2, height: 2, space: p3, color: red))
        #expect(same.colors(at: PixelPoint(x: 0, y: 0)).a?.hex == "#FF0000FF")
        #expect(same.colorSpaceName?.contains("P3") == true)

        let mixed = try PixelSampler(a: image(width: 2, height: 2, color: red),
                                              b: image(width: 2, height: 2, space: p3, color: red))
        let colors = mixed.colors(at: PixelPoint(x: 0, y: 0))
        #expect(colors.a != colors.b && colors.b?.hex == "#FF0000FF")
        #expect(mixed.colorSpaceName?.contains("P3") == true)
    }

    @Test("The magnified part keeps its place at the image's edges")
    func neighborhood() throws {
        let sampler = try PixelSampler(a: image(width: 9, height: 5, color: pattern),
                                                b: image(width: 3, height: 3, color: pattern))
        let inside = try #require(sampler.neighborhoods(of: PixelPoint(x: 4, y: 2), radius: 2).a)
        #expect(inside.frame == CGRect(x: 0, y: 0, width: 5, height: 5))
        let corner = try #require(sampler.neighborhoods(of: PixelPoint(x: 0, y: 4), radius: 2).a)
        #expect(corner.frame == CGRect(x: 2, y: 0, width: 3, height: 3))
        let cropped = try PixelSampler(a: ImageDiffRenderer.bitmapImage(corner.image), b: nil)
        #expect(cropped.colors(at: PixelPoint(x: 0, y: 2)).a == sampler.colors(at: PixelPoint(x: 0, y: 4)).a)
        // B ends before this pixel, but some of it is still in view.
        let past = sampler.neighborhoods(of: PixelPoint(x: 4, y: 1), radius: 2).b
        #expect(past?.frame == CGRect(x: 0, y: 1, width: 1, height: 3))
        #expect(sampler.neighborhoods(of: PixelPoint(x: 8, y: 1), radius: 2).b == nil)
    }

    /// Linear, so that sRGB gives each value another number.
    private func gray(_ values: [UInt8]) -> NSImage {
        ImageDiffRenderer.bitmapImage(CGImage(
            width: values.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: values.count,
            space: space(CGColorSpace.linearGray), bitmapInfo: [],
            provider: CGDataProvider(data: Data(values) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)!)
    }

    @Test("Grays are converted to sRGB, and that is said")
    func grayscale() throws {
        let sampler = try PixelSampler(a: gray([0, 20, 255]), b: gray([0, 21, 255]))
        #expect(sampler.colorSpaceName == "sRGB")
        #expect(sampler.colors(at: PixelPoint(x: 2, y: 0)).a?.hex == "#FFFFFFFF")
        let dark = sampler.colors(at: PixelPoint(x: 1, y: 0))
        let a = try #require(dark.a), b = try #require(dark.b)
        #expect(a.bytes.r == a.bytes.g && a.bytes.g == a.bytes.b)
        #expect((74...84).contains(a.bytes.r) && PixelColorDelta(from: a, to: b).isChanged)
    }

    @Test("Whatever Difference counts, the inspector shows as changed")
    func agreesWithDifference() throws {
        let p3 = space(CGColorSpace.displayP3)
        let a = image(width: 16, height: 16) { x, y in [UInt8(x * 16), UInt8(y * 16), 93, 255] }
        let source = try PixelSampler(a: a, b: nil)
        // The closest 8-bit Display P3 color to each sRGB one: nearly all are off by under one step.
        let converted = try PixelSampler(a: a, b: image(width: 1, height: 1, space: p3) { _, _ in [0, 0, 0, 255] })
        let b = image(width: 16, height: 16, space: p3) { x, y in
            let c = converted.colors(at: PixelPoint(x: x, y: y)).a!.bytes
            return [UInt8(c.r), UInt8(c.g), UInt8(c.b), 255]
        }
        #expect(source.colorSpaceName == nil)
        let sampler = try PixelSampler(a: a, b: b)
        var changed = 0
        for y in 0..<16 {
            for x in 0..<16 {
                let c = sampler.colors(at: PixelPoint(x: x, y: y))
                if PixelColorDelta(from: try #require(c.a), to: try #require(c.b)).isChanged { changed += 1 }
            }
        }
        let stats = try #require(ImageDiffRenderer.differenceWithStats(a, b)).stats
        #expect(changed == stats.changedPixels && changed > 100)
    }

    @Test("Untagged and palette images match the same sRGB colors, here and in Difference")
    func sourceSpaces() throws {
        let colors: [[UInt8]] = [[200, 100, 50], [10, 220, 130]]
        let tagged = image(width: 2, height: 1) { x, _ in colors[x] + [255] }
        let untagged = image(width: 2, height: 1, space: CGColorSpaceCreateDeviceRGB()) { x, _ in colors[x] + [255] }
        let palette = try #require(CGColorSpace(indexedBaseSpace: space(CGColorSpace.sRGB), last: 1,
                                                colorTable: colors.flatMap { $0 }))
        let indexes = try #require(CGDataProvider(data: Data([0, 1] as [UInt8]) as CFData))
        let indexed = ImageDiffRenderer.bitmapImage(try #require(CGImage(
            width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2, space: palette, bitmapInfo: [],
            provider: indexes, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)))
        for other in [untagged, indexed] {
            let sampler = try PixelSampler(a: tagged, b: other)
            #expect(sampler.colorSpaceName == nil)
            #expect(sampler.colors(at: PixelPoint(x: 0, y: 0)).b?.hex == "#C86432FF")
            #expect(sampler.colors(at: PixelPoint(x: 1, y: 0)).b?.hex == "#0ADC82FF")
            #expect(try #require(ImageDiffRenderer.differenceWithStats(tagged, other)).stats.changedPixels == 0)
        }
    }

    @Test("An enormous image is refused before it is drawn, and a stopped read gives nothing")
    func limits() {
        let huge = NSImage(size: NSSize(width: 60_000, height: 60_000))
        huge.addRepresentation(NSCustomImageRep(size: huge.size, flipped: false) { _ in
            Issue.record("drawn")
            return true
        })
        let small = image(width: 2, height: 2, color: pattern)
        #expect(throws: PixelSampler.Failure.tooLarge) { try PixelSampler(a: huge, b: nil) }
        #expect(throws: PixelSampler.Failure.tooLarge) { try PixelSampler(a: small, b: huge) }
        #expect(throws: PixelSampler.Failure.unreadable) { try PixelSampler(a: small, b: nil, shouldStop: { true }) }
        #expect(throws: PixelSampler.Failure.unreadable) { try PixelSampler(a: nil, b: nil) }
    }

    @Test("The limit counts the decoded images as well as their copies")
    func limitCountsOriginals() throws {
        let source = gray([1, 2, 3, 4])
        // 4 pixels decoded at 4 bytes, copied at 8 since the color space changes.
        #expect(throws: PixelSampler.Failure.tooLarge) { try PixelSampler(a: source, b: nil, maximumBytes: 47) }
        _ = try PixelSampler(a: source, b: nil, maximumBytes: 48)
    }

    @Test("The panel says when images are too large, rather than unreadable")
    @MainActor
    func problems() {
        #expect(PixelInspector.Reading.unavailable(.tooLarge).problem?.contains("too large") == true)
        #expect(PixelInspector.Reading.unavailable(.unreadable).problem == "Colors can’t be read")
        #expect(PixelInspector.Reading.loading.problem == nil)
    }

    @Test("Zoomed in, each pixel is where it is drawn", arguments: [false, true])
    @MainActor
    func matchesDrawingPixelByPixel(actualPixels: Bool) throws {
        // In Fit, a large image zoomed all the way in.
        let image = self.image(width: actualPixels ? 20 : 200, height: actualPixels ? 14 : 140) { x, y in
            [(x + y).isMultiple(of: 2) ? 230 : 20, x.isMultiple(of: 3) ? 220 : 40, y.isMultiple(of: 3) ? 210 : 30, 255]
        }
        let zoom = ZoomPanState()
        if actualPixels { zoom.showActualPixels() }
        zoom.zoom(by: 24)
        zoom.offset = CGSize(width: 31, height: -17)
        let viewSize = CGSize(width: 180, height: 120)
        let placement = ImagePlacement(pixelSize: image.pixelSize, naturalSize: image.size, alignedWith: nil,
                                       viewSize: viewSize, zoom: zoom, displayScale: 1)
        // The renderer blends neighboring pixels, but each stays on its own side of the middle value
        // well past its center, so this catches a drift of a quarter of a pixel.
        let drawn = try render(ZoomableImageLayer(image: ShownImage(image), zoom: zoom, viewSize: viewSize), viewSize)
        let source = try PixelSampler(a: image, b: nil)
        func isLight(_ c: (r: Int, g: Int, b: Int, a: Int)) -> [Bool] { [c.r > 125, c.g > 125, c.b > 125] }
        var checked = 0
        for y in 0..<Int(image.pixelSize.height) {
            for x in 0..<Int(image.pixelSize.width) {
                let pixel = PixelPoint(x: x, y: y)
                let r = placement.rect(of: pixel)
                guard CGRect(origin: .zero, size: viewSize).contains(r) else { continue }
                let expected = isLight(try #require(source.colors(at: pixel).a).bytes)
                for (dx, dy) in [(0, 0), (-0.25, 0), (0.25, 0), (0, -0.25), (0, 0.25)] as [(CGFloat, CGFloat)] {
                    let point = CGPoint(x: r.midX + dx * r.width, y: r.midY + dy * r.height)
                    #expect(placement.pixel(at: point, within: image.pixelSize) == pixel)
                    let seen = try #require(drawn.colors(at: PixelPoint(x: Int(point.x), y: Int(point.y))).a).bytes
                    #expect(isLight(seen) == expected, "\(pixel) at \(point): drawn \(seen)")
                }
                checked += 1
            }
        }
        #expect(checked >= 6)
    }

    /// Renders what a view draws and checks that the point in the middle of a pixel's square has
    /// that pixel's color, so the inspector can't drift from the drawing.
    @Test("The pixel under a point is the one drawn there", arguments: [false, true], [1, 2.5] as [CGFloat])
    @MainActor
    func matchesDrawing(actualPixels: Bool, factor: CGFloat) throws {
        let sizeA = CGSize(width: 12, height: 9), sizeB = CGSize(width: 8, height: 10)
        // Blocks of 8 x 8 pixels in one color, so smoothing at their centers changes nothing.
        func blocks(_ size: CGSize) -> NSImage {
            image(width: Int(size.width) * 8, height: Int(size.height) * 8) { x, y in pattern(x / 8 + 1, y / 8 + 2) }
        }
        let a = blocks(sizeA), b = blocks(sizeB)
        let zoom = ZoomPanState()
        if actualPixels { zoom.showActualPixels() }
        zoom.zoom(by: factor)
        zoom.offset = CGSize(width: 14, height: -9)
        let viewSize = CGSize(width: 180, height: 120)
        let layout = AlignedCanvasLayout([a.pixelSize, b.pixelSize])

        for image in [a, b] {
            let other = image === a ? b : a
            let shared = ImagePlacement(layout: layout, viewSize: viewSize, zoom: zoom, displayScale: 1)
            let alone = ImagePlacement(pixelSize: image.pixelSize, naturalSize: image.size, alignedWith: other.pixelSize,
                                       viewSize: viewSize, zoom: zoom, displayScale: 1)
            // The image itself, and the smaller copy that a huge one is drawn from.
            let copy = try #require(ImageDiffRenderer.cgImage(from: image).flatMap { ImageReducer.redrawn($0, halvings: 1) })
            for shown in [ShownImage(image), ShownImage(ImageDiffRenderer.bitmapImage(copy), of: image)] {
                try check(AlignedImageLayer(image: shown, layout: layout, zoom: zoom, viewSize: viewSize), image, shared, viewSize)
                try check(ZoomableImageLayer(image: shown, alignedWith: ShownImage(other), zoom: zoom, viewSize: viewSize),
                          image, alone, viewSize)
            }
        }
    }

    @MainActor
    private func render(_ view: some View, _ viewSize: CGSize) throws -> PixelSampler {
        let renderer = ImageRenderer(content: view.frame(width: viewSize.width, height: viewSize.height).clipped()
            .environment(\.displayScale, 1))
        renderer.scale = 1
        let rendered = try #require(renderer.cgImage)
        return try PixelSampler(a: ImageDiffRenderer.bitmapImage(rendered), b: nil)
    }

    @MainActor
    private func check(_ view: some View, _ image: NSImage, _ placement: ImagePlacement, _ viewSize: CGSize,
                       sourceLocation: SourceLocation = #_sourceLocation) throws {
        let drawn = try render(view, viewSize)
        let source = try PixelSampler(a: image, b: nil)
        let block = 8
        var checked = 0
        for blockY in 0..<(Int(image.pixelSize.height) / block) {
            for blockX in 0..<(Int(image.pixelSize.width) / block) {
                let r = placement.rect(of: PixelPoint(x: blockX * block + block / 2, y: blockY * block + block / 2))
                let point = r.origin
                guard point.x >= 2, point.y >= 2, point.x < viewSize.width - 2, point.y < viewSize.height - 2,
                      let pixel = placement.pixel(at: CGPoint(x: r.midX, y: r.midY), within: image.pixelSize) else { continue }
                let seen = try #require(drawn.colors(at: PixelPoint(x: Int(point.x), y: Int(point.y))).a).bytes
                let expected = try #require(source.colors(at: pixel).a).bytes
                #expect(abs(seen.r - expected.r) <= 12 && abs(seen.g - expected.g) <= 12 && abs(seen.b - expected.b) <= 12,
                        "\(pixel): drawn \(seen), read \(expected)", sourceLocation: sourceLocation)
                checked += 1
            }
        }
        #expect(checked >= 6, sourceLocation: sourceLocation)
    }
}
