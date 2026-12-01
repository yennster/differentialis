import SwiftUI
import Observation
import CoreImage
import CoreImage.CIFilterBuiltins

/// Shared zoom/pan state so two image panes stay in sync.
@Observable
final class ZoomPanState {
    static let minimumScale: CGFloat = 0.1
    static let maximumScale: CGFloat = 24

    var scale: CGFloat = 1
    var offset: CGSize = .zero

    func reset() {
        scale = 1
        offset = .zero
    }

    func zoom(by factor: CGFloat) {
        scale = min(Self.maximumScale, max(Self.minimumScale, scale * factor))
    }
}

/// A zoomable, pannable image that drives a shared `ZoomPanState`.
struct ZoomableImageView: View {
    let image: NSImage
    let zoom: ZoomPanState

    var body: some View {
        GeometryReader { geo in
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .zoomPanGestures(zoom)
        }
        .background(CheckerboardBackground())
        .clipped()
    }
}

/// One gesture implementation shared by regular image panes and the split-reveal canvas. Each
/// consumer keeps a local gesture base, then follows external changes while idle. In a two-up view
/// this prevents the second pane from jumping back to its stale pre-pan offset when the user starts
/// dragging it after panning the first pane.
private struct ZoomPanGestureModifier: ViewModifier {
    let zoom: ZoomPanState

    @State private var baseScale: CGFloat = 1
    @State private var baseOffset: CGSize = .zero
    @State private var isZooming = false
    @State private var isPanning = false

    func body(content: Content) -> some View {
        content
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        if !isZooming {
                            isZooming = true
                            baseScale = zoom.scale
                        }
                        zoom.scale = min(ZoomPanState.maximumScale,
                                         max(ZoomPanState.minimumScale,
                                             baseScale * value.magnification))
                    }
                    .onEnded { _ in
                        isZooming = false
                        baseScale = zoom.scale
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        if !isPanning {
                            isPanning = true
                            baseOffset = zoom.offset
                        }
                        zoom.offset = CGSize(width: baseOffset.width + value.translation.width,
                                             height: baseOffset.height + value.translation.height)
                    }
                    .onEnded { _ in
                        isPanning = false
                        baseOffset = zoom.offset
                    }
            )
            .onAppear {
                baseScale = zoom.scale
                baseOffset = zoom.offset
            }
            .onChange(of: zoom.scale) { _, newValue in
                if !isZooming { baseScale = newValue }
            }
            .onChange(of: zoom.offset) { _, newValue in
                if !isPanning { baseOffset = newValue }
            }
    }
}

extension View {
    func zoomPanGestures(_ zoom: ZoomPanState) -> some View {
        modifier(ZoomPanGestureModifier(zoom: zoom))
    }
}

/// Subtle transparency checkerboard behind images.
struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 12
            let cols = Int(size.width / tile) + 1
            let rows = Int(size.height / tile) + 1
            for row in 0..<rows {
                for col in 0..<cols {
                    if (row + col).isMultiple(of: 2) {
                        let rect = CGRect(x: CGFloat(col) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                        context.fill(Path(rect), with: .color(.primary.opacity(0.035)))
                    }
                }
            }
        }
        .background(Theme.wellDeep)
    }
}

/// Geometry for showing images of possibly different sizes on one shared canvas, the way
/// `ImageDiffRenderer.difference` lays them out: a `max(widths) × max(heights)` canvas in **pixel
/// space**, every image pinned to its **top-left** corner, and one fit factor for the whole canvas.
/// Identical pixels in A and B therefore land on the same spot on screen, so Split, One-Up, and
/// Difference line up with each other and a size change only shows at the right or bottom edge.
/// Coordinates here are top-down (SwiftUI), unlike Core Image's bottom-up ones.
struct AlignedCanvasLayout: Equatable {
    /// The shared canvas in pixels.
    let canvas: CGSize

    init(_ pixelSizes: [CGSize]) {
        canvas = CGSize(width: pixelSizes.map(\.width).max() ?? 0,
                        height: pixelSizes.map(\.height).max() ?? 0)
    }

    /// One scale for the whole canvas (points per pixel) so it fits `viewSize`, like
    /// `.scaledToFit()` does for a single image.
    func fitScale(in viewSize: CGSize) -> CGFloat {
        guard canvas.width > 0, canvas.height > 0, viewSize.width > 0, viewSize.height > 0 else { return 0 }
        return min(viewSize.width / canvas.width, viewSize.height / canvas.height)
    }

