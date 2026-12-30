import AppKit
import ImageIO

/// What the panes draw for an image: the image, or a smaller copy of one too large for macOS to draw.
/// Sizes, zoom, and the pixel inspector go by the size it stands for.
struct ShownImage {
    let drawn: NSImage
    /// The size, in pixels, of the image that `drawn` stands for.
    let pixelSize: CGSize
    /// That image's size in points, which Fit takes its proportions from.
    let naturalSize: CGSize
    /// Set when no copy could be made, so there is nothing to draw.
    var isTooLarge = false

    init(_ image: NSImage) {
        drawn = image
        pixelSize = image.pixelSize
        naturalSize = image.size
    }

    init(tooLarge image: NSImage) {
        self.init(image)
        isTooLarge = true
    }

    init(_ copy: NSImage, of original: NSImage) {
        drawn = copy
        pixelSize = original.pixelSize
        naturalSize = original.size
    }

    /// Each pixel of `image` stands for `reduction` pixels each way.
    init(_ image: NSImage, reduction: Int) {
        let pixels = image.pixelSize, factor = CGFloat(reduction)
        drawn = image
        pixelSize = CGSize(width: pixels.width * factor, height: pixels.height * factor)
        naturalSize = pixelSize
    }

    /// How many pixels, across and down, one pixel of `drawn` stands for.
    var reduction: CGSize {
        let pixels = drawn.pixelSize
        guard pixels.width > 0, pixels.height > 0 else { return CGSize(width: 1, height: 1) }
        return CGSize(width: pixelSize.width / pixels.width, height: pixelSize.height / pixels.height)
    }
}

/// One side of a loaded pair.
struct LoadedImage {
    /// The pixels Difference compares and the inspector reads. Usually decoded only when needed.
    let original: NSImage
    let shown: ShownImage

    init?(_ image: NSImage?, data: Data?, halvings: Int, shouldStop: () -> Bool = { false }) {
        guard let image, let data, !shouldStop() else { return nil }
        original = image
        shown = ImageReducer.shown(image, from: data, halvings: halvings)
    }

    /// Copied at the detail of `other`, when that has the same size but had to be made smaller to fit in memory.
    func matching(_ other: LoadedImage?, data: Data?, shouldStop: () -> Bool) -> LoadedImage {
        guard let other, !other.shown.isTooLarge, !shown.isTooLarge, other.original.hasPixels, original.hasPixels,
              other.original.pixelSize == original.pixelSize, other.shown.reduction.width > shown.reduction.width * 1.5
        else { return self }
        let halvings = Int(log2(other.shown.reduction.width).rounded())
        return LoadedImage(original, data: data, halvings: halvings, shouldStop: shouldStop) ?? self
    }
}

/// Makes the smaller copies of images that macOS shows nothing for, without an error.
enum ImageReducer {
    /// The most memory making one copy may take where a smaller copy takes less.
    static let maximumBytes = 2 << 30

    /// The most memory an image, or a copy, may take once drawn. An image with 16 bits per channel reaches it
    /// with half the pixels.
    static let maximumDrawnBytes = ImageDiffRenderer.maximumOutputPixels * 4

    /// The most memory the two images of a pair may take together. On an Intel Mac, a pair of 610 MB each left
    /// the second pane empty.
    static let maximumPairBytes = 1_000_000_000

    /// How much of `maximumPairBytes` each side may take: half, and what the other side leaves.
    static func maximumDrawnBytes(_ a: NSImage?, _ b: NSImage?) -> (a: Int, b: Int) {
        func limit(besides other: NSImage?) -> Int {
            let taken = other.map { $0.hasPixels ? drawnBytes($0) : 0 } ?? 0
            let left = max(Double(maximumPairBytes) - taken, Double(maximumPairBytes / 2))
            return min(maximumDrawnBytes, Int(left))
        }
        return (limit(besides: b), limit(besides: a))
    }

    /// How often each side is halved to be drawn. Two sides of one size get the same detail, or the softer one
    /// would look like a difference.
    static func halvings(_ a: NSImage?, _ b: NSImage?) -> (a: Int, b: Int) {
        let limits = maximumDrawnBytes(a, b)
        let first = a.map { halvings(for: $0, maximumDrawnBytes: limits.a) } ?? 0
        let second = b.map { halvings(for: $0, maximumDrawnBytes: limits.b) } ?? 0
        guard let a, let b, a.hasPixels, b.hasPixels, a.pixelSize == b.pixelSize else { return (first, second) }
        return (max(first, second), max(first, second))
    }

    static func halvings(for image: NSImage, maximumDrawnBytes: Int = maximumDrawnBytes) -> Int {
        guard image.hasPixels else { return 0 }
        let size = DecodedSize(image)
        return ImageDiffRenderer.outputHalvings(
            canvas: CGSize(width: size.width, height: size.height),
            maximumPixels: Int(Double(maximumDrawnBytes) / drawnBytesPerPixel(image, size)))
    }

    private static func drawnBytes(_ image: NSImage) -> Double {
        let size = DecodedSize(image)
        return size.width * size.height * drawnBytesPerPixel(image, size)
    }

    /// The memory for decoding an image whole and copying it, as a share of its decoded size. GIF takes the most
    /// of the formats measured.
    private static let wholeShare = 2.3

