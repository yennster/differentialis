import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

/// A zoomable, pannable image that drives a shared `ZoomPanState`.
struct ZoomableImageView: View {
    let image: ShownImage
    var alignedWith: ShownImage?
    let zoom: ZoomPanState

    var body: some View {
        GeometryReader { geo in
            ZoomableImageLayer(image: image, alignedWith: alignedWith, zoom: zoom, viewSize: geo.size)
                .contentShape(Rectangle())
                .zoomPanGestures(zoom)
                .inspectsPixels(in: geo, extent: image.pixelSize) {
                    ImagePlacement(pixelSize: image.pixelSize, naturalSize: image.naturalSize,
                                   alignedWith: alignedWith?.pixelSize, viewSize: geo.size, zoom: zoom, displayScale: $0)
                }
        }
        .background(CanvasBackgroundView())
        .clipped()
    }
}

/// One image centered in `viewSize` with the shared zoom and pan applied. Gestures are left to
/// the caller.
struct ZoomableImageLayer: View {
    let image: ShownImage
    /// The image in the other pane. At actual pixels both are pinned to the top-left of one shared
    /// canvas, like the other modes, so the panes show the same region when the sizes differ.
    var alignedWith: ShownImage?
    let zoom: ZoomPanState
    let viewSize: CGSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        PlacedImage(image: image.drawn,
                    placement: ImagePlacement(pixelSize: image.pixelSize, naturalSize: image.naturalSize,
                                              alignedWith: alignedWith?.pixelSize, viewSize: viewSize, zoom: zoom,
                                              displayScale: displayScale).reduced(by: image.reduction),
                    zoomScale: zoom.scale)
            .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
    }
}

