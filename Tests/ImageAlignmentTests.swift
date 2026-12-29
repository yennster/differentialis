import Testing
import AppKit
import SwiftUI
@testable import Differentialis

/// Split and One-Up lay A and B out on one top-left-aligned canvas with a shared fit factor, the
/// same way Difference does (issue #50).
@Suite("Image alignment in Split and One-Up")
struct ImageAlignmentTests {
    private struct RGBA: Equatable { var r, g, b, a: UInt8 }

    /// A deterministic, non-uniform bitmap; rows `0..<patternHeight` repeat between images.
    private func makeImage(width: Int, height: Int) -> NSImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = UInt8((x * 37 + y * 11) % 256)
                pixels[i + 1] = UInt8((x * 5 + y * 53) % 256)
                pixels[i + 2] = UInt8((x * y + 17) % 256)
                pixels[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                         bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }

    /// Reads `image` back as top-down RGBA8 rows.
    private func pixels(of image: CGImage) -> [[RGBA]] {
        let w = image.width, h = image.height
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (0..<h).map { y in
            (0..<w).map { x in
                let i = (y * w + x) * 4
                return RGBA(r: buffer[i], g: buffer[i + 1], b: buffer[i + 2], a: buffer[i + 3])
            }
        }
    }

    @MainActor
    private func render(_ image: NSImage, layout: AlignedCanvasLayout, viewSize: CGSize) throws -> [[RGBA]] {
        let renderer = ImageRenderer(content: AlignedImageLayer(image: ShownImage(image), layout: layout,
                                                                zoom: ZoomPanState(), viewSize: viewSize))
        renderer.scale = 1
        let cg = try #require(renderer.cgImage)
        #expect(cg.width == Int(viewSize.width) && cg.height == Int(viewSize.height))
        return pixels(of: cg)
    }

    @Test("The canvas is the largest width and height, fit with one scale")
    func canvasAndScale() {
        let layout = AlignedCanvasLayout([CGSize(width: 40, height: 30), CGSize(width: 50, height: 20)])
        #expect(layout.canvas == CGSize(width: 50, height: 30))
        #expect(layout.overlap == CGSize(width: 40, height: 20))
        #expect(layout.overlapShift == CGSize(width: 5, height: 5))
        #expect(AlignedCanvasLayout([CGSize(width: 7, height: 4)]).overlapShift == .zero)
        #expect(layout.fitScale(in: CGSize(width: 100, height: 300)) == 2)
        #expect(layout.fitScale(in: CGSize(width: 500, height: 60)) == 2)
        #expect(layout.fitScale(in: .zero) == 0)
        #expect(AlignedCanvasLayout([]).fitScale(in: CGSize(width: 10, height: 10)) == 0)
    }

