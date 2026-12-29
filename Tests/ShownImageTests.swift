import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Differentialis

/// Damaged files, and the smaller copies that images too large for macOS are drawn from.
@Suite("Damaged and huge images")
struct ShownImageTests {
    private static let colors: [[UInt8]] = [[40, 90, 200, 255], [230, 160, 40, 255], [60, 170, 90, 255], [200, 60, 70, 255]]

    /// Four quarters, each in its own color, from the top left to the bottom right.
    private func quarters(width: Int, height: Int, deep: Bool = false) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (i, color) in Self.colors.enumerated() {
            context.setFillColor(try #require(CGColor(colorSpace: space, components: color.map { CGFloat($0) / 255 })))
            context.fill(CGRect(x: i % 2 * (width / 2), y: (1 - i / 2) * (height / 2), width: width / 2, height: height / 2))
        }
        return try #require(context.makeImage())
    }

    private func file(_ images: [CGImage], as type: UTType) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(destination, image, nil) }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func expectQuarters(_ shown: ShownImage, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let sampler = try PixelSampler(a: shown.drawn, b: nil)
        let size = shown.drawn.pixelSize
        for (i, color) in Self.colors.enumerated() {
            let x = Int(size.width * (i % 2 == 0 ? 0.25 : 0.75)), y = Int(size.height * (i / 2 == 0 ? 0.25 : 0.75))
            let seen = try #require(sampler.colors(at: PixelPoint(x: x, y: y)).a).bytes
            #expect(abs(seen.r - Int(color[0])) <= 2 && abs(seen.g - Int(color[1])) <= 2 && abs(seen.b - Int(color[2])) <= 2,
                    "quarter \(i): \(seen)", sourceLocation: sourceLocation)
        }
    }

    @Test("A file that only starts like an image can't be decoded")
    func damagedFiles() throws {
        let good = try file([quarters(width: 40, height: 20)], as: .png)
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(good.starts(with: signature))
        for damaged in [signature + Data("not an image".utf8), good.prefix(33), Data()] {
            #expect(ImageDecoder.image(from: damaged) == nil, "\(damaged.count) bytes")
            #expect(LoadedImage(damaged) == nil)
        }
        #expect(LoadedImage(good)?.shown.pixelSize == CGSize(width: 40, height: 20))
    }

    @Test("An image macOS can draw is drawn itself")
    func untouched() throws {
        let data = try file([quarters(width: 40, height: 20)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = try #require(ImageReducer.shown(image, from: data, maximumPixels: 800))
        #expect(shown.drawn === image && shown.reduction == CGSize(width: 1, height: 1))
    }

    @Test("A larger one is drawn from a smaller copy, and keeps its own size", arguments: [false, true])
    func halved(deep: Bool) throws {
        let data = try file([quarters(width: 402, height: 200, deep: deep)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = try #require(ImageReducer.shown(image, from: data, maximumPixels: 402 * 200 - 1))
        #expect(shown.drawn.pixelSize == CGSize(width: 201, height: 100))
        #expect(shown.pixelSize == CGSize(width: 402, height: 200) && shown.naturalSize == image.size)
        #expect(shown.reduction == CGSize(width: 2, height: 2))
        try expectQuarters(shown)
    }

    @Test("One too large to decode whole is read as a much smaller copy, or not at all")
    func streamed() throws {
        let data = try file([quarters(width: 800, height: 404)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = try #require(ImageReducer.shown(image, from: data, maximumPixels: 100_000, maximumBytes: 1))
        #expect(shown.drawn.pixelSize.width == 100 && (50...51).contains(shown.drawn.pixelSize.height))
        #expect(shown.pixelSize == CGSize(width: 800, height: 404))
        #expect(abs(shown.reduction.height * shown.drawn.pixelSize.height - 404) < 0.001)
        try expectQuarters(shown)
        #expect(ImageReducer.shown(image, from: data, maximumPixels: 100_000, maximumBytes: 1, maximumReadBytes: 1) == nil)
    }

    @Test("The copy is of the version that is compared when a file holds several")
    func largestVersion() throws {
        let data = try file([quarters(width: 80, height: 40), quarters(width: 400, height: 160)], as: .tiff)
        let image = try #require(ImageDecoder.image(from: data))
        #expect(image.pixelSize == CGSize(width: 400, height: 160))
        let shown = try #require(ImageReducer.shown(image, from: data, maximumPixels: 10_000, maximumBytes: 1))
        #expect(shown.drawn.pixelSize == CGSize(width: 50, height: 20))
        try expectQuarters(shown)
    }
}
