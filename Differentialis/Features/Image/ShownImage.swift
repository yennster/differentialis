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
    /// The most memory decoding an image whole to halve it may take.
    static let maximumBytes = 2 << 30

    /// The largest image that is read at all. Reading one takes about a tenth of this and, on a slow Mac, over
    /// a minute.
    static let maximumReadBytes = 40 << 30

    /// From this many halvings on, ImageIO makes a copy while it reads the file, without the whole image
    /// ever being in memory.
    private static let streamedHalvings = 3

    static func shown(_ image: NSImage, from data: Data, maximumPixels: Int = ImageDiffRenderer.maximumOutputPixels,
                      maximumBytes: Int = maximumBytes, maximumReadBytes: Int = maximumReadBytes) -> ShownImage? {
        let size = DecodedSize(image)
        let halvings = ImageDiffRenderer.outputHalvings(canvas: CGSize(width: size.width, height: size.height),
                                                        maximumPixels: maximumPixels)
        guard halvings > 0, image.hasPixels else { return ShownImage(image) }
        let copy = size.bytes * 1.5 <= Double(maximumBytes)
            ? ImageDiffRenderer.cgImage(from: image).flatMap { redrawn($0, halvings: halvings) }
            : size.bytes <= Double(maximumReadBytes)
                ? thumbnail(from: data, size: image.pixelSize, halvings: max(halvings, streamedHalvings)) : nil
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

    /// `size` picks the image in a file that holds several.
    static func thumbnail(from data: Data, size: CGSize, halvings: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let index = (0..<CGImageSourceGetCount(source)).first {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, $0, nil) as? [CFString: Any]
            return (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue == size.width
                && (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue == size.height
        }
        guard let index else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: halved(Int(max(size.width, size.height)), halvings),
        ] as CFDictionary)
    }
}
