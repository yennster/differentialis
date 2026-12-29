import SwiftUI

/// What the pixel inspector is looking at. The panes set it as the pointer moves over them; only the
/// panel and the marks read it, so following the pointer doesn't redraw the images.
@MainActor @Observable
final class PixelInspector {
    enum Reading: Sendable {
        case loading
        case ready(PixelSampler)
        case unavailable(PixelSampler.Failure)

        var problem: String? {
            switch self {
            case .unavailable(.tooLarge): "Images too large to read colors"
            case .unavailable(.unreadable): "Colors can’t be read"
            case .loading, .ready: nil
            }
        }
    }

    var reading = Reading.loading
    /// The pixel last pointed at. It stays when the pointer leaves, so its values can be read.
    var pixel: PixelPoint?
    /// The pointer in window coordinates, while it is over the canvas.
    var pointer: CGPoint?

    /// Starts in the middle of the part both images cover, unless a pixel was already pointed at.
    func start(on layout: AlignedCanvasLayout) {
        if let pixel, pixel.isInside(layout.canvas) { return }
        pixel = PixelPoint(x: Int(layout.overlap.width / 2), y: Int(layout.overlap.height / 2))
    }
}

extension EnvironmentValues {
    /// Set while the inspector is open.
    @Entry var pixelInspector: PixelInspector? = nil
}

extension View {
    /// Lets the inspector follow the pointer over this pane, and marks the inspected pixel in it.
    /// `extent` is the size, in pixels, of what the pane shows; `placement` gets the display scale.
    func inspectsPixels(in pane: GeometryProxy, extent: CGSize,
                        placement: @escaping (CGFloat) -> ImagePlacement) -> some View {
        modifier(PixelInspectionModifier(pane: pane, extent: extent, placement: placement))
    }
}

private struct PixelInspectionModifier: ViewModifier {
    let pane: GeometryProxy
    let extent: CGSize
    let placement: (CGFloat) -> ImagePlacement
    @Environment(\.pixelInspector) private var inspector
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .onContinuousHover(coordinateSpace: .global) { phase in
                guard let inspector else { return }
                switch phase {
                case .active(let point):
                    inspector.pointer = point
                    if let pixel = placement(displayScale).pixel(at: local(point), within: extent) {
                        inspector.pixel = pixel
                    }
                case .ended:
                    inspector.pointer = nil
                }
            }
            // Zooming, and ⌘0 after a pan, move the image under a pointer that stays still.
            .onChange(of: placement(displayScale)) {
                guard let inspector, let pointer = inspector.pointer else { return }
                let point = local(pointer)
                guard CGRect(origin: .zero, size: pane.size).contains(point),
                      let pixel = placement(displayScale).pixel(at: point, within: extent) else { return }
                inspector.pixel = pixel
            }
            .onDisappear { inspector?.pointer = nil }
            .overlay {
                if let inspector {
                    PixelMark(inspector: inspector, extent: extent, placement: placement(displayScale), local: local)
                }
            }
    }

    private func local(_ point: CGPoint) -> CGPoint {
        let origin = pane.frame(in: .global).origin
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }
}

/// Marks the inspected pixel in a pane: its own outline once it is large enough to see, or else a
/// ring around it. Left out under the pointer, which already marks it.
private struct PixelMark: View {
    let inspector: PixelInspector
    let extent: CGSize
    let placement: ImagePlacement
    let local: (CGPoint) -> CGPoint
    private static let ringSize: CGFloat = 14

