import Foundation
import Testing
@testable import Differentialis

/// Which image pixel is under the pointer, for the pixel inspector (issue #105).
@Suite("Point to pixel mapping")
struct ImageGeometryTests {
    private let view = CGSize(width: 200, height: 100)

    private func placement(_ sizes: [CGSize], zoom: ZoomPanState, displayScale: CGFloat = 1) -> ImagePlacement {
        ImagePlacement(layout: AlignedCanvasLayout(sizes), viewSize: view, zoom: zoom, displayScale: displayScale)
    }

    @Test("A reduced copy is drawn over the same area as the image it stands for")
    func reducedPlacement() {
        let zoom = ZoomPanState()
        zoom.scale = 3
        zoom.offset = CGSize(width: 7, height: -4)
        let full = ImagePlacement(layout: AlignedCanvasLayout([CGSize(width: 400, height: 200)]),
                                  viewSize: CGSize(width: 100, height: 100), zoom: zoom, displayScale: 2)
        let reduced = full.reduced(by: CGSize(width: 4, height: 2))
        #expect(reduced.origin == full.origin)
        #expect(reduced.pointsPerPixel.width * 100 == full.pointsPerPixel.width * 400)
        #expect(reduced.pointsPerPixel.height * 100 == full.pointsPerPixel.height * 200)
    }

    @Test("Fit centers the canvas and maps its corners")
    func fit() {
        let size = CGSize(width: 40, height: 40)   // 2.5 points per pixel, from (50, 0)
        let p = placement([size], zoom: ZoomPanState())
        #expect(p.origin == CGPoint(x: 50, y: 0) && p.pointsPerPixel == CGSize(width: 2.5, height: 2.5))
        #expect(p.pixel(at: CGPoint(x: 50, y: 0), within: size) == PixelPoint(x: 0, y: 0))
        #expect(p.pixel(at: CGPoint(x: 52.4, y: 2.6), within: size) == PixelPoint(x: 0, y: 1))
        #expect(p.pixel(at: CGPoint(x: 149.9, y: 99.9), within: size) == PixelPoint(x: 39, y: 39))
        for outside in [CGPoint(x: 49.9, y: 50), CGPoint(x: 150, y: 50), CGPoint(x: 100, y: -0.1), CGPoint(x: 100, y: 100)] {
            #expect(p.pixel(at: outside, within: size) == nil, "\(outside)")
        }
    }

    @Test("Zoom is about the pane's center and pan moves with the pointer")
    func zoomAndPan() {
        let size = CGSize(width: 40, height: 40)
        let zoom = ZoomPanState()
        zoom.zoom(by: 8)   // 20 points per pixel
        let center = CGPoint(x: 100, y: 50)
        #expect(placement([size], zoom: zoom).pixel(at: center, within: size) == PixelPoint(x: 20, y: 20))
        zoom.offset = CGSize(width: 45, height: -25)
        let p = placement([size], zoom: zoom)
        #expect(p.pixel(at: CGPoint(x: 145, y: 25), within: size) == PixelPoint(x: 20, y: 20))
        #expect(p.pixel(at: center, within: size) == PixelPoint(x: 17, y: 21))
    }

    @Test("1:1 follows the screen's scale and centers the part both images cover", arguments: [1, 2] as [CGFloat])
    func actualPixels(displayScale: CGFloat) {
        let a = CGSize(width: 40, height: 60), b = CGSize(width: 30, height: 20)
        let zoom = ZoomPanState()
        zoom.showActualPixels()
        let p = placement([a, b], zoom: zoom, displayScale: displayScale)
        #expect(p.pointsPerPixel.width == 1 / displayScale)
        #expect(p.origin == CGPoint(x: 100 - 15 / displayScale, y: 50 - 10 / displayScale))
        for size in [a, b] {
            let alone = ImagePlacement(pixelSize: size, naturalSize: size, alignedWith: size == a ? b : a,
                                       viewSize: view, zoom: zoom, displayScale: displayScale)
            #expect(alone == p)
        }
    }

    @Test("A smaller image has no pixel where only the other one reaches")
    func differentSizes() {
        let a = CGSize(width: 40, height: 40), b = CGSize(width: 20, height: 10)
        let p = placement([a, b], zoom: ZoomPanState())
        let point = CGPoint(x: 50 + 2.5 * 25.5, y: 2.5 * 5.5)
        #expect(p.pixel(at: point, within: a) == PixelPoint(x: 25, y: 5))
        #expect(p.pixel(at: point, within: b) == nil)
        #expect(!PixelPoint(x: 20, y: 0).isInside(b) && PixelPoint(x: 19, y: 9).isInside(b))
    }

    @Test("Each Two-Up pane fits its own image")
    func twoUpFit() {
        let size = CGSize(width: 400, height: 100)
        let p = ImagePlacement(pixelSize: size, naturalSize: size, alignedWith: CGSize(width: 10, height: 10),
                               viewSize: view, zoom: ZoomPanState(), displayScale: 2)
        #expect(p.origin == CGPoint(x: 0, y: 25) && p.pointsPerPixel == CGSize(width: 0.5, height: 0.5))
    }

