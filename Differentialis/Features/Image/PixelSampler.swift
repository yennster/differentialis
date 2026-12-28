import AppKit

/// Reads single pixels of a loaded pair, both sides in one color space so their values compare.
///
/// Decodes each image once, off the main actor, so that following the pointer only reads memory.
final class PixelSampler: Sendable {
    /// The most memory the decoded pair may take. Images can come from anyone, and a small file can
    /// hold an enormous one.
    static let maximumBytes = 512 << 20

    let colorSpace: CGColorSpace
    /// The name of the color space the values are in, unless they are sRGB values from the files.
    let colorSpaceName: String?
    private let a: PixelBuffer?
    private let b: PixelBuffer?

    /// `nil` when an image can't be read or the pair is too large, or once `shouldStop` returns true.
    init?(a imageA: NSImage?, b imageB: NSImage?, shouldStop: () -> Bool = { false }) {
        let sources = [imageA, imageB].map { $0.flatMap { $0.pixelSize.width > 0 && $0.pixelSize.height > 0 ? $0 : nil } }
        // Before anything is decoded. A PDF has no pixels, and can hold images of any size.
        let area = sources.compactMap { $0?.pixelSize }.reduce(0) { $0 + $1.width * $1.height }
        guard area > 0, area * 4 <= CGFloat(Self.maximumBytes),
              sources.allSatisfy({ $0?.hasPixels ?? true }) else { return nil }

        var images: [CGImage?] = []
        for source in sources {
            if shouldStop() { return nil }
            let image = source.flatMap(ImageDiffRenderer.cgImage(from:))
            guard (image == nil) == (source == nil) else { return nil }
            images.append(image)
        }
        let present = images.compactMap { $0 }
        let shared = ImageDiffRenderer.workingColorSpace(for: present)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? shared
        // The second try is for a shared space a bitmap can't use, such as extended (HDR) ones.
        for space in [shared, p3] {
            let bytes = present.reduce(0.0) { $0 + PixelBuffer.bytes(for: $1, in: space) }
            guard bytes <= Double(Self.maximumBytes) else { return nil }
            var buffers: [PixelBuffer?] = []
            for image in images {
                if shouldStop() { return nil }
                buffers.append(image.flatMap { PixelBuffer($0, colorSpace: space) })
            }
            guard zip(images, buffers).allSatisfy({ ($0 == nil) == ($1 == nil) }) else { continue }
            a = buffers[0]
            b = buffers[1]
            colorSpace = space
            let isSRGB = space == CGColorSpace(name: CGColorSpace.sRGB)
            let isConverted = present.contains { ImageDiffRenderer.sourceColorSpace(of: $0) != space }
            colorSpaceName = isSRGB ? (isConverted ? "sRGB" : nil) : NSColorSpace(cgColorSpace: space)?.localizedName
            return
        }
        return nil
    }

    /// Both sides' colors at `pixel`; `nil` for a side that doesn't reach that far.
    func colors(at pixel: PixelPoint) -> (a: PixelColor?, b: PixelColor?) {
        (a?.color(at: pixel), b?.color(at: pixel))
    }

    /// The pixels from `radius` before `pixel` to `radius` after it, on each side.
    func neighborhoods(of pixel: PixelPoint, radius: Int) -> (a: PixelNeighborhood?, b: PixelNeighborhood?) {
        (a?.neighborhood(of: pixel, radius: radius), b?.neighborhood(of: pixel, radius: radius))
    }
}

extension PixelColor {
    func cgColor(in space: CGColorSpace?) -> CGColor? {
        let c = bytes
        return space.flatMap {
            CGColor(colorSpace: $0, components: [c.r, c.g, c.b, c.a].map { CGFloat($0) / 255 })
        }
    }
}

/// Part of an image around one pixel. At an edge it is smaller than the square asked for.
struct PixelNeighborhood {
    let image: CGImage
    /// Where `image` goes in that square, in pixels from its top-left corner.
    let frame: CGRect
}

/// One decoded image. Never written after `init`, which makes sharing it safe.
private final class PixelBuffer: @unchecked Sendable {
    private let context: CGContext
    private let isDeep: Bool
    /// The same pixels as an image, which shares the context's memory.
    private let image: CGImage

    /// Whether 8 bits per channel would lose something: more depth in the file, colors multiplied by
    /// alpha, or a conversion between color spaces. Difference compares at 16 bits.
    private static func isDeep(_ image: CGImage, in space: CGColorSpace) -> Bool {
        let opaque = [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        return image.bitsPerComponent > 8 || !opaque || ImageDiffRenderer.sourceColorSpace(of: image) != space
    }

    static func bytes(for image: CGImage, in space: CGColorSpace) -> Double {
        Double(image.width) * Double(image.height) * (isDeep(image, in: space) ? 8 : 4)
    }

    init?(_ image: CGImage, colorSpace: CGColorSpace) {
        let deep = Self.isDeep(image, in: colorSpace)
        let alpha = CGImageAlphaInfo.premultipliedLast.rawValue
        let order = deep ? CGImageByteOrderInfo.order16Little.rawValue : CGImageByteOrderInfo.order32Big.rawValue
        let made = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: deep ? 16 : 8,
                             bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha | order)
        guard let context = made, context.data != nil else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let copy = context.makeImage() else { return nil }
        self.context = context
        self.image = copy
        isDeep = deep
    }

    func neighborhood(of pixel: PixelPoint, radius: Int) -> PixelNeighborhood? {
        let side = CGFloat(radius * 2 + 1)
        let square = CGRect(x: CGFloat(pixel.x - radius), y: CGFloat(pixel.y - radius), width: side, height: side)
        let part = square.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !part.isEmpty, let cropped = image.cropping(to: part) else { return nil }
        return PixelNeighborhood(image: cropped, frame: part.offsetBy(dx: -square.minX, dy: -square.minY))
    }

    func color(at pixel: PixelPoint) -> PixelColor? {
        guard pixel.isInside(CGSize(width: context.width, height: context.height)),
              let data = context.data else { return nil }
        let row = data + pixel.y * context.bytesPerRow
        if isDeep {
            let p = (row + pixel.x * 8).assumingMemoryBound(to: UInt16.self)
            return PixelColor(r: p[0], g: p[1], b: p[2], a: p[3])
        }
        let p = (row + pixel.x * 4).assumingMemoryBound(to: UInt8.self)
        return PixelColor(r: UInt16(p[0]) * 257, g: UInt16(p[1]) * 257, b: UInt16(p[2]) * 257, a: UInt16(p[3]) * 257)
    }
}
