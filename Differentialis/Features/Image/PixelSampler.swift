import AppKit

/// Reads single pixels of a loaded pair, both sides in one color space so their values compare.
///
/// Decodes each image once, off the main actor, so that following the pointer only reads memory.
final class PixelSampler: Sendable {
    /// Images larger than this together aren't decoded a second time just to read colors.
    static let maximumPixels = 100_000_000

    /// The name of the color space the values are in, unless it is the usual sRGB.
    let colorSpaceName: String?
    let colorSpace: CGColorSpace
    private let a: PixelBuffer?
    private let b: PixelBuffer?

    init?(a imageA: NSImage?, b imageB: NSImage?) {
        let images = [imageA, imageB].map { $0.flatMap(ImageDiffRenderer.cgImage(from:)) }
        let sizes = images.compactMap { $0 }.map { $0.width.multipliedReportingOverflow(by: $0.height) }
        guard !sizes.isEmpty, !sizes.contains(where: \.overflow),
              sizes.allSatisfy({ $0.partialValue <= Self.maximumPixels }),
              sizes.reduce(0, { $0 + $1.partialValue }) <= Self.maximumPixels else { return nil }
        let shared = Self.colorSpace(for: images.compactMap { $0 })
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? shared
        // The second try is for a shared space a bitmap can't use, such as extended (HDR) ones.
        for space in [shared, p3] {
            let buffers = images.map { image in image.flatMap { PixelBuffer($0, colorSpace: space) } }
            guard zip(images, buffers).allSatisfy({ ($0 == nil) == ($1 == nil) }) else { continue }
            a = buffers[0]
            b = buffers[1]
            colorSpace = space
            colorSpaceName = space.name == CGColorSpace.sRGB || space == CGColorSpaceCreateDeviceRGB()
                ? nil : NSColorSpace(cgColorSpace: space)?.localizedName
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

    /// The images' own space when they share one, so the values are those in the files, else
    /// Display P3, which Difference compares in too.
    static func colorSpace(for images: [CGImage]) -> CGColorSpace {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? srgb
        let spaces = images.map { image -> CGColorSpace in
            guard var space = image.colorSpace else { return srgb }
            if space.model == .indexed, let base = space.baseColorSpace { space = base }
            if space.model == .monochrome { return srgb }
            return space.model == .rgb && space.supportsOutput ? space : p3
        }
        guard let first = spaces.first else { return srgb }
        return spaces.allSatisfy { $0 == first } ? first : p3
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

    init?(_ image: CGImage, colorSpace: CGColorSpace) {
        let opaque = [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        // Multiplying 8-bit colors by alpha would round them away in an 8-bit buffer.
        let deep = image.bitsPerComponent > 8 || !opaque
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
