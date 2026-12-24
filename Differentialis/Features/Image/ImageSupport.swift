import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

/// A zoomable, pannable image that drives a shared `ZoomPanState`.
struct ZoomableImageView: View {
    let image: NSImage
    var alignedWith: NSImage?
    let zoom: ZoomPanState

    var body: some View {
        GeometryReader { geo in
            ZoomableImageLayer(image: image, alignedWith: alignedWith, zoom: zoom, viewSize: geo.size)
                .contentShape(Rectangle())
                .zoomPanGestures(zoom)
        }
        .background(CanvasBackgroundView())
        .clipped()
    }
}

/// One image centered in `viewSize` with the shared zoom and pan applied. Gestures are left to
/// the caller.
struct ZoomableImageLayer: View {
    let image: NSImage
    /// The image in the other pane. At actual pixels both are pinned to the top-left of one shared
    /// canvas, like the other modes, so the panes show the same region when the sizes differ.
    var alignedWith: NSImage?
    let zoom: ZoomPanState
    let viewSize: CGSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let pixels = image.pixelSize
        let base = baseSize(pixels: pixels)
        let points = zoom.basis == .actualPixels ? zoom.baseScale(fitScale: 1, displayScale: displayScale) : 0
        let shared = zoom.basis == .actualPixels ? AlignedCanvasLayout([pixels, alignedWith?.pixelSize ?? pixels]) : nil
        let shift = shared?.overlapShift ?? .zero
        ScaledImage(image: image, size: base,
                    pointsPerPixel: pixels.width > 0 ? base.width / pixels.width * zoom.scale : 0)
            .frame(width: shared.map { $0.canvas.width * points } ?? base.width,
                   height: shared.map { $0.canvas.height * points } ?? base.height, alignment: .topLeading)
            .offset(x: shift.width * points, y: shift.height * points)
            .scaleEffect(zoom.scale)
            .offset(zoom.offset)
            .frame(width: viewSize.width, height: viewSize.height)
    }

    /// The image's size in points before zooming. Fitting uses the image's own proportions, which
    /// differ from its pixel dimensions when its horizontal and vertical DPI differ.
    private func baseSize(pixels: CGSize) -> CGSize {
        let shape = zoom.basis == .fit && image.size.width > 0 && image.size.height > 0 ? image.size : pixels
        let scale = zoom.baseScale(fitScale: AlignedCanvasLayout([shape]).fitScale(in: viewSize),
                                   displayScale: displayScale)
        return CGSize(width: shape.width * scale, height: shape.height * scale)
    }
}