/// `image` drawn at `placement`, from the top-left corner of its container: smoothed, or as crisp
/// squares once its pixels are enlarged enough.
struct PlacedImage: View {
    let image: NSImage
    let placement: ImagePlacement
    /// How much of the enlargement in `placement` is the user's zoom.
    let zoomScale: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let pixels = image.pixelSize
        let points = placement.pointsPerPixel
        let enlarged = CGSize(
            width: Self.enlargement(of: image, pixels: pixels.width,
                                    screenPixelsPerPixel: points.width * displayScale, zoomScale: zoomScale),
            height: Self.enlargement(of: image, pixels: pixels.height,
                                     screenPixelsPerPixel: points.height * displayScale, zoomScale: zoomScale))
        Image(nsImage: image)
            .resizable()
            .interpolation(Self.interpolation(for: image, pointsPerPixel: points.width, displayScale: displayScale))
            .frame(width: pixels.width * points.width / enlarged.width,
                   height: pixels.height * points.height / enlarged.height)
            .scaleEffect(x: enlarged.width, y: enlarged.height, anchor: .topLeading)
            .offset(x: placement.origin.x, y: placement.origin.y)
    }

    /// How far to enlarge the image after layout. SwiftUI rounds a frame to whole screen pixels, and
    /// enlarging it enlarges the error too, so only frames that are already whole are enlarged: one
    /// screen pixel per image pixel, or a vector image, which has no pixels, as large as before zooming.
    nonisolated static func enlargement(of image: NSImage, pixels: CGFloat, screenPixelsPerPixel: CGFloat,
                                        zoomScale: CGFloat) -> CGFloat {
        if image.hasPixels { return max(1, screenPixelsPerPixel) }
        let size = pixels * screenPixelsPerPixel
        guard zoomScale > 1, size > 0 else { return 1 }
        return size / max(1, (size / zoomScale).rounded())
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

    @Environment(\.pixelInspector) private var inspector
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
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        // Hover events can stop while the button is down.
                        inspector?.pointer = value.location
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

extension AlignedCanvasLayout {
    /// Stripe width, in canvas pixels, of the size-mismatch hatch, matching Difference mode.
    var hatchStripeWidth: CGFloat { ImageDiffRenderer.hatchStripeWidth(forCanvas: canvas) }
}

/// One image drawn on an `AlignedCanvasLayout`: pinned top-left at its pixel size, with the part
/// of the canvas it doesn't cover hatched like Difference mode. Applies the shared zoom/pan to the
/// whole canvas, so every layer built from the same layout stays registered. Gestures are left to
/// the caller.
struct AlignedImageLayer: View {
    let image: ShownImage
    let layout: AlignedCanvasLayout
    let zoom: ZoomPanState
    let viewSize: CGSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let fitScale = layout.fitScale(in: viewSize)
        let placement = ImagePlacement(layout: layout, viewSize: viewSize, zoom: zoom, displayScale: displayScale)
        ZStack(alignment: .topLeading) {
            let uncovered = layout.uncoveredRects(for: image.pixelSize)
            if !uncovered.isEmpty, fitScale > 0 {
                // Under the image, so the hatch's edge, soft once enlarged, never covers its pixels.
                // Drawn at the fit size and enlarged from there: at actual pixels a large canvas
                // would otherwise need a drawing surface as big as the image itself.
                SizeMismatchHatch(rects: uncovered, stripeWidth: layout.hatchStripeWidth, scale: fitScale)
                    .frame(width: layout.canvas.width * fitScale, height: layout.canvas.height * fitScale)
                    .scaleEffect(placement.pointsPerPixel.width / fitScale, anchor: .topLeading)
                    .offset(x: placement.origin.x, y: placement.origin.y)
            }
            PlacedImage(image: image.drawn, placement: placement.reduced(by: image.reduction), zoomScale: zoom.scale)
        }
        .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// A zoomable, pannable `AlignedImageLayer`, the aligned counterpart of `ZoomableImageView`.
struct AlignedImageView: View {
    let image: ShownImage
    let layout: AlignedCanvasLayout
    let zoom: ZoomPanState

    var body: some View {
        GeometryReader { geo in
            AlignedImageLayer(image: image, layout: layout, zoom: zoom, viewSize: geo.size)
                .contentShape(Rectangle())
                .zoomPanGestures(zoom)
                .inspectsPixels(in: geo, extent: layout.canvas) {
                    ImagePlacement(layout: layout, viewSize: geo.size, zoom: zoom, displayScale: $0)
                }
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

    /// The most memory one render may take unless the user allows more. Images can come from anyone,
    /// and a small file can hold an enormous one.
    static let maximumBytes = 4 << 30

    /// The most pixels a difference image gets, 800 MB. macOS shows nothing for an image of 1 GB, without
    /// an error; one of 799 MB was the largest seen drawn.
    static let maximumOutputPixels = 200_000_000

    /// How many times to halve the difference image of a `canvas` to stay within `maximumPixels`.
    /// Every pixel is still compared and counted; each output pixel shows the largest change in its block.
    static func outputHalvings(canvas: CGSize, maximumPixels: Int = maximumOutputPixels) -> Int {
        guard canvas.width.isFinite, canvas.height.isFinite else { return 0 }
        var halvings = 0
        while outputPixels(canvas.width, canvas.height, halvings: halvings) > Double(maximumPixels) { halvings += 1 }
        return halvings
    }

    private static func outputPixels(_ width: Double, _ height: Double, halvings: Int) -> Double {
        let block = pow(2, Double(halvings))
        return (width / block).rounded(.up) * (height / block).rounded(.up)
    }

    /// The most memory comparing `a` and `b` takes, known before either is decoded. The canvas counts
    /// apart from the images: a very wide one and a very tall one are small, but their canvas isn't.
    static func renderBytes(_ a: DecodedSize, _ b: DecodedSize) -> Double {
        let overlap = min(a.width, b.width) * min(a.height, b.height)
        let canvas = CGSize(width: max(a.width, b.width), height: max(a.height, b.height))
        let halvings = outputHalvings(canvas: canvas)
        let outputOverlap = outputPixels(min(a.width, b.width), min(a.height, b.height), halvings: halvings)
        let outputCanvas = outputPixels(canvas.width, canvas.height, halvings: halvings)
        // Both sides at 16 bits per channel, the difference at 8, and a canvas with the hatch.
        return a.bytes + b.bytes + overlap * (8 + 8) + outputOverlap * 4
            + (canvas.width * canvas.height > overlap ? outputCanvas * 4 : 0)
    }

    static func memoryNeed(_ a: NSImage, _ b: NSImage) -> MemoryNeed {
        MemoryNeed(needed: renderBytes(DecodedSize(a), DecodedSize(b)))
    }

    /// `kept` is an earlier render that stays in memory meanwhile.
    static func isTooLarge(_ a: NSImage, _ b: NSImage, besides kept: NSImage? = nil,
                           maximumBytes: Int = maximumBytes) -> Bool {
        let keptBytes = kept.map { DecodedSize($0).bytes } ?? 0
        return !(renderBytes(DecodedSize(a), DecodedSize(b)) + keptBytes <= Double(maximumBytes))
    }

    /// The full-resolution pixels of `image`. Prefers the largest bitmap representation so the
    /// result doesn't depend on the image's point size (DPI); falls back to rendering at the
    /// representation's pixel size for vector or otherwise non-bitmap images, up to 1 GB: past
    /// 2 GB it could come out blank, which nothing later on would notice.
    static func cgImage(from image: NSImage) -> CGImage? {
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        if let best = bitmaps.max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
           let cg = best.cgImage {
            return cg
        }
        // An identity CTM keeps AppKit from picking up the main screen's backing scale, so the
        // fallback rasterizes at the same size on every Mac.
        var rect = CGRect(origin: .zero, size: image.pixelSize)
        guard rect.width * rect.height * 4 <= Double(1 << 30) else { return nil }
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
    /// `allowsAnySize` skips the memory limit, for a pair the user chose to compare anyway.
    static func differenceWithStats(_ a: NSImage, _ b: NSImage, amplify: Bool = true,
                                    tolerance: Double = 0, allowsAnySize: Bool = false,
                                    maximumBytes: Int = maximumBytes, shouldStop: () -> Bool = { false })
        -> (image: NSImage, stats: PixelDifferenceStats, reduction: Int)? {
        // Before anything is decoded, since a PDF is drawn at its full size here.
        guard allowsAnySize || !isTooLarge(a, b, maximumBytes: maximumBytes), !shouldStop(),
              let ca = cgImage(from: a), !shouldStop(), let cb = cgImage(from: b), !shouldStop(),
              let result = differenceWithStats(ca, cb, amplify: amplify, tolerance: tolerance,
                                               allowsAnySize: allowsAnySize, maximumBytes: maximumBytes,
                                               shouldStop: shouldStop) else { return nil }
        return (bitmapImage(result.image), result.stats, result.reduction)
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
    /// An image that would have over `maximumOutputPixels` comes out halved (`outputHalvings`);
    /// `reduction` is how many canvas pixels one of its pixels then covers each way.
    static func differenceWithStats(_ a: CGImage, _ b: CGImage, amplify: Bool = true,
                                    tolerance: Double = 0, allowsAnySize: Bool = false,
                                    maximumBytes: Int = maximumBytes, maximumOutputPixels: Int = maximumOutputPixels,
                                    shouldStop: () -> Bool = { false })
        -> (image: CGImage, stats: PixelDifferenceStats, reduction: Int)? {
        let fullCanvas = canvasSize(a, b)
        let halvings = outputHalvings(canvas: fullCanvas, maximumPixels: maximumOutputPixels)
        func halved(_ length: Int) -> Int { (length + (1 << halvings) - 1) >> halvings }
        let canvas = CGSize(width: halved(max(a.width, b.width)), height: halved(max(a.height, b.height)))
        let overlapWidth = min(a.width, b.width)
        let overlapHeight = min(a.height, b.height)
        guard canvas.width > 0, canvas.height > 0, overlapWidth > 0, overlapHeight > 0,
              allowsAnySize || renderBytes(DecodedSize(a), DecodedSize(b)) <= Double(maximumBytes) else { return nil }

        // Compare in a 16-bit-per-channel buffer in a wide working space, so neither out-of-sRGB
        // colors (Display P3 screenshots) nor sub-8-bit steps (16-bit images) are clamped or
        // quantized into false "no change" before the subtraction.
        var colorSpace = workingColorSpace(a, b)
        if rgba16Context(nil, width: 1, height: 1, colorSpace: colorSpace) == nil,
           let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
            colorSpace = p3
        }
        guard let aPixels = topLeftRGBA16(of: a, width: overlapWidth, height: overlapHeight, colorSpace: colorSpace,
                                          shouldStop: shouldStop), !shouldStop(),
              let bPixels = topLeftRGBA16(of: b, width: overlapWidth, height: overlapHeight, colorSpace: colorSpace,
                                          shouldStop: shouldStop), !shouldStop() else { return nil }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let outWidth = halved(overlapWidth), outHeight = halved(overlapHeight)
        guard let ctx = CGContext(data: nil, width: outWidth, height: outHeight,
                                  bitsPerComponent: 8, bytesPerRow: outWidth * 4,
                                  space: colorSpace, bitmapInfo: bitmapInfo),
              let base = ctx.data else {
            return nil
        }
        let outRowStride = ctx.bytesPerRow
        let out = base.bindMemory(to: UInt8.self, capacity: outRowStride * outHeight)
        out.update(repeating: 0, count: outRowStride * outHeight)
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
                        let row = out + (y >> halvings) * outRowStride
                        for x in 0..<overlapWidth {
                            let d = PixelDifference.deltas(pa, pb, pixel: y * overlapWidth + x)
                            let o = (x >> halvings) * 4
                            row[o + 3] = 255
                            if d.max > 0 { differing += 1 }
                            guard PixelDifference.isChanged(d.max, threshold: threshold) else { continue }
                            changed += 1
                            let (dr, dg, db) = (d.r, d.g, d.b)
                            if amplify {
                                row[o] = max(row[o], lut[dr])
                                row[o + 1] = max(row[o + 1], lut[dg])
                                row[o + 2] = max(row[o + 2], lut[db])
                            } else {
                                // 16-bit → 8-bit with rounding; exact for 8-bit sources (×257).
                                row[o] = max(row[o], UInt8((dr + 128) / 257))
                                row[o + 1] = max(row[o + 1], UInt8((dg + 128) / 257))
                                row[o + 2] = max(row[o + 2], UInt8((db + 128) / 257))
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
            return (overlapImage, stats, 1 << halvings)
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

        guard !shouldStop(), let composed = context.createCGImage(output, from: bounds) else { return nil }
        return (composed, stats, 1 << halvings)
    }

    /// The space both bitmaps are compared in, in Difference and in the pixel inspector.
    static func workingColorSpace(_ a: CGImage, _ b: CGImage) -> CGColorSpace {
        workingColorSpace(for: [a, b])
    }

    /// The images' own RGB space when they share one (no conversion at all), otherwise Display P3,
    /// which holds sRGB and P3 sources without clipping. Grays fit in sRGB.
    static func workingColorSpace(for images: [CGImage]) -> CGColorSpace {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? srgb
        let spaces = images.map { image -> CGColorSpace in
            let space = sourceColorSpace(of: image)
            if space.model == .monochrome { return srgb }
            return space.model == .rgb && space.supportsOutput ? space : p3
        }
        guard let first = spaces.first else { return srgb }
        return spaces.allSatisfy { $0 == first } ? first : p3
    }

    /// The space an image's colors are given in: a palette's own, and sRGB for an untagged image.
    static func sourceColorSpace(of image: CGImage) -> CGColorSpace {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard var space = image.colorSpace else { return srgb }
        if space.model == .indexed, let base = space.baseColorSpace { space = base }
        return space == CGColorSpaceCreateDeviceRGB() ? srgb : space
    }

    /// Renders the top-left `width × height` pixel region of `image` into a premultiplied RGBA
    /// buffer with 16 bits per channel (little-endian, the byte order of every Mac) in `colorSpace`.
    ///
    /// In bands, because Core Graphics draws nothing, without an error, into a bitmap of over 2 GB. Two
    /// undrawn buffers would count as identical, so each band's first and last pixel start as `undrawn`,
    /// and the result is `nil` when `draw` leaves one behind.
    static func topLeftRGBA16(of image: CGImage, width: Int, height: Int, colorSpace: CGColorSpace,
                              maximumBandBytes: Int = 1 << 30, shouldStop: () -> Bool = { false },
                              draw: (CGContext, CGImage, CGRect) -> Void = { $0.draw($1, in: $2) }) -> [UInt16]? {
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt16](repeating: 0, count: width * height * 4)
        let rowBytes = width * 8
        let bandHeight = max(1, maximumBandBytes / rowBytes)
        let drawn = buffer.withUnsafeMutableBufferPointer { pixels -> Bool in
            for top in stride(from: 0, to: height, by: bandHeight) {
                let rows = min(bandHeight, height - top)
                let first = top * width * 4
                let last = first + (rows * width - 1) * 4
                guard !shouldStop(), let ctx = rgba16Context(pixels.baseAddress! + first, width: width, height: rows,
                                                             colorSpace: colorSpace) else { return false }
                for marked in [first, last] {
                    for channel in 0..<4 { pixels[marked + channel] = undrawn[channel] }
                }
                ctx.interpolationQuality = .none
                ctx.setBlendMode(.copy)
                // Core Graphics counts up from the bottom: the image's top edge goes `top` rows above
                // the band's, and what is outside the band is cropped.
                draw(ctx, image, CGRect(x: 0, y: CGFloat(rows + top - image.height),
                                        width: CGFloat(image.width), height: CGFloat(image.height)))
                ctx.flush()
                for marked in [first, last] where pixels[marked..<marked + 4].elementsEqual(undrawn) { return false }
            }
            return true
        }
        return drawn ? buffer : nil
    }

    /// Colors without alpha, which only a glow has, and hardly these.
    static let undrawn: [UInt16] = [65535, 4660, 22136, 0]

    /// `nil` in a space that a 16-bit integer context can't use (extended/HDR float images).
    private static func rgba16Context(_ data: UnsafeMutableRawPointer?, width: Int, height: Int,
                                      colorSpace: CGColorSpace) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGImageByteOrderInfo.order16Little.rawValue)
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
    /// The most memory turning one image upright may take.
    static let maximumUprightBytes = 2 << 30

    /// The memory turning `image` upright takes: the decoded image and its copy.
    static func uprightBytes(_ image: DecodedSize, isDeep: Bool) -> Double {
        image.bytes + image.width * image.height * (isDeep ? 8 : 4)
    }

    /// Whether the upright copy gets 16 bits per channel. Translucent 8-bit sources do too:
    /// premultiplying into 8 bits would round their colors, and the difference renderer compares at
    /// 16 bits, so alpha edges of an oriented image would faintly differ from an upright copy.
    private static func needsDeepCopy(_ image: CGImage) -> Bool {
        image.bitsPerComponent > 8 || ![.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
    }

    static func image(from data: Data, maximumUprightBytes: Int = maximumUprightBytes) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let orientation = orientation(of: source), orientation != .up,
           let stored = CGImageSourceCreateImageAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) {
            // Not opened rather than shown sideways.
            guard uprightBytes(DecodedSize(stored), isDeep: needsDeepCopy(stored)) <= Double(maximumUprightBytes) else {
                return nil
            }
            if let upright = upright(stored, orientation: orientation) {
                return ImageDiffRenderer.bitmapImage(upright)
            }
        }
        guard let image = NSImage(data: data) else { return nil }
        keepLargestBitmap(of: image)
        // What AppKit gives for a file that only starts like an image.
        guard image.pixelSize.width > 0, image.pixelSize.height > 0 else { return nil }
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

    /// Whether `image(from:)` turns the image in `data` upright.
    static func isTurned(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(orientation).map { $0 != .up } ?? false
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
        guard width > 0, height > 0, let context = Self.context(for: image, width: width, height: height,
                                                                   isDeep: needsDeepCopy(image)) else {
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

    /// A bitmap context for a copy of `image`: its RGB color space where Core Graphics supports it (else
    /// sRGB), at 16 bits per channel if `isDeep` and 8 bits otherwise.
    static func context(for image: CGImage, width: Int, height: Int, isDeep: Bool) -> CGContext? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? srgb
        let premultipliedLast = CGImageAlphaInfo.premultipliedLast.rawValue
        if isDeep,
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

/// An image's size in pixels and in memory, read without decoding it.
struct DecodedSize {
    let width: Double
    let height: Double
    let bytesPerPixel: Double

    var bytes: Double { width * height * bytesPerPixel }

    init(width: Double, height: Double, bitsPerPixel: Int) {
        self.width = width
        self.height = height
        // Decoders widen anything smaller to 4 bytes per pixel.
        bytesPerPixel = max(4, Double(bitsPerPixel) / 8)
    }

    init(_ image: CGImage) {
        self.init(width: Double(image.width), height: Double(image.height), bitsPerPixel: image.bitsPerPixel)
    }

    init(_ image: NSImage) {
        let size = image.pixelSize
        let depth = image.representations.compactMap { ($0 as? NSBitmapImageRep)?.bitsPerPixel }.max() ?? 0
        self.init(width: size.width, height: size.height, bitsPerPixel: depth)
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
}

extension CGSize {
    var pixelDescription: String { "\(Int(width)) × \(Int(height)) px" }
}