    @Test("Uncovered regions are the right strip and the strip under the image, top-down")
    func uncoveredRects() {
        let layout = AlignedCanvasLayout([CGSize(width: 100, height: 80), CGSize(width: 60, height: 50)])
        #expect(layout.uncoveredRects(for: CGSize(width: 100, height: 80)).isEmpty)
        #expect(layout.uncoveredRects(for: CGSize(width: 60, height: 50)) ==
                [CGRect(x: 60, y: 0, width: 40, height: 80), CGRect(x: 0, y: 50, width: 60, height: 30)])
        #expect(layout.uncoveredRects(for: CGSize(width: 100, height: 50)) ==
                [CGRect(x: 0, y: 50, width: 100, height: 30)])
        #expect(layout.uncoveredRects(for: .zero) == [CGRect(x: 0, y: 0, width: 100, height: 80)])

        // Same regions Difference hatches, once Core Image's bottom-up rects are flipped.
        let canvas = CGRect(origin: .zero, size: layout.canvas)
        let flipped = ImageDiffRenderer.uncoveredRects(canvas: canvas, overlap: CGRect(x: 0, y: 30, width: 60, height: 50))
            .map { CGRect(x: $0.minX, y: canvas.height - $0.maxY, width: $0.width, height: $0.height) }
        #expect(flipped == layout.uncoveredRects(for: CGSize(width: 60, height: 50)))
    }

    @Test("A shorter image keeps its pixels where the taller one has them and hatches the rest")
    @MainActor
    func sharedCanvasRendering() throws {
        // B is A cropped 10 px shorter at the bottom. Fit independently, B would be scaled and
        // centered differently from A; on the shared canvas its rows must land on A's rows.
        let a = makeImage(width: 40, height: 30)
        let b = makeImage(width: 40, height: 20)
        let layout = AlignedCanvasLayout([a.pixelSize, b.pixelSize])
        let viewSize = CGSize(width: 80, height: 60)   // fit scale 2, no letterboxing
        let ra = try render(a, layout: layout, viewSize: viewSize)
        let rb = try render(b, layout: layout, viewSize: viewSize)

        func close(_ p: RGBA, _ q: RGBA) -> Bool {
            abs(Int(p.r) - Int(q.r)) <= 3 && abs(Int(p.g) - Int(q.g)) <= 3 && abs(Int(p.b) - Int(q.b)) <= 3
        }
        // Rows away from B's bottom edge (where interpolation could differ) must match.
        for y in 0..<36 {
            for x in 0..<80 {
                #expect(close(ra[y][x], rb[y][x]), "pixel (\(x), \(y)): A \(ra[y][x]) vs B \(rb[y][x])")
            }
        }
        // Below B (canvas rows 20..<30, view rows 40..<60) is the purple size-mismatch hatch.
        for y in 42..<58 {
            for x in 2..<78 {
                let p = rb[y][x]
                #expect(p.a == 255 && p.b > p.g && p.r > p.g && p.b < 170,
                        "pixel (\(x), \(y)) should be hatched: \(p)")
            }
        }
    }

    @MainActor
    private func render(_ view: some View, displayScale: CGFloat) throws -> [[RGBA]] {
        let renderer = ImageRenderer(content: view.environment(\.displayScale, displayScale))
        renderer.scale = displayScale
        return pixels(of: try #require(renderer.cgImage))
    }

    private func isClose(_ p: RGBA, _ q: RGBA) -> Bool {
        abs(Int(p.r) - Int(q.r)) <= 3 && abs(Int(p.g) - Int(q.g)) <= 3 && abs(Int(p.b) - Int(q.b)) <= 3
    }

    /// Checks that every screen pixel has the color of the image pixel under it, for an image drawn
    /// from the top-left corner at one screen pixel per image pixel.
    private func expectSamePixels(_ rendered: [[RGBA]], _ source: [[RGBA]],
                                  sourceLocation: SourceLocation = #_sourceLocation) {
        var wrong: [String] = []
        for y in 0..<source.count {
            for x in 0..<source[0].count
            where !isClose(rendered[y][x], source[y][x]) {
                wrong.append("(\(x), \(y)) is \(rendered[y][x]), not \(source[y][x])")
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) wrong pixels: \(wrong.prefix(5).joined(separator: "; "))",
                sourceLocation: sourceLocation)
    }

    // ImageRenderer smooths images whatever interpolation they ask for, unlike a window, so this
    // checks what is asked for rather than rendered pixels.
    @Test("Enlarged pixels are drawn as squares; shrunk ones and vector images are smoothed")
    func enlargedPixelInterpolation() throws {
        let bitmap = makeImage(width: 4, height: 4)
        #expect(PlacedImage.interpolation(for: bitmap, pointsPerPixel: 1, displayScale: 2) == .none)
        #expect(PlacedImage.interpolation(for: bitmap, pointsPerPixel: 1, displayScale: 1) == .high)
        #expect(PlacedImage.interpolation(for: bitmap, pointsPerPixel: 0.5, displayScale: 2) == .high)
        #expect(PlacedImage.interpolation(for: try makePDF(), pointsPerPixel: 8, displayScale: 2) == .high)
    }

    /// A 20 x 20 point page with a black square from (2, 9) to (11, 18), counted from the top left.
    private func makePDF() throws -> NSImage {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 20, height: 20)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 2, y: 2, width: 9, height: 9))
        context.endPDFPage()
        context.closePDF()
        return try #require(NSImage(data: data as Data))
    }

    // ImageRenderer draws a PDF at its own size and enlarges that, unlike a window, so this checks the
    // layout rather than rendered pixels.
    @Test("A PDF is laid out as large as Fit shows it, and only zooming enlarges that")
    func vectorEnlargement() throws {
        let pdf = try makePDF(), bitmap = makeImage(width: 20, height: 20)
        func enlargement(_ image: NSImage, _ scale: CGFloat, zoom: CGFloat) -> CGFloat {
            PlacedImage.enlargement(of: image, pixels: 20, screenPixelsPerPixel: scale, zoomScale: zoom)
        }
        #expect(enlargement(pdf, 20, zoom: 1) == 1 && enlargement(pdf, 10, zoom: 0.5) == 1)
        #expect(enlargement(pdf, 60, zoom: 3) == 3)
        // 20 x 1.02 is 20.4 screen pixels before zooming, laid out as 20.
        #expect(abs(enlargement(pdf, 1.02 * 24, zoom: 24) - 20.4 * 24 / 20) < 0.0001)
        #expect(enlargement(pdf, 0, zoom: 2) == 1)
        #expect(enlargement(bitmap, 20, zoom: 1) == 20 && enlargement(bitmap, 0.5, zoom: 2) == 1)
    }

    @Test("At 1:1, an image that can't be centered on whole pixels stays crisp", arguments: [1, 2] as [CGFloat])
    @MainActor
    func actualPixelsOffCenter(displayScale: CGFloat) throws {
        let image = makeImage(width: 41, height: 23)
        let source = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
        let zoom = ZoomPanState()
        zoom.showActualPixels()
        zoom.offset = CGSize(width: 0.3, height: -0.3)
        let viewSize = CGSize(width: 60 / displayScale, height: 40 / displayScale)
        let origin = ImagePlacement(layout: AlignedCanvasLayout([image.pixelSize]), viewSize: viewSize, zoom: zoom,
                                    displayScale: displayScale).origin
        let x = Int((origin.x * displayScale).rounded()), y = Int((origin.y * displayScale).rounded())
        let out = try render(ZoomableImageLayer(image: ShownImage(image), zoom: zoom, viewSize: viewSize), displayScale: displayScale)
        expectSamePixels(out[y..<(y + 23)].map { Array($0[x..<(x + 41)]) }, source)
    }

    @Test("1:1 copies image pixels to screen pixels exactly", arguments: [1, 2] as [CGFloat])
    @MainActor
    func actualPixels(displayScale: CGFloat) throws {
        let image = makeImage(width: 41, height: 23)
        let source = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
        let zoom = ZoomPanState()
        zoom.showActualPixels()
        let layout = AlignedCanvasLayout([image.pixelSize])
        let viewSize = CGSize(width: 41 / displayScale, height: 23 / displayScale)
        expectSamePixels(try render(ZoomableImageLayer(image: ShownImage(image), zoom: zoom, viewSize: viewSize),
                                    displayScale: displayScale), source)
        expectSamePixels(try render(AlignedImageLayer(image: ShownImage(image), layout: layout, zoom: zoom, viewSize: viewSize),
                                    displayScale: displayScale), source)
    }

    @Test("At 1:1, Two-Up panes put the same pixel in the same place when sizes differ")
    @MainActor
    func twoUpAlignmentAtActualPixels() throws {
        let a = makeImage(width: 40, height: 60), b = makeImage(width: 30, height: 20)
        let zoom = ZoomPanState()
        zoom.showActualPixels()
        let viewSize = CGSize(width: 60, height: 80)   // the shared 30 x 20 is centered, from (15, 30)
        for (image, other) in [(a, b), (b, a)] {
            let out = try render(ZoomableImageLayer(image: ShownImage(image), alignedWith: ShownImage(other), zoom: zoom, viewSize: viewSize),
                                 displayScale: 1)
            let source = pixels(of: try #require(ImageDiffRenderer.cgImage(from: image)))
            for (x, y) in [(0, 0), (29, 19), (13, 7)] {
                #expect(isClose(out[30 + y][15 + x], source[y][x]), "(\(x), \(y))")
            }
        }
    }

    @Test("Split shows the background, not B, through A's transparent areas")
    @MainActor
    func splitTransparency() throws {
        let clear = NSImage(size: NSSize(width: 40, height: 30))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        clear.addRepresentation(rep)
        let b = makeImage(width: 40, height: 30)
        func split(_ a: NSImage, _ b: NSImage) throws -> [[RGBA]] {
            try render(SplitImageView(a: ShownImage(a), b: ShownImage(b), fraction: .constant(0.5), zoom: ZoomPanState())
                .frame(width: 400, height: 300), displayScale: 1)
        }
        let withB = try split(clear, b), without = try split(clear, clear)
        // Clear of the labels at the top and the divider in the middle.
        for x in stride(from: 10, to: 180, by: 17) { #expect(withB[250][x] == without[250][x], "x \(x)") }
        for x in stride(from: 220, to: 390, by: 17) { #expect(withB[250][x] != without[250][x], "x \(x)") }
    }

    @Test("A file with several sizes is reduced to its largest")
    func largestVersion() throws {
        let reps = try [(32, 8), (32, 64), (16, 16)].map { size in
            NSBitmapImageRep(cgImage: try #require(ImageDiffRenderer.cgImage(from: makeImage(width: size.0, height: size.1))))
        }
        let tiff = try #require(NSBitmapImageRep.representationOfImageReps(in: reps, using: .tiff, properties: [:]))
        #expect(try #require(NSImage(data: tiff)).representations.count == 3)
        let image = try #require(ImageDecoder.image(from: tiff))
        #expect(image.representations.map(\.pixelsWide) == [32])
        #expect(image.pixelSize == CGSize(width: 32, height: 64))
        #expect(image.size.height == image.size.width * 2)   // not the shape of the first version

        let icns = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(icns, "com.apple.icns" as CFString, 3, nil))
        for side in [16, 128, 32] {
            CGImageDestinationAddImage(destination, try #require(ImageDiffRenderer.cgImage(from: makeImage(width: side, height: side))), nil)
        }
        #expect(CGImageDestinationFinalize(destination))
        let icon = try #require(ImageDecoder.image(from: icns as Data))
        #expect(icon.representations.map(\.pixelsWide) == [128])
    }

    @Test("At 1:1 the hatch still covers exactly the part an image lacks")
    @MainActor
    func hatchAtActualPixels() throws {
        let a = makeImage(width: 40, height: 60), b = makeImage(width: 40, height: 20)
        let layout = AlignedCanvasLayout([a.pixelSize, b.pixelSize])
        let zoom = ZoomPanState()
        zoom.showActualPixels()
        // Twice the canvas, so Fit (2x) and 1:1 differ. The shared top 20 rows are centered, which
        // puts the canvas at (20, 50).
        let out = try render(AlignedImageLayer(image: ShownImage(b), layout: layout, zoom: zoom,
                                               viewSize: CGSize(width: 80, height: 120)), displayScale: 1)
        let source = pixels(of: try #require(ImageDiffRenderer.cgImage(from: b)))
        #expect(isClose(out[50 + 5][20 + 5], source[5][5]))
        #expect((0..<40).allSatisfy { isClose(out[50 + 19][20 + $0], source[19][$0]) })
        for y in (50 + 22)..<(50 + 58) {
            for x in 22..<58 {
                let p = out[y][x]
                #expect(p.a == 255 && p.b > p.g && p.r > p.g && p.b < 170, "(\(x), \(y)) should be hatched: \(p)")
            }
        }
        #expect(out[50 + 62][40].a == 0 && out[80][16].a == 0 && out[80][64].a == 0)
    }
}