    var body: some View {
        let pixel = inspector.pixel
        if let pixel, pixel.isInside(extent) {
            let square = placement.rect(of: pixel)
            let isOutline = min(square.width, square.height) >= 8
            let frame = isOutline ? square : CGRect(x: square.midX - Self.ringSize / 2, y: square.midY - Self.ringSize / 2,
                                                    width: Self.ringSize, height: Self.ringSize)
            let isUnderPointer = inspector.pointer.map { square.insetBy(dx: -1, dy: -1).contains(local($0)) } ?? false
            if !isUnderPointer {
                let shape = RoundedRectangle(cornerRadius: isOutline ? 0 : Self.ringSize / 2)
                shape.stroke(.black.opacity(0.65), lineWidth: 3.5)
                    .overlay(shape.stroke(.white, lineWidth: 1.5))
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The panel in the corner of the canvas. It takes no clicks, and moves out of the pointer's way.
struct PixelInspectorOverlay: View {
    let inspector: PixelInspector
    /// Which sides, as displayed, have an image.
    let showsA: Bool
    let showsB: Bool
    let swapped: Bool
    @State private var panelSize = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            let corner = PixelInspectorCorner.clear(of: inspector.pointer, canvas: geo.frame(in: .global),
                                                    panel: panelSize)
            if let pixel = inspector.pixel {
                PixelInspectorPanel(pixel: pixel, reading: inspector.reading, showsA: showsA, showsB: showsB, swapped: swapped,
                                    isTall: geo.size.height >= 530)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { panelSize = $0 }
                    .padding(PixelInspectorCorner.margin)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: alignment(corner))
                    .animation(.snappy(duration: 0.2), value: corner)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func alignment(_ corner: PixelInspectorCorner) -> Alignment {
        switch corner {
        case .bottomLeft: .bottomLeading
        case .topLeft: .topLeading
        case .bottomRight: .bottomTrailing
        case .topRight: .topTrailing
        }
    }
}

private struct PixelInspectorPanel: View {
    let pixel: PixelPoint
    let reading: PixelInspector.Reading
    let showsA: Bool
    let showsB: Bool
    let swapped: Bool
    /// Whether the pane is twice as tall as the stacked layout, so that one of its corners is always clear.
    let isTall: Bool

    /// One side at the inspected pixel.
    private struct Side: Identifiable {
        let id: String
        let tint: Color
        let color: PixelColor?
        let neighborhood: PixelNeighborhood?
    }

    private static let loupeRadius = 7

    var body: some View {
        let sides = sides
        ViewThatFits {
            HStack(spacing: 12) {
                loupes(sides)
                values(sides)
            }
            .padding(12)
            if isTall {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) { loupes(sides) }
                    values(sides)
                }
                .padding(12)
            }
            values(sides)
                .padding(12)
            compactValues(sides)
                .padding(10)
        }
        .glassCard(cornerRadius: 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenValues(sides))
        .accessibilityAddTraits(.isStaticText)
    }

    private var sampler: PixelSampler? {
        if case .ready(let sampler) = reading { sampler } else { nil }
    }

    private var sides: [Side] {
        let colors = sampler?.colors(at: pixel)
        let around = sampler?.neighborhoods(of: pixel, radius: Self.loupeRadius)
        var sides: [Side] = []
        if showsA {
            sides.append(Side(id: "A", tint: Theme.removed, color: swapped ? colors?.b : colors?.a,
                              neighborhood: swapped ? around?.b : around?.a))
        }
        if showsB {
            sides.append(Side(id: "B", tint: Theme.modified, color: swapped ? colors?.a : colors?.b,
                              neighborhood: swapped ? around?.a : around?.b))
        }
        return sides
    }

    private func delta(_ sides: [Side]) -> PixelColorDelta? {
        guard sides.count == 2, let old = sides[0].color, let new = sides[1].color else { return nil }
        return PixelColorDelta(from: old, to: new)
    }

    private func loupes(_ sides: [Side]) -> some View {
        ForEach(sides) { PixelLoupe(neighborhood: $0.neighborhood, radius: Self.loupeRadius) }
    }

    private func values(_ sides: [Side]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 0, verticalSpacing: 7) {
            GridRow {
                position.frame(width: 126, alignment: .leading)
                ForEach(["R", "G", "B", "A"], id: \.self) { channel($0).foregroundStyle(.secondary) }
            }
            if let problem = reading.problem {
                unavailable(problem).gridCellColumns(5).gridCellAnchor(.leading)
            } else {
                ForEach(sides) { row($0) }
                if sides.count == 2 { deltaRow(delta(sides)) }
            }
            if let space = sampler?.colorSpaceName {
                Text(space)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 278, alignment: .leading)
                    .gridCellColumns(5)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
    }

    /// For panes too small for a column per channel.
    private func compactValues(_ sides: [Side]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            position
            if let problem = reading.problem {
                unavailable(problem)
            } else {
                ForEach(sides) { color($0) }
                if sides.count == 2 {
                    let change = delta(sides)
                    Text(verbatim: "Δ " + (change?.text ?? "–"))
                        .foregroundStyle(change?.isChanged == true ? Theme.conflict : .secondary)
                }
            }
            if let space = sampler?.colorSpaceName {
                Text(space).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
    }

    private var position: some View {
        Text(verbatim: "\(pixel.x), \(pixel.y)")
    }

    private func unavailable(_ problem: String) -> some View {
        Text(problem).font(.system(size: 11)).foregroundStyle(.secondary)
    }

    private func color(_ side: Side) -> some View {
        HStack(spacing: 8) {
            Text(side.id)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.badgeForeground)
                .frame(width: 16, height: 16)
                .background(side.tint, in: RoundedRectangle(cornerRadius: 4))
            swatch(side.color)
            Text(side.color?.hex ?? "–")
        }
    }

    private func row(_ side: Side) -> some View {
        GridRow {
            color(side).frame(width: 126, alignment: .leading)
            let bytes = side.color?.bytes
            channel(bytes.map { String($0.r) })
            channel(bytes.map { String($0.g) })
            channel(bytes.map { String($0.b) })
            channel(bytes.map { String($0.a) })
        }
    }

    private func deltaRow(_ delta: PixelColorDelta?) -> some View {
        GridRow {
            Text("Δ")
                .fontWeight(.bold)
                .foregroundStyle(delta?.isChanged == true ? Theme.conflict : .secondary)
                .frame(width: 16)
                .frame(width: 126, alignment: .leading)
            deltaChannel(delta?.r)
            deltaChannel(delta?.g)
            deltaChannel(delta?.b)
            deltaChannel(delta?.a)
        }
    }

    private func deltaChannel(_ value: PixelColorDelta.Channel?) -> some View {
        channel(value?.text).foregroundStyle(value?.isChanged == true ? Theme.conflict : .secondary)
    }

    private func channel(_ text: String?) -> some View {
        Text(text ?? "–").frame(width: 38, alignment: .trailing)
    }

    @ViewBuilder
    private func swatch(_ color: PixelColor?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        ZStack {
            if let color, let cg = color.cgColor(in: sampler?.colorSpace) {
                CanvasBackgroundView()
                Color(cgColor: cg)
            }
        }
        .frame(width: 14, height: 14)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.25)))
    }

    private func spokenValues(_ sides: [Side]) -> String {
        var parts = ["Pixel \(pixel.x), \(pixel.y)"]
        if let problem = reading.problem { return (parts + [problem]).joined(separator: "; ") }
        if case .loading = reading { return (parts + ["Reading colors"]).joined(separator: "; ") }
        parts += sides.map { "\($0.id) \($0.color?.hex ?? "no pixel")" }
        if let delta = delta(sides) {
            parts.append(delta.isChanged
                ? "Difference red \(delta.r.text), green \(delta.g.text), blue \(delta.b.text), alpha \(delta.a.text)"
                : "No difference")
        }
        if let space = sampler?.colorSpaceName { parts.append(space) }
        return parts.joined(separator: "; ")
    }
}

/// The pixels around the inspected one, enlarged to squares.
private struct PixelLoupe: View {
    let neighborhood: PixelNeighborhood?
    let radius: Int
    private static let pixelSize: CGFloat = 7

    var body: some View {
        let side = CGFloat(radius * 2 + 1) * Self.pixelSize
        let shape = RoundedRectangle(cornerRadius: 9)
        ZStack(alignment: .topLeading) {
            CanvasBackgroundView()
            if let neighborhood {
                Image(decorative: neighborhood.image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: neighborhood.frame.width * Self.pixelSize, height: neighborhood.frame.height * Self.pixelSize)
                    .offset(x: neighborhood.frame.minX * Self.pixelSize, y: neighborhood.frame.minY * Self.pixelSize)
            }
            Rectangle()
                .stroke(.black.opacity(0.65), lineWidth: 3.5)
                .overlay(Rectangle().stroke(.white, lineWidth: 1.5))
                .frame(width: Self.pixelSize, height: Self.pixelSize)
                .offset(x: CGFloat(radius) * Self.pixelSize, y: CGFloat(radius) * Self.pixelSize)
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.2)))
    }
}