    @Test("Pixels that aren't square map per axis")
    func unevenDensity() {
        // 100 x 100 pixels shown as 200 x 100 points.
        let size = CGSize(width: 100, height: 100)
        let p = ImagePlacement(pixelSize: size, naturalSize: CGSize(width: 200, height: 100), alignedWith: nil,
                               viewSize: view, zoom: ZoomPanState(), displayScale: 2)
        #expect(p.pointsPerPixel == CGSize(width: 2, height: 1))
        #expect(p.pixel(at: CGPoint(x: 199, y: 50), within: size) == PixelPoint(x: 99, y: 50))
    }

    @Test("A pixel's square holds exactly the points that map to it")
    func roundTrip() {
        let size = CGSize(width: 37, height: 23)
        for basis in [ZoomPanState.Basis.fit, .actualPixels] {
            for factor in [0.3, 1, 3.7, 24] as [CGFloat] {
                let zoom = ZoomPanState()
                if basis == .actualPixels { zoom.showActualPixels() }
                zoom.zoom(by: factor)
                zoom.offset = CGSize(width: 13.3, height: -7.1)
                let p = placement([size], zoom: zoom, displayScale: 2)
                for pixel in [PixelPoint(x: 0, y: 0), PixelPoint(x: 36, y: 22), PixelPoint(x: 11, y: 5)] {
                    let r = p.rect(of: pixel)
                    for (fx, fy) in [(0.01, 0.01), (0.99, 0.01), (0.5, 0.5), (0.99, 0.99)] {
                        let point = CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)
                        #expect(p.pixel(at: point, within: size) == pixel)
                    }
                }
            }
        }
    }

    @Test("A pane or image without a size has no pixels")
    func degenerate() {
        let size = CGSize(width: 10, height: 10)
        for (image, pane) in [(size, CGSize.zero), (.zero, view)] {
            let shared = ImagePlacement(layout: AlignedCanvasLayout([image]), viewSize: pane, zoom: ZoomPanState(), displayScale: 2)
            let alone = ImagePlacement(pixelSize: image, naturalSize: image, alignedWith: nil, viewSize: pane,
                                       zoom: ZoomPanState(), displayScale: 2)
            for p in [shared, alone] {
                for point in [CGPoint.zero, CGPoint(x: 5, y: 5), CGPoint(x: -5, y: 5)] {
                    #expect(p.pixel(at: point, within: image) == nil)
                }
            }
        }
    }

    @Test("The inspector's panel takes the first corner clear of the pointer")
    func panelCorner() {
        let canvas = CGRect(x: 250, y: 100, width: 800, height: 600)
        func corner(_ x: CGFloat, _ y: CGFloat, height: CGFloat = 130) -> PixelInspectorCorner {
            .clear(of: CGPoint(x: x, y: y), canvas: canvas, panel: CGSize(width: 350, height: height))
        }
        #expect(corner(300, 650) == .topLeft && corner(610, 560) == .topLeft)
        #expect(corner(300, 150) == .bottomLeft && corner(900, 650) == .bottomLeft && corner(650, 400) == .bottomLeft)
        #expect(corner(100, 650) == .bottomLeft)
        // A panel over half as tall as the canvas covers the middle from both left corners.
        #expect(corner(300, 400, height: 350) == .bottomRight)
        #expect(PixelInspectorCorner.clear(of: nil, canvas: canvas, panel: .zero) == .bottomLeft)
    }
}

@Suite("Pixel colors and their difference")
struct PixelColorTests {
    /// An 8-bit color as `PixelSampler` reads it: premultiplied at 16 bits.
    private func color(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) -> PixelColor {
        func channel(_ v: Int) -> UInt16 { UInt16((Double(v * a) * 257 / 255).rounded()) }
        return PixelColor(r: channel(r), g: channel(g), b: channel(b), a: UInt16(a * 257))
    }

    private func text(_ d: PixelColorDelta) -> [String] { [d.r, d.g, d.b, d.a].map(\.text) }

    @Test("Hex values, with alpha last")
    func hex() {
        #expect(color(216, 115, 161).hex == "#D873A1FF")
        #expect(color(0, 5, 255).hex == "#0005FFFF")
        #expect(color(9, 9, 9, 0).hex == "#00000000")
    }

    @Test("Colors are the same however transparent the pixel is")
    func unpremultiplied() {
        for alpha in 1...255 {
            for value in [0, 1, 77, 128, 254, 255] {
                let c = color(value, 255 - value, value, alpha).bytes
                #expect(c == (value, 255 - value, value, alpha), "\(value) at alpha \(alpha)")
            }
        }
    }

    @Test("The difference is B minus A per channel")
    func delta() {
        let d = PixelColorDelta(from: color(216, 115, 161), to: color(200, 200, 161))
        #expect(text(d) == ["\u{2212}16", "+85", "0", "0"] && d.isChanged)
        #expect(d.text == "\u{2212}16 +85 0 0")
        #expect(!PixelColorDelta(from: color(1, 2, 3, 4), to: color(1, 2, 3, 4)).isChanged)
    }

    @Test("A change of alpha alone changes only alpha")
    func alphaOnly() {
        #expect(text(PixelColorDelta(from: color(200, 100, 50), to: color(200, 100, 50, 128))) == ["0", "0", "0", "\u{2212}127"])
    }

    @Test("A 16-bit change under one step isn't shown as none")
    func underOneStep() {
        var other = color(200, 100, 50)
        other.g += 20
        let d = PixelColorDelta(from: color(200, 100, 50), to: other)
        #expect(text(d) == ["0", "<1", "0", "0"] && d.isChanged)
    }
}
