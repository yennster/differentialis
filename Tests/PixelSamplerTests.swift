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
        let sampler = try #require(PixelSampler(a: image(width: 9, height: 5, color: pattern),
                                                b: image(width: 4, height: 7) { x, y in [200, 100, 50, UInt8(40 * y)] }))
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
        let same = try #require(PixelSampler(a: image(width: 2, height: 2, space: p3, color: red),
                                             b: image(width: 2, height: 2, space: p3, color: red)))
        #expect(same.colors(at: PixelPoint(x: 0, y: 0)).a?.hex == "#FF0000FF")
        #expect(same.colorSpaceName?.contains("P3") == true)

        let mixed = try #require(PixelSampler(a: image(width: 2, height: 2, color: red),
                                              b: image(width: 2, height: 2, space: p3, color: red)))
        let colors = mixed.colors(at: PixelPoint(x: 0, y: 0))
        #expect(colors.a != colors.b && colors.b?.hex == "#FF0000FF")
        #expect(mixed.colorSpaceName?.contains("P3") == true)
    }

    @Test("The magnified part keeps its place at the image's edges")
    func neighborhood() throws {
        let sampler = try #require(PixelSampler(a: image(width: 9, height: 5, color: pattern),
                                                b: image(width: 3, height: 3, color: pattern)))
        let inside = try #require(sampler.neighborhoods(of: PixelPoint(x: 4, y: 2), radius: 2).a)
        #expect(inside.frame == CGRect(x: 0, y: 0, width: 5, height: 5))
        let corner = try #require(sampler.neighborhoods(of: PixelPoint(x: 0, y: 4), radius: 2).a)
        #expect(corner.frame == CGRect(x: 2, y: 0, width: 3, height: 3))
        let cropped = try #require(PixelSampler(a: ImageDiffRenderer.bitmapImage(corner.image), b: nil))
        #expect(cropped.colors(at: PixelPoint(x: 0, y: 2)).a == sampler.colors(at: PixelPoint(x: 0, y: 4)).a)
        // B ends before this pixel, but some of it is still in view.
        let past = sampler.neighborhoods(of: PixelPoint(x: 4, y: 1), radius: 2).b
        #expect(past?.frame == CGRect(x: 0, y: 1, width: 1, height: 3))
        #expect(sampler.neighborhoods(of: PixelPoint(x: 8, y: 1), radius: 2).b == nil)
    }

    @Test("Grayscale images read as sRGB")
    func grayscale() throws {
        let gray = CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2,
                           space: space(CGColorSpace.genericGrayGamma2_2), bitmapInfo: [],
                           provider: CGDataProvider(data: Data([0, 255]) as CFData)!, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)!
        let sampler = try #require(PixelSampler(a: ImageDiffRenderer.bitmapImage(gray), b: nil))
        #expect(sampler.colorSpaceName == nil)
        #expect(sampler.colors(at: PixelPoint(x: 1, y: 0)).a?.hex == "#FFFFFFFF")
        #expect(sampler.colors(at: PixelPoint(x: 0, y: 0)).b == nil)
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
            try check(AlignedImageLayer(image: image, layout: layout, zoom: zoom, viewSize: viewSize), image, shared, viewSize)
            try check(ZoomableImageLayer(image: image, alignedWith: other, zoom: zoom, viewSize: viewSize), image, alone, viewSize)
        }
    }

    @MainActor
    private func check(_ view: some View, _ image: NSImage, _ placement: ImagePlacement, _ viewSize: CGSize,
                       sourceLocation: SourceLocation = #_sourceLocation) throws {
        let renderer = ImageRenderer(content: view.frame(width: viewSize.width, height: viewSize.height).clipped()
            .environment(\.displayScale, 1))
        renderer.scale = 1
        let rendered = try #require(renderer.cgImage)
        let drawn = try #require(PixelSampler(a: ImageDiffRenderer.bitmapImage(rendered), b: nil))
        let source = try #require(PixelSampler(a: image, b: nil))
        var checked = 0
        for blockY in 0..<(Int(image.pixelSize.height) / 8) {
            for blockX in 0..<(Int(image.pixelSize.width) / 8) {
                let r = placement.rect(of: PixelPoint(x: blockX * 8 + 4, y: blockY * 8 + 4))
                let point = CGPoint(x: r.minX, y: r.minY)
                guard point.x >= 2, point.y >= 2, point.x < viewSize.width - 2, point.y < viewSize.height - 2,
                      let pixel = placement.pixel(at: CGPoint(x: r.midX, y: r.midY), within: image.pixelSize) else { continue }
                let seen = try #require(drawn.colors(at: PixelPoint(x: Int(point.x), y: Int(point.y))).a).bytes
                let expected = try #require(source.colors(at: pixel).a).bytes
                #expect(abs(seen.r - expected.r) <= 4 && abs(seen.g - expected.g) <= 4 && abs(seen.b - expected.b) <= 4,
                        "\(pixel): drawn \(seen), read \(expected)", sourceLocation: sourceLocation)
                checked += 1
            }
        }
        #expect(checked >= 6, sourceLocation: sourceLocation)
    }
}