    /// The canvas regions, in canvas pixels, that an image of `pixelSize` doesn't cover: a strip on
    /// the right (full height) and a strip along the bottom (under the image), the same split as
    /// `ImageDiffRenderer.uncoveredRects` but top-down.
    func uncoveredRects(for pixelSize: CGSize) -> [CGRect] {
        let w = min(max(pixelSize.width, 0), canvas.width)
        let h = min(max(pixelSize.height, 0), canvas.height)
        guard w > 0, h > 0 else {
            return canvas.width > 0 && canvas.height > 0 ? [CGRect(origin: .zero, size: canvas)] : []
        }
        var rects: [CGRect] = []
        if w < canvas.width {
            rects.append(CGRect(x: w, y: 0, width: canvas.width - w, height: canvas.height))
        }
        if h < canvas.height {
            rects.append(CGRect(x: 0, y: h, width: w, height: canvas.height - h))
        }
        return rects
    }

    /// Stripe width, in canvas pixels, of the size-mismatch hatch, matching Difference mode.
    var hatchStripeWidth: CGFloat { ImageDiffRenderer.hatchStripeWidth(forCanvas: canvas) }
}

/// One image drawn on an `AlignedCanvasLayout`: pinned top-left at its pixel size, with the part
/// of the canvas it doesn't cover hatched like Difference mode. Applies the shared zoom/pan to the
/// whole canvas, so every layer built from the same layout stays registered. Gestures are left to
/// the caller.
struct AlignedImageLayer: View {
    let image: NSImage
    let layout: AlignedCanvasLayout
    let zoom: ZoomPanState
    let viewSize: CGSize

    var body: some View {
        let scale = layout.fitScale(in: viewSize)
        let pixels = image.pixelSize
        ZStack(alignment: .topLeading) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: pixels.width * scale, height: pixels.height * scale)
            let uncovered = layout.uncoveredRects(for: pixels)
            if !uncovered.isEmpty {
                SizeMismatchHatch(rects: uncovered, stripeWidth: layout.hatchStripeWidth, scale: scale)
            }
        }
        .frame(width: layout.canvas.width * scale, height: layout.canvas.height * scale,
               alignment: .topLeading)
        .scaleEffect(zoom.scale)
        .offset(zoom.offset)
        .frame(width: viewSize.width, height: viewSize.height)
        .accessibilityHidden(true)
    }
}

/// A zoomable, pannable `AlignedImageLayer`, the aligned counterpart of `ZoomableImageView`.
struct AlignedImageView: View {
    let image: NSImage
    let layout: AlignedCanvasLayout
    let zoom: ZoomPanState

    var body: some View {
        GeometryReader { geo in
            AlignedImageLayer(image: image, layout: layout, zoom: zoom, viewSize: geo.size)
                .contentShape(Rectangle())
                .zoomPanGestures(zoom)
        }
        .background(CheckerboardBackground())
        .clipped()
    }
}

/// The diagonal hatch Difference mode paints where only one image has pixels, drawn in SwiftUI
/// over `rects` (canvas pixels, scaled by `scale` points per pixel).
private struct SizeMismatchHatch: View {
    let rects: [CGRect]
    let stripeWidth: CGFloat
    let scale: CGFloat

