import Foundation
import Observation

/// Shared zoom/pan state so two image panes stay in sync.
@Observable
final class ZoomPanState {
    /// What a `scale` of 1 means.
    enum Basis {
        /// The image fits its pane.
        case fit
        /// One image pixel covers one screen pixel, whatever the size of the image or its pane, so
        /// two panes with different images are both at actual size.
        case actualPixels
    }

    static let minimumScale: CGFloat = 0.1
    static let maximumScale: CGFloat = 24

    var scale: CGFloat = 1
    var offset: CGSize = .zero
    private(set) var basis = Basis.fit

    /// Back to fitting the pane, centered.
    func reset() { restart(from: .fit) }

    /// One image pixel per screen pixel, centered. Zooming afterwards is relative to that size.
    func showActualPixels() { restart(from: .actualPixels) }

    func zoom(by factor: CGFloat) {
        scale = min(Self.maximumScale, max(Self.minimumScale, scale * factor))
    }

    /// Whether the view is exactly what `reset()` (`.fit`) or `showActualPixels()` gives.
    func isAtStart(of basis: Basis) -> Bool {
        self.basis == basis && scale == 1 && offset == .zero
    }

    private func restart(from basis: Basis) {
        self.basis = basis
        scale = 1
        offset = .zero
    }

    /// Points per image pixel before `scale` is applied. `fitScale` is the points per pixel that
    /// fit the image in its pane; `displayScale` is the screen's pixels per point (2 on Retina).
    func baseScale(fitScale: CGFloat, displayScale: CGFloat) -> CGFloat {
        switch basis {
        case .fit: return fitScale
        case .actualPixels: return displayScale > 0 ? 1 / displayScale : 1
        }
    }
}

/// When to draw image pixels as crisp squares instead of smoothing between them.
enum PixelSharpness {
    /// Screen pixels per image pixel from which each image pixel is drawn as a solid square. Below
    /// it, some squares would come out twice as wide as others, so smoothing looks better.
    static let threshold: CGFloat = 2

    /// `pointsPerPixel` is the final on-screen size of one image pixel, zoom included.
    static func isSharp(pointsPerPixel: CGFloat, displayScale: CGFloat) -> Bool {
        pointsPerPixel * displayScale >= threshold
    }
}

/// What shows behind images, through transparent areas and around the edges.
enum CanvasBackground: String, CaseIterable, Identifiable {
    case checkerboard, black, white, gray

    static let storageKey = "imageCanvasBackground"

    var id: Self { self }

    var title: String {
        switch self {
        case .checkerboard: return "Checkerboard"
        case .black: return "Black"
        case .white: return "White"
        case .gray: return "Gray"
        }
    }

    /// The sRGB gray level of a solid background; `nil` for the checkerboard.
    var grayLevel: Double? {
        switch self {
        case .checkerboard: return nil
        case .black: return 0
        case .white: return 1
        case .gray: return 0.5
        }
    }
}
