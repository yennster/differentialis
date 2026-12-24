import Foundation
import Testing
@testable import Differentialis

@Suite("Image zoom scale and sharp pixels")
struct ImageZoomTests {
    @Test("Fit follows the pane; actual pixels follow only the screen")
    func baseScale() {
        let zoom = ZoomPanState()
        #expect(zoom.baseScale(fitScale: 0.25, displayScale: 2) == 0.25)
        zoom.showActualPixels()
        // One image pixel is one screen pixel: half a point on Retina, for any fit scale.
        #expect(zoom.baseScale(fitScale: 0.25, displayScale: 2) == 0.5)
        #expect(zoom.baseScale(fitScale: 7, displayScale: 2) == 0.5)
        #expect(zoom.baseScale(fitScale: 0.25, displayScale: 1) == 1)
        #expect(zoom.baseScale(fitScale: 0.25, displayScale: 0) == 1)
    }

    @Test("Fit and 1:1 recenter, and zooming continues from either")
    func switching() {
        let zoom = ZoomPanState()
        #expect(zoom.isAtStart(of: .fit) && !zoom.isAtStart(of: .actualPixels))
        zoom.zoom(by: 8)
        zoom.offset = CGSize(width: 900, height: -40)
        #expect(!zoom.isAtStart(of: .fit))

        zoom.showActualPixels()
        #expect(zoom.isAtStart(of: .actualPixels) && !zoom.isAtStart(of: .fit))
        #expect(zoom.scale == 1 && zoom.offset == .zero)
        zoom.zoom(by: 2)
        #expect(zoom.basis == .actualPixels && zoom.scale == 2)
        zoom.offset = CGSize(width: 1, height: 0)
        #expect(!zoom.isAtStart(of: .actualPixels))

        zoom.reset()
        #expect(zoom.isAtStart(of: .fit))
    }

    @Test("Zoom stays within its limits")
    func limits() {
        let zoom = ZoomPanState()
        zoom.zoom(by: 1000)
        #expect(zoom.scale == ZoomPanState.maximumScale)
        zoom.zoom(by: 0.00001)
        #expect(zoom.scale == ZoomPanState.minimumScale)
    }

    @Test("Pixels turn sharp at two screen pixels each, not at a zoom percentage")
    func sharpness() {
        // A 4000 px image fit into 800 points on Retina: 0.4 screen pixels per image pixel.
        #expect(!PixelSharpness.isSharp(pointsPerPixel: 0.2, displayScale: 2))
        #expect(!PixelSharpness.isSharp(pointsPerPixel: 0.2 * 4, displayScale: 2))
        #expect(PixelSharpness.isSharp(pointsPerPixel: 0.2 * 6, displayScale: 2))
        // A 16 px icon filling the same pane is enlarged before any zooming.
        #expect(PixelSharpness.isSharp(pointsPerPixel: 50, displayScale: 2))
        // The threshold itself counts, and depends on the screen.
        #expect(PixelSharpness.isSharp(pointsPerPixel: 1, displayScale: 2))
        #expect(!PixelSharpness.isSharp(pointsPerPixel: 1, displayScale: 1))
        // Actual size is never enlarged.
        #expect(!PixelSharpness.isSharp(pointsPerPixel: 0.5, displayScale: 2))
    }

    @Test("An unknown stored background falls back, and the checkerboard comes first")
    func backgrounds() {
        #expect(CanvasBackground(rawValue: "plaid") == nil)
        #expect(CanvasBackground.allCases.first == .checkerboard)
        #expect(CanvasBackground.allCases.filter { $0.grayLevel == nil } == [.checkerboard])
    }
}