/// `image` drawn at `size`: smoothed, or as crisp squares once its pixels are enlarged enough.
struct ScaledImage: View {
    let image: NSImage
    let size: CGSize
    /// The final on-screen size of one image pixel, with any zoom the caller applies on top.
    let pointsPerPixel: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(Self.interpolation(for: image, pointsPerPixel: pointsPerPixel, displayScale: displayScale))
            .frame(width: size.width, height: size.height)
    }

    nonisolated static func interpolation(for image: NSImage, pointsPerPixel: CGFloat,
                              displayScale: CGFloat) -> Image.Interpolation {
        image.hasPixels && PixelSharpness.isSharp(pointsPerPixel: pointsPerPixel, displayScale: displayScale)
            ? .none : .high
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

/// The chosen canvas background: the checkerboard, or a solid color.
struct CanvasBackgroundView: View {
    @AppStorage(CanvasBackground.storageKey) private var background = CanvasBackground.checkerboard

    var body: some View {
        if let level = background.grayLevel {
            Color(.sRGB, white: level)
        } else {
            CheckerboardBackground()
        }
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
    /// The part from the top-left corner that every image covers, in pixels.
    let overlap: CGSize

    init(_ pixelSizes: [CGSize]) {
        canvas = CGSize(width: pixelSizes.map(\.width).max() ?? 0,
                        height: pixelSizes.map(\.height).max() ?? 0)
        overlap = CGSize(width: pixelSizes.map(\.width).min() ?? 0,
                         height: pixelSizes.map(\.height).min() ?? 0)
    }

    /// How far to move a centered canvas, in whole canvas pixels, so the part every image covers is
    /// centered instead. 1:1 starts there: centering the canvas could leave a much smaller image
    /// outside the pane. Whole pixels keep 1:1 exact.
    var overlapShift: CGSize {
        CGSize(width: ((canvas.width - overlap.width) / 2).rounded(.down),
               height: ((canvas.height - overlap.height) / 2).rounded(.down))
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
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let fitScale = layout.fitScale(in: viewSize)
        let scale = zoom.baseScale(fitScale: fitScale, displayScale: displayScale)
        let pixels = image.pixelSize
        let shift = zoom.basis == .actualPixels ? layout.overlapShift : .zero
        ZStack(alignment: .topLeading) {
            let uncovered = layout.uncoveredRects(for: pixels)
            if !uncovered.isEmpty, fitScale > 0 {
                // Under the image, so the hatch's edge, soft once enlarged, never covers its pixels.
                // Drawn at the fit size and enlarged from there: at actual pixels a large canvas
                // would otherwise need a drawing surface as big as the image itself.
                SizeMismatchHatch(rects: uncovered, stripeWidth: layout.hatchStripeWidth, scale: fitScale)
                    .frame(width: layout.canvas.width * fitScale, height: layout.canvas.height * fitScale)
                    .scaleEffect(scale / fitScale, anchor: .topLeading)
            }
            ScaledImage(image: image, size: CGSize(width: pixels.width * scale, height: pixels.height * scale),
                        pointsPerPixel: scale * zoom.scale)
        }
        .frame(width: layout.canvas.width * scale, height: layout.canvas.height * scale,
               alignment: .topLeading)
        .offset(x: shift.width * scale, y: shift.height * scale)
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
        .background(CanvasBackgroundView())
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
        differenceWithStats(a, b, amplify: amplify)?.image
    }

    /// The difference image of two `NSImage`s plus how many overlap pixels changed by more than
    /// `tolerance` (a fraction of full scale, see `PixelDifference.threshold(forTolerance:)`).
    /// Pixels within the tolerance render dark and aren't counted.
    /// `shouldStop` is polled between rows; when it returns true the render gives up with `nil`.
    static func differenceWithStats(_ a: NSImage, _ b: NSImage, amplify: Bool = true,
                                    tolerance: Double = 0,
                                    shouldStop: () -> Bool = { false }) -> (image: NSImage, stats: PixelDifferenceStats)? {
        guard let ca = cgImage(from: a), let cb = cgImage(from: b), !shouldStop(),
              let result = differenceWithStats(ca, cb, amplify: amplify, tolerance: tolerance,
                                               shouldStop: shouldStop) else { return nil }
        return (bitmapImage(result.image), result.stats)
    }

    /// One point per pixel, held as a bitmap: `NSImage(cgImage:size:)` reports its pixel dimensions
    /// at the main screen's scale, so `pixelSize` came out doubled on Retina Macs.
    static func bitmapImage(_ cgImage: CGImage) -> NSImage {
        let image = NSImage(size: CGSize(width: cgImage.width, height: cgImage.height))
        image.addRepresentation(NSBitmapImageRep(cgImage: cgImage))
        return image
    }

    /// Zero-preserving monotonic lift (`d^0.45`) so subtle 1–16/255 changes glow clearly without
    /// crushing near-black deltas to zero (as `CIColorControls` contrast pivoting around 0.5 did).
    /// Indexed by a 16-bit channel delta so changes finer than one 8-bit step (16-bit PNG/TIFF)
    /// still light up.
    private static let amplifyLUT: [UInt8] = (0...Int(UInt16.max)).map { value in
        guard value > 0 else { return 0 }
        let lifted = pow(Double(value) / Double(UInt16.max), 0.45) * 255.0
        return UInt8(min(255, max(1, Int(lifted.rounded()))))
    }

    /// Pixel-space difference of two bitmaps on a top-left-aligned canvas of
    /// `max(widths) × max(heights)`. The overlapping region holds the (optionally amplified)
    /// difference; the rest of the canvas, which only one side or neither side covers, is hatched.
    static func difference(_ a: CGImage, _ b: CGImage, amplify: Bool = true) -> CGImage? {
        differenceWithStats(a, b, amplify: amplify)?.image
    }

    /// `difference(_:_:amplify:)` plus the changed-pixel count over the overlap. Overlap pixels
    /// whose largest channel delta is within `tolerance` render pure black and aren't counted; the
    /// hatched size-mismatch strip is never counted, since nothing there is compared.
    /// `shouldStop` is polled between rows, so a superseded render (a newer tolerance) stops early
    /// and returns `nil` instead of finishing work nobody will see.
    static func differenceWithStats(_ a: CGImage, _ b: CGImage, amplify: Bool = true,
                                    tolerance: Double = 0,
                                    shouldStop: () -> Bool = { false }) -> (image: CGImage, stats: PixelDifferenceStats)? {
        let canvas = canvasSize(a, b)
        let overlapWidth = min(a.width, b.width)
        let overlapHeight = min(a.height, b.height)
        guard canvas.width > 0, canvas.height > 0, overlapWidth > 0, overlapHeight > 0 else { return nil }

        // Compare in a 16-bit-per-channel buffer in a wide working space, so neither out-of-sRGB
        // colors (Display P3 screenshots) nor sub-8-bit steps (16-bit images) are clamped or
        // quantized into false "no change" before the subtraction.
        var colorSpace = workingColorSpace(a, b)
        var pair = rgba16Pair(a, b, width: overlapWidth, height: overlapHeight, colorSpace: colorSpace)
        if pair == nil, let p3 = CGColorSpace(name: CGColorSpace.displayP3), p3 != colorSpace {
            // A shared space a 16-bit integer context can't use (extended/HDR float images).
            colorSpace = p3
            pair = rgba16Pair(a, b, width: overlapWidth, height: overlapHeight, colorSpace: p3)
        }
        guard let pixels = pair, !shouldStop() else { return nil }
        let (aPixels, bPixels) = pixels

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: overlapWidth, height: overlapHeight,
                                  bitsPerComponent: 8, bytesPerRow: overlapWidth * 4,
                                  space: colorSpace, bitmapInfo: bitmapInfo),
              let base = ctx.data else {
            return nil
        }
        let outRowStride = ctx.bytesPerRow
        let out = base.bindMemory(to: UInt8.self, capacity: outRowStride * overlapHeight)
        // Compute true per-channel RGBA deltas instead of Porter-Duff CIDifferenceBlendMode:
        // identical semi-transparent pixels produce (0, 0, 0, 255) (pure black), and alpha-only
        // changes fold into RGB so transparent-vs-opaque changes on dark pixels stay visible.
        // Pixels whose largest delta is within the tolerance render black and aren't counted, the
        // same test `PixelDifference.stats` applies, so what glows is exactly what is counted.
        let threshold = PixelDifference.threshold(forTolerance: tolerance)
        var changed = 0
        var differing = 0
        var stopped = false
        aPixels.withUnsafeBufferPointer { pa in
            bPixels.withUnsafeBufferPointer { pb in
                amplifyLUT.withUnsafeBufferPointer { lut in
                    for y in 0..<overlapHeight {
                        if shouldStop() {
                            stopped = true
                            return
                        }
                        let row = out + y * outRowStride
                        for x in 0..<overlapWidth {
                            let d = PixelDifference.deltas(pa, pb, pixel: y * overlapWidth + x)
                            let o = x * 4
                            row[o + 3] = 255
                            if d.max > 0 { differing += 1 }
                            guard PixelDifference.isChanged(d.max, threshold: threshold) else {
                                row[o] = 0
                                row[o + 1] = 0
                                row[o + 2] = 0
                                continue
                            }
                            changed += 1
                            let (dr, dg, db) = (d.r, d.g, d.b)
                            if amplify {
                                row[o] = lut[dr]
                                row[o + 1] = lut[dg]
                                row[o + 2] = lut[db]
                            } else {
                                // 16-bit → 8-bit with rounding; exact for 8-bit sources (×257).
                                row[o] = UInt8((dr + 128) / 257)
                                row[o + 1] = UInt8((dg + 128) / 257)
                                row[o + 2] = UInt8((db + 128) / 257)
                            }
                        }
                    }
                }
            }
        }

        guard !stopped, let overlapImage = ctx.makeImage() else { return nil }
        let stats = PixelDifferenceStats(changedPixels: changed, differingPixels: differing,
                                         comparedPixels: overlapWidth * overlapHeight, threshold: threshold)

        if a.width == b.width && a.height == b.height {
            return (overlapImage, stats)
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

        guard let composed = context.createCGImage(output, from: bounds) else { return nil }
        return (composed, stats)
    }

    private static func rgba16Pair(_ a: CGImage, _ b: CGImage, width: Int, height: Int,
                                   colorSpace: CGColorSpace) -> ([UInt16], [UInt16])? {
        guard let pa = topLeftRGBA16(of: a, width: width, height: height, colorSpace: colorSpace),
              let pb = topLeftRGBA16(of: b, width: width, height: height, colorSpace: colorSpace) else {
            return nil
        }
        return (pa, pb)
    }

    /// The space both bitmaps are compared in: their own RGB space when they share one (no
    /// conversion at all), otherwise Display P3, which holds sRGB and P3 sources without clipping.
    static func workingColorSpace(_ a: CGImage, _ b: CGImage) -> CGColorSpace {
        if let sa = a.colorSpace, let sb = b.colorSpace, sa == sb,
           sa.model == .rgb, sa.supportsOutput {
            return sa
        }
        return CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Renders the top-left `width × height` pixel region of `image` into a premultiplied RGBA
    /// buffer with 16 bits per channel (little-endian, the byte order of every Mac) in `colorSpace`. Drawing at
    /// `y = height - image.height` aligns top edges in Core Graphics's bottom-left coordinate
    /// system so excess rows are cropped from the bottom, not the top.
    private static func topLeftRGBA16(of image: CGImage, width: Int, height: Int,
                                      colorSpace: CGColorSpace) -> [UInt16]? {
        var buffer = [UInt16](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGImageByteOrderInfo.order16Little.rawValue
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height,
                                      bitsPerComponent: 16, bytesPerRow: width * 8,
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

/// Decodes image bytes for comparison, honoring EXIF/TIFF orientation (issue #85).
///
/// Cameras store a portrait photo as landscape sensor pixels plus an orientation tag. AppKit's
/// bitmap reps expose those raw pixels, so pixel math and pixel sizes came out rotated relative to
/// how the photo is meant to be seen. Here an oriented bitmap is decoded upright once, so every
/// mode (Two-Up, One-Up, Split, Difference) and every size readout work from the same upright
/// pixels. Bytes with no orientation, or the default one, still go through `NSImage(data:)`, which
/// keeps lazy decoding and PDF/vector support; of several bitmaps in one file, the largest is kept.
enum ImageDecoder {
    static func image(from data: Data) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let orientation = orientation(of: source), orientation != .up,
           let stored = CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil),
           let upright = upright(stored, orientation: orientation) {
            return ImageDiffRenderer.bitmapImage(upright)
        }
        guard let image = NSImage(data: data) else { return nil }
        keepLargestBitmap(of: image)
        return image
    }

    /// Drops the smaller versions a file such as an icon holds, so what is drawn is the version whose
    /// pixel size is shown and that Difference compares, not one AppKit picks by drawing size.
    static func keepLargestBitmap(of image: NSImage) {
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        guard bitmaps.count > 1, bitmaps.count == image.representations.count,
              let largest = bitmaps.max(by: {
                  ($0.pixelsWide * $0.pixelsHigh, $0.bitsPerPixel) < ($1.pixelsWide * $1.pixelsHigh, $1.bitsPerPixel)
              })
        else { return }
        for rep in bitmaps where rep !== largest { image.removeRepresentation(rep) }
        image.size = largest.size
    }

    /// The orientation tag of the primary image in `source`, if it has one.
    static func orientation(of source: CGImageSource) -> CGImagePropertyOrientation? {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let raw = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value else { return nil }
        return CGImagePropertyOrientation(rawValue: raw)
    }

    /// True for the orientations that turn the image a quarter turn, so the displayed width is
    /// the stored height and vice versa (EXIF 5–8).
    static func swapsDimensions(_ orientation: CGImagePropertyOrientation) -> Bool {
        switch orientation {
        case .leftMirrored, .right, .rightMirrored, .left: return true
        default: return false
        }
    }

    /// `image` (stored pixels) redrawn with `orientation` applied. The redraw is an exact
    /// quarter-turn/flip with no resampling, into the image's own RGB color space at its own
    /// depth (16 bits per channel stays 16), so an oriented photo and an upright copy of it
    /// compare as identical. Non-RGB images are drawn into sRGB.
    static func upright(_ image: CGImage, orientation: CGImagePropertyOrientation) -> CGImage? {
        let storedWidth = image.width, storedHeight = image.height
        let swaps = swapsDimensions(orientation)
        let width = swaps ? storedHeight : storedWidth
        let height = swaps ? storedWidth : storedHeight
        guard width > 0, height > 0, let context = uprightContext(for: image, width: width, height: height) else {
            return nil
        }
        // Core Graphics is bottom-up: these map the stored image, drawn at its own size, onto the
        // upright canvas (the standard EXIF orientation transforms).
        let w = CGFloat(width), h = CGFloat(height)
        var transform = CGAffineTransform.identity
        switch orientation {
        case .down, .downMirrored:
            transform = transform.translatedBy(x: w, y: h).rotated(by: .pi)
        case .left, .leftMirrored:
            transform = transform.translatedBy(x: w, y: 0).rotated(by: .pi / 2)
        case .right, .rightMirrored:
            transform = transform.translatedBy(x: 0, y: h).rotated(by: -.pi / 2)
        default:
            break
        }
        switch orientation {
        case .upMirrored, .downMirrored:
            transform = transform.translatedBy(x: w, y: 0).scaledBy(x: -1, y: 1)
        case .leftMirrored, .rightMirrored:
            transform = transform.translatedBy(x: h, y: 0).scaledBy(x: -1, y: 1)
        default:
            break
        }
        context.interpolationQuality = .none
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: storedWidth, height: storedHeight))
        return context.makeImage()
    }

    /// A bitmap context for the upright copy: the source's RGB color space where Core Graphics
    /// supports it (else sRGB), at 16 bits for deep or translucent sources and 8 bits otherwise.
    private static func uprightContext(for image: CGImage, width: Int, height: Int) -> CGContext? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? srgb
        let premultipliedLast = CGImageAlphaInfo.premultipliedLast.rawValue
        // Translucent 8-bit sources also get 16 bits: premultiplying into 8 bits would round
        // their colors, and the difference renderer compares at 16 bits, so alpha edges of an
        // oriented image would faintly differ from an upright copy.
        let opaque = [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        if image.bitsPerComponent > 8 || !opaque,
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16,
                                   bytesPerRow: 0, space: space,
                                   bitmapInfo: premultipliedLast) {
            return context
        }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: premultipliedLast)
            ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: premultipliedLast)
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

    /// Whether the image is made of pixels, unlike a PDF or other vector image, which has none to
    /// show as squares.
    var hasPixels: Bool {
        representations.contains { $0.pixelsWide > 0 && $0.pixelsHigh > 0 && !($0 is NSPDFImageRep) }
    }

    var pixelDescription: String {
        let p = pixelSize
        return "\(Int(p.width)) × \(Int(p.height)) px"
    }
}
