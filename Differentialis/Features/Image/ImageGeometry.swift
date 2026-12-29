import Foundation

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
}

/// One pixel's column and row, counted from the image's top-left corner.
struct PixelPoint: Hashable, Sendable {
    var x: Int
    var y: Int

    func isInside(_ size: CGSize) -> Bool {
        x >= 0 && y >= 0 && CGFloat(x) < size.width && CGFloat(y) < size.height
    }
}

/// Where an image's pixels are in its pane, after fitting, zooming, and panning. `PlacedImage` draws
/// the image there, and the pixel inspector reads from there.
struct ImagePlacement: Equatable {
    /// The pane position of the top-left corner of pixel (0, 0).
    let origin: CGPoint
    /// The size of one image pixel on screen. Width and height differ only for an image whose
    /// horizontal and vertical DPI do.
    let pointsPerPixel: CGSize

    /// An image on the canvas it shares with the other side: Split, One-Up, and Difference.
    init(layout: AlignedCanvasLayout, viewSize: CGSize, zoom: ZoomPanState, displayScale: CGFloat) {
        let scale = zoom.baseScale(fitScale: layout.fitScale(in: viewSize), displayScale: displayScale)
        let shift = zoom.basis == .actualPixels ? layout.overlapShift : .zero
        self.init(size: layout.canvas, shift: shift, scale: CGSize(width: scale, height: scale),
                  viewSize: viewSize, zoom: zoom, displayScale: displayScale)
    }

    /// An image in a pane of its own: Two-Up, and a side without a counterpart. `naturalSize` is the
    /// image's size in points, which Fit takes its proportions from.
    init(pixelSize: CGSize, naturalSize: CGSize, alignedWith other: CGSize?, viewSize: CGSize,
         zoom: ZoomPanState, displayScale: CGFloat) {
        guard zoom.basis == .fit else {
            self.init(layout: AlignedCanvasLayout([pixelSize, other ?? pixelSize]), viewSize: viewSize,
                      zoom: zoom, displayScale: displayScale)
            return
        }
        let shape = naturalSize.width > 0 && naturalSize.height > 0 ? naturalSize : pixelSize
        let fit = AlignedCanvasLayout([shape]).fitScale(in: viewSize)
        let scale = CGSize(width: pixelSize.width > 0 ? shape.width * fit / pixelSize.width : 0,
                           height: pixelSize.height > 0 ? shape.height * fit / pixelSize.height : 0)
        self.init(size: pixelSize, shift: .zero, scale: scale, viewSize: viewSize, zoom: zoom,
                  displayScale: displayScale)
    }

    private init(origin: CGPoint, pointsPerPixel: CGSize) {
        self.origin = origin
        self.pointsPerPixel = pointsPerPixel
    }

    /// The placement of a copy of the image that has one pixel for every `factor` of its own, across and down.
    func reduced(by factor: CGSize) -> ImagePlacement {
        ImagePlacement(origin: origin, pointsPerPixel: CGSize(width: pointsPerPixel.width * factor.width,
                                                              height: pointsPerPixel.height * factor.height))
    }

    /// `size` and `shift` are in image pixels; `scale` is points per pixel before zooming.
    private init(size: CGSize, shift: CGSize, scale: CGSize, viewSize: CGSize, zoom: ZoomPanState,
                 displayScale: CGFloat) {
        pointsPerPixel = CGSize(width: scale.width * zoom.scale, height: scale.height * zoom.scale)
        // On a whole screen pixel, so that actual pixels stay crisp.
        func snapped(_ value: CGFloat) -> CGFloat {
            displayScale > 0 ? (value * displayScale).rounded() / displayScale : value
        }
        origin = CGPoint(
            x: snapped(viewSize.width / 2 + zoom.offset.width + (shift.width - size.width / 2) * pointsPerPixel.width),
            y: snapped(viewSize.height / 2 + zoom.offset.height + (shift.height - size.height / 2) * pointsPerPixel.height))
    }

    /// The pixel under `point`, or `nil` where `size` (in pixels) has none.
    func pixel(at point: CGPoint, within size: CGSize) -> PixelPoint? {
        let x = ((point.x - origin.x) / pointsPerPixel.width).rounded(.down)
        let y = ((point.y - origin.y) / pointsPerPixel.height).rounded(.down)
        // Checked before converting: a pane with no size yet gives infinities, which `Int` traps on.
        guard x >= 0, y >= 0, x < size.width, y < size.height else { return nil }
        return PixelPoint(x: Int(x), y: Int(y))
    }

    /// The square `pixel` covers in the pane.
    func rect(of pixel: PixelPoint) -> CGRect {
        CGRect(x: origin.x + CGFloat(pixel.x) * pointsPerPixel.width,
               y: origin.y + CGFloat(pixel.y) * pointsPerPixel.height,
               width: pointsPerPixel.width, height: pointsPerPixel.height)
    }
}

/// Which corner of the canvas the inspector's panel sits in, so it doesn't cover the pointer.
enum PixelInspectorCorner: CaseIterable {
    /// In order of preference.
    case bottomLeft, topLeft, bottomRight, topRight

    static let margin: CGFloat = 12

    /// The first corner where the panel stays clear of the pointer. `pointer` and `canvas` are in the
    /// same coordinates.
    static func clear(of pointer: CGPoint?, canvas: CGRect, panel: CGSize) -> PixelInspectorCorner {
        guard let pointer, canvas.contains(pointer) else { return .bottomLeft }
        return allCases.first { !$0.area(canvas: canvas, panel: panel).contains(pointer) } ?? .bottomLeft
    }

    /// The panel and the margin around it.
    private func area(canvas: CGRect, panel: CGSize) -> CGRect {
        let size = CGSize(width: panel.width + Self.margin * 2, height: panel.height + Self.margin * 2)
        let isLeft = self == .bottomLeft || self == .topLeft
        let isTop = self == .topLeft || self == .topRight
        return CGRect(x: isLeft ? canvas.minX : canvas.maxX - size.width,
                      y: isTop ? canvas.minY : canvas.maxY - size.height, width: size.width, height: size.height)
    }
}
