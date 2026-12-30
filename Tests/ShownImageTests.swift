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

    private func expectQuarters(_ shown: ShownImage, tolerance: Int = 2,
                                sourceLocation: SourceLocation = #_sourceLocation) throws {
        let sampler = try PixelSampler(a: shown.drawn, b: nil)
        let size = shown.drawn.pixelSize
        for (i, color) in Self.colors.enumerated() {
            let x = Int(size.width * (i % 2 == 0 ? 0.25 : 0.75)), y = Int(size.height * (i / 2 == 0 ? 0.25 : 0.75))
            let seen = try #require(sampler.colors(at: PixelPoint(x: x, y: y)).a).bytes
            let difference = max(abs(seen.r - Int(color[0])), abs(seen.g - Int(color[1])), abs(seen.b - Int(color[2])))
            #expect(difference <= tolerance,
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
        }
        #expect(ImageDecoder.image(from: good)?.pixelSize == CGSize(width: 40, height: 20))
    }

    @Test("An image macOS can draw is drawn itself")
    func untouched() throws {
        let data = try file([quarters(width: 40, height: 20)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = ImageReducer.shown(image, from: data, halvings: ImageReducer.halvings(for: image, maximumDrawnBytes: 3200))
        #expect(shown.drawn === image && shown.reduction == CGSize(width: 1, height: 1))
    }

    @Test("A larger one is drawn from a smaller copy, and keeps its own size", arguments: [false, true])
    func halved(deep: Bool) throws {
        let data = try file([quarters(width: 402, height: 200, deep: deep)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let halvings = ImageReducer.halvings(for: image, maximumDrawnBytes: 402 * 200 * (deep ? 8 : 4) - 1)
        let shown = ImageReducer.shown(image, from: data, halvings: halvings)
        #expect(shown.drawn.pixelSize == CGSize(width: 201, height: 100))
        #expect(shown.pixelSize == CGSize(width: 402, height: 200) && shown.naturalSize == image.size)
        #expect(shown.reduction == CGSize(width: 2, height: 2))
        try expectQuarters(shown)
    }

    @Test("One too large to decode whole is read as a smaller copy, or not at all")
    func streamed() throws {
        let data = try file([quarters(width: 800, height: 404)], as: .png)
        let image = try #require(ImageDecoder.image(from: data))
        let decoded = 800 * 404 * 4
        func shown(_ maximumBytes: Int) -> ShownImage {
            ImageReducer.shown(image, from: data, halvings: 1, maximumBytes: maximumBytes)
        }
        for (limit, width) in [(decoded * 3 / 2, 400), (decoded * 3 / 2 - 1, 200), (decoded * 9 / 20 - 1, 100)] {
            let shown = shown(limit)
            #expect(shown.drawn.pixelSize.width == CGFloat(width), "\(limit)")
            #expect(shown.pixelSize == CGSize(width: 800, height: 404))
            #expect(abs(shown.reduction.height * shown.drawn.pixelSize.height - 404) < 0.001)
            try expectQuarters(shown)
        }
        #expect(shown(decoded * 3 / 20 - 1).isTooLarge && !shown(decoded * 3 / 20 + 1).isTooLarge)
    }

    @Test("Two images share the memory macOS draws both sides with")
    func pairLimits() {
        func image(_ width: Int, _ height: Int, bitsPerSample: Int = 8) -> NSImage {
            let rep = NSCustomImageRep(size: CGSize(width: 10, height: 10), flipped: false) { _ in true }
            rep.pixelsWide = width
            rep.pixelsHigh = height
            rep.bitsPerSample = bitsPerSample
            let image = NSImage(size: rep.size)
            image.addRepresentation(rep)
            return image
        }
        let small = image(1000, 1000), middle = image(15_000, 10_000), large = image(20_000, 10_000)
        func limits(_ a: NSImage?, _ b: NSImage?) -> [Int] {
            let limits = ImageReducer.maximumDrawnBytes(a, b)
            return [limits.a, limits.b]
        }
        #expect(limits(large, nil) == [800_000_000, 500_000_000])
        #expect(limits(large, small) == [800_000_000, 500_000_000])
        #expect(limits(small, image(10_000, 10_000)) == [600_000_000, 800_000_000])
        #expect(limits(middle, middle) == [500_000_000, 500_000_000])
        func halvings(_ a: NSImage?, _ b: NSImage?) -> [Int] {
            let halvings = ImageReducer.halvings(a, b)
            return [halvings.a, halvings.b]
        }
        #expect(halvings(small, middle) == [0, 0] && halvings(middle, nil) == [0, 0] && halvings(nil, nil) == [0, 0])
        #expect(halvings(middle, middle) == [1, 1])
        #expect(halvings(image(14_000, 10_000), image(12_000, 10_000)) == [1, 0])
        let deep = image(12_000, 10_000, bitsPerSample: 16)
        #expect(halvings(deep, image(12_000, 10_000)) == [1, 1], "One size gets one detail")
    }

    @Test("A photo is copied as it is read", arguments: [UTType.jpeg, .heic])
    func photos(type: UTType) throws {
        let data = try file([quarters(width: 800, height: 400)], as: type)
        let image = try #require(ImageDecoder.image(from: data))
        let decoded = 800 * 400 * 4
        for (limit, width) in [(decoded, 400), (decoded / 2, 200), (decoded / 5, 100)] {
            let shown = ImageReducer.shown(image, from: data, halvings: 1, maximumBytes: limit, maximumWholeBytes: 1)
            #expect(shown.drawn.pixelSize == CGSize(width: width, height: width / 2) && !shown.isTooLarge)
            #expect(shown.pixelSize == CGSize(width: 800, height: 400))
            try expectQuarters(shown, tolerance: 6)
        }
    }

    @Test("A side of the same size is copied at the detail of the other one")
    func matchingDetail() throws {
        let png = try file([quarters(width: 800, height: 400)], as: .png)
        let photo = try file([quarters(width: 800, height: 400)], as: .jpeg)
        let small = try file([quarters(width: 400, height: 200)], as: .png)
        func load(_ data: Data, _ halvings: Int) throws -> LoadedImage {
            try #require(LoadedImage(ImageDecoder.image(from: data), data: data, halvings: halvings))
        }
        let coarse = try load(png, 2), fine = try load(photo, 1), other = try load(small, 0)
        #expect(coarse.shown.drawn.pixelSize.width == 200 && fine.shown.drawn.pixelSize.width == 400)
        #expect(fine.matching(coarse, data: photo) { false }.shown.drawn.pixelSize == CGSize(width: 200, height: 100))
        #expect(coarse.matching(fine, data: png) { false }.shown.drawn === coarse.shown.drawn)
        #expect(other.matching(coarse, data: small) { false }.shown.drawn === other.shown.drawn)
    }

    @Test("A format that is always decoded whole is copied at the first size that can be drawn, or not at all")
    func decodedWhole() throws {
        let data = try file([quarters(width: 400, height: 200)], as: .bmp)
        let image = try #require(ImageDecoder.image(from: data))
        let decoded = 400 * 200 * 4
        func shown(_ maximumWholeBytes: Int) -> ShownImage {
            ImageReducer.shown(image, from: data, halvings: 1, maximumBytes: 1, maximumWholeBytes: maximumWholeBytes)
        }
        #expect(shown(decoded * 23 / 10).drawn.pixelSize == CGSize(width: 200, height: 100))
        try expectQuarters(shown(decoded * 23 / 10))
        #expect(shown(decoded * 23 / 10 - 1).isTooLarge)
        #expect(shown(decoded * 23 / 10 - 1).pixelSize == CGSize(width: 400, height: 200))
    }

    @Test("An image of any color is copied, as the check for a copy left empty has its own", arguments: [false, true])
    func markColor(deep: Bool) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: deep ? 16 : 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let gray = CGFloat(0x5A) / 255
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [gray, gray, gray, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let data = try file([#require(context.makeImage())], as: .tiff)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = ImageReducer.shown(image, from: data, halvings: 1)
        #expect(!shown.isTooLarge && shown.drawn.pixelSize == CGSize(width: 200, height: 100))
        let seen = try #require(PixelSampler(a: shown.drawn, b: nil).colors(at: PixelPoint(x: 0, y: 0)).a).bytes
        #expect(seen.r == 0x5A && seen.g == 0x5A && seen.b == 0x5A)
    }

    @Test("A copy that Core Graphics draws nothing into is refused", arguments: [false, true])
    func nothingDrawn(deep: Bool) throws {
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
                                                      getBytesAtPosition: { _, _, _, _ in 0 }, releaseInfo: nil)
        let bytes = deep ? 8 : 4
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try #require(CGDataProvider(directInfo: nil, size: off_t(400 * 200 * bytes), callbacks: &callbacks))
        let empty = try #require(CGImage(
            width: 400, height: 200, bitsPerComponent: bytes * 2, bitsPerPixel: bytes * 8, bytesPerRow: 400 * bytes,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        #expect(ImageReducer.redrawn(empty, halvings: 1) == nil)
    }

    @Test("The copy of a photo turned upright is upright too, and is made within a limit")
    func turned() throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil))
        // Stored a half turn from how it is shown.
        CGImageDestinationAddImage(destination, try #require(ImageDecoder.upright(quarters(width: 400, height: 200), orientation: .down)),
                                   [kCGImagePropertyOrientation: CGImagePropertyOrientation.down.rawValue] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let image = try #require(ImageDecoder.image(from: data as Data))
        let shown = ImageReducer.shown(image, from: data as Data, halvings: 1)
        #expect(shown.drawn.pixelSize == CGSize(width: 200, height: 100))
        try expectQuarters(shown)
        #expect(ImageReducer.shown(image, from: data as Data, halvings: 1, maximumBytes: 400 * 200 * 4 - 1).isTooLarge)
    }

    @Test("The copy is of the version that is compared when a file holds several")
    func largestVersion() throws {
        let data = try file([quarters(width: 80, height: 40), quarters(width: 400, height: 160)], as: .tiff)
        let image = try #require(ImageDecoder.image(from: data))
        #expect(image.pixelSize == CGSize(width: 400, height: 160))
        let shown = ImageReducer.shown(image, from: data, halvings: 2)
        #expect(shown.drawn.pixelSize == CGSize(width: 100, height: 40))
        try expectQuarters(shown)
    }

    @Test("Of versions with one size, the copy is of the deepest, which is the one compared")
    func deepestVersion() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let plain = try #require(CGContext(data: nil, width: 400, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let data = try file([plain, quarters(width: 400, height: 160, deep: true)], as: .tiff)
        let image = try #require(ImageDecoder.image(from: data))
        let shown = ImageReducer.shown(image, from: data, halvings: 1)
        #expect(shown.drawn.pixelSize == CGSize(width: 200, height: 80))
        try expectQuarters(shown)
    }
}