    /// The size in bytes of `image` as it is drawn: 4 per pixel, or 8 for more than 8 bits per channel.
    private static func drawnBytesPerPixel(_ image: NSImage, _ size: DecodedSize) -> Double {
        let isDeep = image.representations.contains { $0.bitsPerSample > 8 }
        return max(size.bytesPerPixel, isDeep ? 8 : 4)
    }

    static func shown(_ image: NSImage, from data: Data, halvings minimumHalvings: Int, maximumBytes: Int = maximumBytes,
                      maximumWholeBytes: Int = ImageDiffRenderer.maximumBytes) -> ShownImage {
        guard minimumHalvings > 0, image.hasPixels else { return ShownImage(image) }
        var halvings = minimumHalvings
        let decodedBytes = drawnBytes(image)
        let copy: CGImage?
        if ImageDecoder.isTurned(data) {
            // Its file isn't upright. It is in memory already, unless it couldn't be turned.
            copy = decodedBytes <= Double(maximumBytes)
                ? ImageDiffRenderer.cgImage(from: image).flatMap { redrawn($0, halvings: halvings) } : nil
        } else if let file = ImageFile(data, size: image.pixelSize) {
            if let shares = file.streamedShares {
                while halvings < shares.count, decodedBytes * shares[halvings - 1] > Double(maximumBytes) { halvings += 1 }
                copy = halvings <= shares.count && decodedBytes * shares[halvings - 1] <= Double(maximumBytes)
                    ? file.thumbnail(halvings: halvings) : nil
            } else {
                copy = decodedBytes * wholeShare <= Double(maximumWholeBytes)
                    ? file.whole().flatMap { redrawn($0, halvings: halvings) } : nil
            }
        } else {
            copy = nil
        }
        return copy.map { ShownImage(ImageDiffRenderer.bitmapImage($0), of: image) } ?? ShownImage(tooLarge: image)
    }

    static func halved(_ length: Int, _ halvings: Int) -> Int { (length + (1 << halvings) - 1) >> halvings }

    static func redrawn(_ image: CGImage, halvings: Int) -> CGImage? {
        let width = halved(image.width, halvings), height = halved(image.height, halvings)
        guard let context = ImageDecoder.context(for: image, width: width, height: height,
                                                 isDeep: image.bitsPerComponent > 8),
              let data = context.data else { return nil }
        // Core Graphics can draw nothing without an error, so the first pixel starts as a color without
        // alpha, which no drawn pixel is. Alpha is the last quarter of its bytes.
        let pixelBytes = context.bitsPerPixel / 8, alphaBytes = pixelBytes / 4
        let mark = [UInt8](repeating: 0x5A, count: pixelBytes - alphaBytes) + [UInt8](repeating: 0, count: alphaBytes)
        data.copyMemory(from: mark, byteCount: mark.count)
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.flush()
        guard memcmp(data, mark, mark.count) != 0 else { return nil }
        return context.makeImage()
    }
}

/// An image's file, read apart from the original and uncached, so that the whole image doesn't stay in memory.
private struct ImageFile {
    private let source: CGImageSource
    private let index: Int
    private let size: CGSize
    private static var uncached: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    /// `size` picks the image in a file that holds several, and then the deepest, as `keepLargestBitmap` does.
    init?(_ data: Data, size: CGSize) {
        guard let source = CGImageSourceCreateWithData(data as CFData, Self.uncached) else { return nil }
        func number(_ key: CFString, _ index: Int) -> Double? {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return (properties?[key] as? NSNumber)?.doubleValue
        }
        func bitsPerPixel(_ index: Int) -> Double {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let isGray = properties?[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelGray as String
            let channels = (isGray ? 1 : 3) + (number(kCGImagePropertyHasAlpha, index) == 1 ? 1 : 0)
            return (number(kCGImagePropertyDepth, index) ?? 0) * Double(channels)
        }
        let matching = (0..<CGImageSourceGetCount(source)).filter {
            number(kCGImagePropertyPixelWidth, $0) == size.width && number(kCGImagePropertyPixelHeight, $0) == size.height
        }
        self.source = source
        self.size = size
        index = matching.max { bitsPerPixel($0) < bitsPerPixel($1) }
            ?? CGImageSourceGetPrimaryImageIndex(source)
    }

    /// For a format that ImageIO makes a copy of as it reads it: the memory that takes, as a share of the decoded
    /// size, after one, two, and three halvings. Measured on macOS 26, and rounded up. Other formats, and
    /// interlaced PNGs, are decoded whole first.
    var streamedShares: [Double]? {
        switch CGImageSourceGetType(source) as String? {
        case "public.png":
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let png = properties?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            let interlace = (png?[kCGImagePropertyPNGInterlaceType] as? NSNumber)?.intValue ?? 0
            return interlace == 0 ? [1.5, 0.45, 0.15] : nil
        case "public.jpeg", "public.heic", "public.avif", "public.jpeg-2000":
            return [0.9, 0.3, 0.12]
        default:
            return nil
        }
    }

    func whole() -> CGImage? { CGImageSourceCreateImageAtIndex(source, index, Self.uncached) }

    func thumbnail(halvings: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: ImageReducer.halved(Int(max(size.width, size.height)), halvings),
        ] as CFDictionary)
    }
}
