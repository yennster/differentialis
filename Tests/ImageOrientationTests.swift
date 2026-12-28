import Testing
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Differentialis

/// EXIF/TIFF orientation, SVG routing, and Difference failure handling (issue #85).
@Suite("Image orientation and decoding")
struct ImageOrientationTests {
    private struct RGBA: Equatable { var r, g, b, a: UInt8 }

    private static let red = RGBA(r: 255, g: 0, b: 0, a: 255)
    private static let blue = RGBA(r: 0, g: 0, b: 255, a: 255)

    /// A `width × height` opaque bitmap built from top-down rows of pixels.
    private func makeImage(_ rows: [[RGBA]]) -> CGImage {
        let height = rows.count, width = rows[0].count
        var bytes: [UInt8] = []
        for row in rows { for p in row { bytes += [p.r, p.g, p.b, p.a] } }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Lossless TIFF bytes for `image`, tagged with `orientation` when given.
    private func tiffData(_ image: CGImage, orientation: CGImagePropertyOrientation?) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.tiff.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let orientation { props[kCGImagePropertyOrientation] = orientation.rawValue }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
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

    /// A stored 4 × 2 landscape image: red at the stored top-left, blue elsewhere.
    private var storedLandscape: [[RGBA]] {
        [[Self.red, Self.blue, Self.blue, Self.blue],
         [Self.blue, Self.blue, Self.blue, Self.blue]]
    }

    @Test("A rotated image too large to turn upright is refused, and an upright one isn't affected")
    func uprightMemoryLimit() throws {
        let rotated = try tiffData(makeImage(storedLandscape), orientation: .right)
        // 4 × 2 pixels at 4 bytes in the file and 8 in the upright copy, since it has alpha.
        #expect(ImageDecoder.image(from: rotated, maximumUprightBytes: 95) == nil)
        #expect(ImageDecoder.image(from: rotated, maximumUprightBytes: 96) != nil)
        let upright = try tiffData(makeImage(storedLandscape), orientation: nil)
        #expect(ImageDecoder.image(from: upright, maximumUprightBytes: 1) != nil)

        let opaqueContext = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let opaque = try tiffData(try #require(opaqueContext.makeImage()), orientation: .right)
        #expect(ImageDecoder.image(from: opaque, maximumUprightBytes: 63) == nil)
        #expect(ImageDecoder.image(from: opaque, maximumUprightBytes: 64) != nil)
    }

    @Test("A 200-megapixel portrait photo still opens; a small file holding far more doesn't")
    func uprightLimitFitsPhotos() {
        let limit = Double(ImageDecoder.maximumUprightBytes)
        let photo = DecodedSize(width: 16320, height: 12240, bitsPerPixel: 24)
        #expect(ImageDecoder.uprightBytes(photo, isDeep: false) <= limit)
        #expect(ImageDecoder.uprightBytes(DecodedSize(width: 30000, height: 30000, bitsPerPixel: 1), isDeep: false) > limit)
    }

    @Test("Orientation 6 (portrait phone photo) decodes upright with swapped size")
    func rotatedRightDecodesUpright() throws {
        let data = try tiffData(makeImage(storedLandscape), orientation: .right)
        let image = try #require(ImageDecoder.image(from: data))
        #expect(image.pixelSize == CGSize(width: 2, height: 4))

        // Orientation 6 means "rotate 90° clockwise to display": the stored top-left pixel ends
        // up at the displayed top-right.
        let cg = try #require(ImageDiffRenderer.cgImage(from: image))
        #expect(cg.width == 2 && cg.height == 4)
        let rows = pixels(of: cg)
        #expect(rows[0][1] == Self.red)
        #expect(rows[0][0] == Self.blue)
        #expect(rows[3][0] == Self.blue)
    }

    @Test("Orientation 8 decodes upright with swapped size")
    func rotatedLeftDecodesUpright() throws {
        let data = try tiffData(makeImage(storedLandscape), orientation: .left)
        let image = try #require(ImageDecoder.image(from: data))
        #expect(image.pixelSize == CGSize(width: 2, height: 4))
        // Orientation 8 means "rotate 90° counterclockwise": stored top-left → displayed bottom-left.
        let rows = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
        #expect(rows[3][0] == Self.red)
        #expect(rows[0][1] == Self.blue)
    }

    @Test("Untagged and default-orientation images keep their stored size")
    func uprightImagesUnchanged() throws {
        for orientation in [nil, CGImagePropertyOrientation.up] {
            let data = try tiffData(makeImage(storedLandscape), orientation: orientation)
            let image = try #require(ImageDecoder.image(from: data))
            #expect(image.pixelSize == CGSize(width: 4, height: 2))
            let rows = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
            #expect(rows[0][0] == Self.red)
        }
    }

    @Test("An oriented photo and its upright copy have no difference")
    func orientedMatchesUprightInDifference() throws {
        let oriented = try #require(ImageDecoder.image(
            from: try tiffData(makeImage(storedLandscape), orientation: .right)))
        // The same picture stored already upright (2 × 4, red at the top-right).
        let uprightRows: [[RGBA]] = [[Self.blue, Self.red],
                                     [Self.blue, Self.blue],
                                     [Self.blue, Self.blue],
                                     [Self.blue, Self.blue]]
        let upright = try #require(ImageDecoder.image(
            from: try tiffData(makeImage(uprightRows), orientation: nil)))
        #expect(oriented.pixelSize == upright.pixelSize)

        let diff = try #require(ImageDiffRenderer.difference(oriented, upright, amplify: false))
        let cg = try #require(ImageDiffRenderer.cgImage(from: diff))
        #expect(cg.width == 2 && cg.height == 4)
        for row in pixels(of: cg) {
            for p in row { #expect(p.r <= 1 && p.g <= 1 && p.b <= 1) }
        }
    }

    @Test("Every EXIF orientation puts the stored top-left pixel in the right place")
    func allOrientations() throws {
        // (orientation, displayed size, where the stored top-left pixel is shown as (row, column)).
        let cases: [(CGImagePropertyOrientation, CGSize, (Int, Int))] = [
            (.up, CGSize(width: 4, height: 2), (0, 0)),
            (.upMirrored, CGSize(width: 4, height: 2), (0, 3)),
            (.down, CGSize(width: 4, height: 2), (1, 3)),
            (.downMirrored, CGSize(width: 4, height: 2), (1, 0)),
            (.leftMirrored, CGSize(width: 2, height: 4), (0, 0)),
            (.right, CGSize(width: 2, height: 4), (0, 1)),
            (.rightMirrored, CGSize(width: 2, height: 4), (3, 1)),
            (.left, CGSize(width: 2, height: 4), (3, 0)),
        ]
        for (orientation, size, marker) in cases {
            let data = try tiffData(makeImage(storedLandscape), orientation: orientation)
            let image = try #require(ImageDecoder.image(from: data))
            #expect(image.pixelSize == size, "orientation \(orientation.rawValue)")
            let rows = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
            for (y, row) in rows.enumerated() {
                for (x, p) in row.enumerated() {
                    let expected = (y, x) == marker ? Self.red : Self.blue
                    #expect(p == expected, "orientation \(orientation.rawValue) at (\(y), \(x))")
                }
            }
        }
    }

    @Test("Upright copies keep 16 bits per channel and the source color space")
    func sixteenBitDepthKept() throws {
        let width = 4, height = 2
        var samples = [UInt16](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: samples.count, by: 4) {
            // Values that only differ below 8-bit precision.
            samples[i] = UInt16(1000 + i).littleEndian
            samples[i + 1] = UInt16(2000 + i).littleEndian
            samples[i + 2] = UInt16(3001 + i).littleEndian
            samples[i + 3] = UInt16.max
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let provider = try #require(CGDataProvider(data: samples.withUnsafeBytes { Data($0) } as CFData))
        let stored = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: width * 8, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                     | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let upright = try #require(ImageDecoder.upright(stored, orientation: .right))
        #expect(upright.width == 2 && upright.height == 4)
        #expect(upright.bitsPerComponent == 16)
        #expect(upright.colorSpace?.name == space.name)
    }

    @Test("A failed Difference render is an error state, not a pending one")
    func failedRenderState() {
        #expect(DiffRenderState(rendered: nil).isFailed)
        let image = NSImage(size: CGSize(width: 1, height: 1))
        let stats = PixelDifferenceStats(changedPixels: 0, differingPixels: 0, comparedPixels: 1, threshold: 0)
        let rendered = RenderedDifference(image: image, stats: stats, tolerance: 0)
        #expect(!DiffRenderState(rendered: rendered).isFailed)
        if case .ready(let shown) = DiffRenderState(rendered: rendered) {
            #expect(shown.image === image)
            #expect(shown.stats == stats)
        } else {
            Issue.record("A rendered image should be ready")
        }
    }

    @Test("Quarter-turn orientations are the ones that swap dimensions")
    func swapsDimensions() {
        let swapping: [CGImagePropertyOrientation] = [.leftMirrored, .right, .rightMirrored, .left]
        let keeping: [CGImagePropertyOrientation] = [.up, .upMirrored, .down, .downMirrored]
        #expect(swapping.allSatisfy(ImageDecoder.swapsDimensions))
        #expect(!keeping.contains(where: ImageDecoder.swapsDimensions))
    }

    @Test("File Properties reports the displayed dimensions of an oriented photo")
    func filePropertiesUseOrientedSize() throws {
        let data = try tiffData(makeImage(storedLandscape), orientation: .right)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("orientation-\(UUID().uuidString).tiff")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let props = FilePropertiesBuilder.properties(for: .file(url))
        #expect(props["Dimensions"] == "2 × 4 pixels")
    }

    @Test("SVG files open as text, other images still as images")
    func svgRoutesToText() {
        let svg = ComparisonSource.file(URL(fileURLWithPath: "/nonexistent/icon.svg"))
        #expect(svg.kind == .text)
        let blob = ComparisonSource.gitBlob(repo: URL(fileURLWithPath: "/nonexistent"), ref: "HEAD",
                                            path: "assets/Logo.SVG", label: "HEAD")
        #expect(blob.kind == .text)
        #expect(Comparison.mode(for: svg, blob) == .text)

        let png = ComparisonSource.file(URL(fileURLWithPath: "/nonexistent/icon.png"))
        #expect(png.kind == .image)
    }
}
