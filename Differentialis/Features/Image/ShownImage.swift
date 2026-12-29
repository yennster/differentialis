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

    init(_ image: NSImage) {
        drawn = image
        pixelSize = image.pixelSize
        naturalSize = image.size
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

    /// `nil` when `data` isn't an image, or is one too large to show even smaller.
    init?(_ data: Data) {
        guard let image = ImageDecoder.image(from: data), let shown = ImageReducer.shown(image, from: data) else { return nil }
        original = image
        self.shown = shown
    }
}

/// Makes the smaller copies of images that macOS shows nothing for, without an error.
enum ImageReducer {
    /// The most memory making one copy may take.
    static let maximumBytes = 2 << 30

    /// The most memory an image, or a copy, may take once drawn. An image with 16 bits per channel reaches it
    /// with half the pixels.
    static let maximumDrawnBytes = ImageDiffRenderer.maximumOutputPixels * 4

    /// The memory making a copy takes, as a share of the decoded image. Halving once decodes it whole. From two
    /// halvings on ImageIO makes the copy as it reads the file (measured on macOS 26: 0.37 and 0.1).
    private static func memoryShare(halvings: Int) -> Double {
        switch halvings {
        case ...1: 1.5
        case 2: 0.4
        default: 0.1
        }
    }

    /// `nil` when even the smallest copy would take more than `maximumBytes`, or can't be made.
    static func shown(_ image: NSImage, from data: Data, maximumDrawnBytes: Int = maximumDrawnBytes,
                      maximumBytes: Int = maximumBytes) -> ShownImage? {
        let size = DecodedSize(image)
        var halvings = ImageDiffRenderer.outputHalvings(
            canvas: CGSize(width: size.width, height: size.height),
            maximumPixels: Int(Double(maximumDrawnBytes) / size.bytesPerPixel))
        guard halvings > 0, image.hasPixels else { return ShownImage(image) }
        func fits(_ halvings: Int) -> Bool { size.bytes * memoryShare(halvings: halvings) <= Double(maximumBytes) }
        while halvings < 3, !fits(halvings) { halvings += 1 }
        guard fits(halvings) else { return nil }
        // An image turned upright is in memory already, and its file isn't upright.
        let copy = ImageDecoder.isTurned(data)
            ? ImageDiffRenderer.cgImage(from: image).flatMap { redrawn($0, halvings: halvings) }
            : reduced(from: data, size: image.pixelSize, halvings: halvings)
        return copy.map { ShownImage(ImageDiffRenderer.bitmapImage($0), of: image) }
    }

    static func halved(_ length: Int, _ halvings: Int) -> Int { (length + (1 << halvings) - 1) >> halvings }

    static func redrawn(_ image: CGImage, halvings: Int) -> CGImage? {
        let width = halved(image.width, halvings), height = halved(image.height, halvings)
        guard let context = ImageDecoder.context(for: image, width: width, height: height,
                                                 isDeep: image.bitsPerComponent > 8),
              let data = context.data else { return nil }
        // Core Graphics can draw nothing without an error, so the first pixel starts as a color without
        // alpha, which no drawn pixel is.
        let mark = [UInt8](repeating: 0x5A, count: context.bitsPerPixel / 8 * 3 / 4)
        data.copyMemory(from: mark, byteCount: mark.count)
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.flush()
        guard memcmp(data, mark, mark.count) != 0 else { return nil }
        return context.makeImage()
    }

    /// `size` picks the image in a file that holds several. Read apart from the original, uncached, so that the
    /// whole image doesn't stay in memory.
    private static func reduced(from data: Data, size: CGSize, halvings: Int) -> CGImage? {
        let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, uncached) else { return nil }
        let index = (0..<CGImageSourceGetCount(source)).first {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [CFString: Any]
            return (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue == size.width
                && (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue == size.height
        } ?? CGImageSourceGetPrimaryImageIndex(source)
        guard halvings > 1 else {
            return CGImageSourceCreateImageAtIndex(source, index, uncached).flatMap { redrawn($0, halvings: halvings) }
        }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: halved(Int(max(size.width, size.height)), halvings),
        ] as CFDictionary)
    }
}