    var body: some View {
        Canvas { context, size in
            let stripe = max(stripeWidth * scale, 1)
            // Stripes at 45°: the horizontal distance between stripe centers for a period of
            // two stripe widths, measured perpendicular to the stripes.
            let step = stripe * 2 * 2.squareRoot()
            for pixelRect in rects {
                let rect = CGRect(x: pixelRect.minX * scale, y: pixelRect.minY * scale,
                                  width: pixelRect.width * scale, height: pixelRect.height * scale)
                guard rect.width > 0, rect.height > 0 else { continue }
                var clipped = context
                clipped.clip(to: Path(rect))
                clipped.fill(Path(rect), with: .color(ImageDiffRenderer.hatchDark))
                var stripes = Path()
                var x = rect.minX - rect.height
                while x < rect.maxX + step {
                    // Top-left to bottom-right, the same slant as the Core Image hatch.
                    stripes.move(to: CGPoint(x: x, y: rect.minY))
                    stripes.addLine(to: CGPoint(x: x + rect.height, y: rect.maxY))
                    x += step
                }
                clipped.stroke(stripes, with: .color(ImageDiffRenderer.hatchLight), lineWidth: stripe)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Renders image comparisons that require pixel math.
///
/// Everything here works in **pixel space**: a 144-dpi export and a 72-dpi export with the same
/// pixel dimensions compare one-to-one. Images of different sizes are pinned to the **top-left**
/// of a shared canvas (matching how people read a screenshot that was cropped or padded at the
/// bottom or right), so only the strip that one side lacks differs. That strip is painted with a
/// diagonal hatch rather than diffed, so a size change reads as "missing" instead of as content.
enum ImageDiffRenderer {
    private static let context = CIContext(options: nil)

    /// The full-resolution pixels of `image`. Prefers the largest bitmap representation so the
    /// result doesn't depend on the image's point size (DPI); falls back to rendering at the
    /// representation's pixel size for vector or otherwise non-bitmap images.
    static func cgImage(from image: NSImage) -> CGImage? {
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        if let best = bitmaps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
           let cg = best.cgImage {
            return cg
        }
        // An identity CTM keeps AppKit from picking up the main screen's backing scale, so the
        // fallback rasterizes at the same size on every Mac.
        var rect = CGRect(origin: .zero, size: image.pixelSize)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: NSAffineTransform()])
    }

    /// False-color difference: pixels that match appear dark, differences glow.
    static func difference(_ a: NSImage, _ b: NSImage, amplify: Bool = true) -> NSImage? {
        guard let ca = cgImage(from: a), let cb = cgImage(from: b),
              let result = difference(ca, cb, amplify: amplify) else { return nil }
        return NSImage(cgImage: result, size: CGSize(width: result.width, height: result.height))
    }

    /// Zero-preserving monotonic lift (`d^0.45`) so subtle 1–16/255 changes glow clearly without
    /// crushing near-black deltas to zero (as `CIColorControls` contrast pivoting around 0.5 did).
    private static let amplifyLUT: [UInt8] = (0...255).map { value in
        guard value > 0 else { return 0 }
        let lifted = pow(Double(value) / 255.0, 0.45) * 255.0
        return UInt8(min(255, max(1, Int(lifted.rounded()))))
    }

    /// Pixel-space difference of two bitmaps on a top-left-aligned canvas of
    /// `max(widths) × max(heights)`. The overlapping region holds the (optionally amplified)
    /// difference; the rest of the canvas, which only one side or neither side covers, is hatched.
    static func difference(_ a: CGImage, _ b: CGImage, amplify: Bool = true) -> CGImage? {
        let canvas = canvasSize(a, b)
        let overlapWidth = min(a.width, b.width)
        let overlapHeight = min(a.height, b.height)
        guard canvas.width > 0, canvas.height > 0, overlapWidth > 0, overlapHeight > 0 else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let aPixels = topLeftRGBA(of: a, width: overlapWidth, height: overlapHeight, colorSpace: colorSpace),
              let bPixels = topLeftRGBA(of: b, width: overlapWidth, height: overlapHeight, colorSpace: colorSpace) else {
            return nil
        }

        let byteCount = overlapWidth * overlapHeight * 4
        var diffPixels = [UInt8](repeating: 0, count: byteCount)
        // Compute true per-channel RGBA deltas instead of Porter-Duff CIDifferenceBlendMode:
        // identical semi-transparent pixels produce (0, 0, 0, 255) (pure black), and alpha-only
        // changes fold into RGB so transparent-vs-opaque changes on dark pixels stay visible.
        for i in stride(from: 0, to: byteCount, by: 4) {
            let dr = abs(Int(aPixels[i]) - Int(bPixels[i]))
            let dg = abs(Int(aPixels[i + 1]) - Int(bPixels[i + 1]))
            let db = abs(Int(aPixels[i + 2]) - Int(bPixels[i + 2]))
            let da = abs(Int(aPixels[i + 3]) - Int(bPixels[i + 3]))
            let r = max(dr, da)
            let g = max(dg, da)
            let b = max(db, da)
            if amplify {
                diffPixels[i] = amplifyLUT[r]
                diffPixels[i + 1] = amplifyLUT[g]
                diffPixels[i + 2] = amplifyLUT[b]
            } else {
                diffPixels[i] = UInt8(r)
                diffPixels[i + 1] = UInt8(g)
                diffPixels[i + 2] = UInt8(b)
            }
            diffPixels[i + 3] = 255
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(diffPixels) as CFData),
              let overlapImage = CGImage(width: overlapWidth, height: overlapHeight,
                                         bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: overlapWidth * 4, space: colorSpace,
                                         bitmapInfo: bitmapInfo, provider: provider,
                                         decode: nil, shouldInterpolate: false,
                                         intent: .defaultIntent) else {
            return nil
        }

        if a.width == b.width && a.height == b.height {
            return overlapImage
        }

        // Core Image's origin is bottom-left: lift the overlap so its top edge sits at canvas top.
        let bounds = CGRect(origin: .zero, size: canvas)
        var output = topAligned(CIImage(cgImage: overlapImage), canvasHeight: canvas.height)
        let overlap = output.extent
        if overlap != bounds, let hatch = sizeMismatchHatch(scale: max(canvas.width, canvas.height)) {
            for rect in uncoveredRects(canvas: bounds, overlap: overlap) {
                output = hatch.cropped(to: rect).composited(over: output)
            }
        }

        return context.createCGImage(output, from: bounds)
    }

    /// Renders the top-left `width × height` pixel region of `image` into an sRGB premultiplied
    /// RGBA8 buffer. Drawing at `y = height - image.height` aligns top edges in Core Graphics's
    /// bottom-left coordinate system so excess rows are cropped from the bottom, not the top.
    private static func topLeftRGBA(of image: CGImage, width: Int, height: Int,
                                    colorSpace: CGColorSpace) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: CGFloat(height - image.height),
                                       width: CGFloat(image.width), height: CGFloat(image.height)))
            return true
        }
        return drawn ? buffer : nil
    }

    static func canvasSize(_ a: CGImage, _ b: CGImage) -> CGSize {
        CGSize(width: max(a.width, b.width), height: max(a.height, b.height))
    }

    private static func topAligned(_ image: CIImage, canvasHeight: CGFloat) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: 0, y: canvasHeight - image.extent.height))
    }

    /// The parts of `canvas` outside `overlap`, as disjoint rectangles. Both images are pinned to
    /// the top-left, so the overlap is the canvas's top-left corner: the rest is a strip on the
    /// right (full height) and a strip along the bottom (under the overlap). Requires that pinning:
    /// `overlap.minX == canvas.minX` and `overlap.maxY == canvas.maxY`.
    static func uncoveredRects(canvas: CGRect, overlap: CGRect) -> [CGRect] {
        guard !overlap.isNull, !overlap.isEmpty else { return [canvas] }
        var rects: [CGRect] = []
        if overlap.maxX < canvas.maxX {
            rects.append(CGRect(x: overlap.maxX, y: canvas.minY,
                                width: canvas.maxX - overlap.maxX, height: canvas.height))
        }
        if overlap.minY > canvas.minY {
            rects.append(CGRect(x: canvas.minX, y: canvas.minY,
                                width: overlap.maxX - canvas.minX, height: overlap.minY - canvas.minY))
        }
        return rects
    }

    /// Infinite diagonal hatch for canvas areas only one image covers. Stripe width scales with
    /// the canvas so it stays visible when a large image is fit to the window.
    private static func sizeMismatchHatch(scale: CGFloat) -> CIImage? {
        let stripes = CIFilter.stripesGenerator()
        stripes.color0 = CIColor(red: hatchLightRGB.r, green: hatchLightRGB.g, blue: hatchLightRGB.b, alpha: 1)
        stripes.color1 = CIColor(red: hatchDarkRGB.r, green: hatchDarkRGB.g, blue: hatchDarkRGB.b, alpha: 1)
        stripes.width = Float(hatchStripeWidth(forLongestSide: scale))
        stripes.sharpness = 1
        return stripes.outputImage?.transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
    }

    /// Hatch colors (sRGB), used by the Core Image hatch here and the SwiftUI hatch in Split and
    /// One-Up so the two can't drift apart.
    private static let hatchLightRGB: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.42, 0.30, 0.55)
    private static let hatchDarkRGB: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.20, 0.15, 0.27)
    static let hatchLight = Color(.sRGB, red: hatchLightRGB.r, green: hatchLightRGB.g, blue: hatchLightRGB.b)
    static let hatchDark = Color(.sRGB, red: hatchDarkRGB.r, green: hatchDarkRGB.g, blue: hatchDarkRGB.b)

    /// Stripe width in canvas pixels: scales with the canvas so it stays visible when a large
    /// image is fit to the window.
    static func hatchStripeWidth(forLongestSide side: CGFloat) -> CGFloat {
        max(4, (side / 120).rounded())
    }

    static func hatchStripeWidth(forCanvas canvas: CGSize) -> CGFloat {
        hatchStripeWidth(forLongestSide: max(canvas.width, canvas.height))
    }
}

extension NSImage {
    /// Pixel dimensions of the largest representation, independent of the image's DPI. Vector
    /// reps (PDF) can report 0 pixels, so those fall back to points.
    var pixelSize: CGSize {
        let best = representations
            .filter { $0.pixelsWide > 0 && $0.pixelsHigh > 0 }
            .max { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }
        guard let best else { return size }
        return CGSize(width: best.pixelsWide, height: best.pixelsHigh)
    }

    var pixelDescription: String {
        let p = pixelSize
        return "\(Int(p.width)) × \(Int(p.height)) px"
    }
}
