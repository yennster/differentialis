import SwiftUI
import Synchronization

enum ImageMode: Int, CaseIterable, Hashable {
    case twoUp = 1, oneUp, split, difference

    var title: String {
        switch self {
        case .twoUp: return "Two-Up"
        case .oneUp: return "One-Up"
        case .split: return "Split"
        case .difference: return "Difference"
        }
    }
    var symbol: String {
        switch self {
        case .twoUp: return "rectangle.split.2x1"
        case .oneUp: return "rectangle"
        case .split: return "rectangle.lefthalf.inset.filled"
        case .difference: return "circle.lefthalf.filled"
        }
    }
}

/// One finished Difference render: the image, its changed-pixel count, and the tolerance both
/// were computed with (so a render for an older slider position can be told apart).
struct RenderedDifference {
    let image: NSImage
    let stats: PixelDifferenceStats
    let tolerance: Double
    /// How many canvas pixels one pixel of `image` covers each way.
    var reduction = 1
}

/// Where Difference mode's rendering stands for the loaded pair.
enum DiffRenderState {
    /// Nothing rendered yet (or the loaded pair changed); rendering starts when Difference is shown.
    case idle
    case ready(RenderedDifference)
    /// The renderer couldn't produce an image, so Difference shows an error instead of a spinner.
    case failed
    /// Comparing the pair would take more memory than `ImageDiffRenderer.maximumBytes`.
    /// `revision` is the loaded pair the numbers are for.
    case tooLarge(MemoryNeed, revision: UUID)

    /// The outcome of one render: `nil` from the renderer is a failure, never a pending state.
    init(rendered: RenderedDifference?) {
        self = rendered.map(DiffRenderState.ready) ?? .failed
    }

    var rendered: RenderedDifference? { if case .ready(let r) = self { return r } else { return nil } }

    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

struct ImageComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(\.fileModeStatus) private var fileModeStatus

    @State private var loadedA: LoadedImage?
    @State private var loadedB: LoadedImage?
    @State private var diffState = DiffRenderState.idle
    @AppStorage("imageDiffMode") private var mode = ImageMode.twoUp
    @AppStorage(CanvasBackground.storageKey) private var canvasBackground = CanvasBackground.checkerboard
    @State private var horizontal = true
    @State private var showB = false
    @State private var blinking = false
    @State private var swapped = false
    @State private var splitFraction: CGFloat = 0.5
    @State private var twoUpFraction: CGFloat = 0.5
    @State private var twoUpDragBase: CGFloat?
    @State private var zoom = ZoomPanState()
    @AppStorage("imagePixelInspector") private var inspectsPixels = false
    @State private var inspector = PixelInspector()
    @State private var loadError: String?
    @State private var loadToken: UUID?
    @State private var imageRevision: UUID?
    /// Cancels the decoding of a load that a newer one replaces.
    @State private var decoding: RenderCancellation?
    /// The loaded pair the user chose to compare despite its size. Any reload ends the permission, since
    /// the files may have changed.
    @State private var allowedRevision: UUID?
    /// The sources the shown images came from: reloading the same ones (a changeset refresh) keeps
    /// zoom and pan, as a change on disk does.
    @State private var loadedSources: [ComparisonSource]?
    /// Difference mode's tolerance in percent (0–25): overlap pixels whose largest channel change
    /// is within it render dark and aren't counted. Per comparison, starting exact, so a leftover
    /// setting never hides changes in the next pair.
    @State private var tolerancePercent: Double = 0

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: displayedA, b: displayedB) { toolbar }
            Divider().opacity(0.4)
            canvas
                .environment(\.pixelInspector, inspectsPixels ? inspector : nil)
                .overlay {
                    if inspectsPixels, aImage != nil || bImage != nil {
                        PixelInspectorOverlay(inspector: inspector, showsA: aImage != nil, showsB: bImage != nil,
                                              swapped: swapped)
                    }
                }
            infoBar
        }
        .focusedSceneValue(\.diffCommands, DiffCommandActions(
            setImageMode: { mode = ImageMode(rawValue: $0) ?? mode },
            swapAB: { swapped.toggle() },
            refresh: {
                // Inside an open changeset, its refresh also reloads this file (see taskKey).
                if let changesetRefresh { changesetRefresh() } else { fileModeStatus?.refresh(); Task { await load() } }
            },
            // The same steps as the zoom buttons below; ⌘+ / ⌘− never touch the code font here.
            zoomIn: { zoom.zoom(by: 1.25) },
            zoomOut: { zoom.zoom(by: 0.8) },
            resetZoom: { zoom.reset() }))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard mode == .oneUp else { return .ignored }
            showB.toggle()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard mode == .oneUp else { return .ignored }
            showB = false
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard mode == .oneUp else { return .ignored }
            showB = true
            return .handled
        }
        // Runs only while One-Up is blinking; changing either cancels the loop, so nothing ticks
        // on the main thread in the other modes or while paused.
        .task(id: blinking && mode == .oneUp) {
            guard blinking, mode == .oneUp else { return }
            while true {
                do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                showB.toggle()
            }
        }
        .task(id: taskKey) { await load() }
        .onSourceFilesChange([a, b]) {
            if let changesetRefresh, changesetRefresh.coversDiskChanges {
                changesetRefresh()
            } else {
                fileModeStatus?.refresh()
                await load(inPlace: true)
            }
        }
        .onChange(of: swapped, initial: true) { _, swapped in fileModeStatus?.swapped = swapped }
        .onDisappear { fileModeStatus?.swapped = false }
        .task(id: InspectionKey(isOn: inspectsPixels, revision: imageRevision)) { await readPixelsIfNeeded() }
        .task(id: differenceTaskKey) { await renderDifferenceIfNeeded() }
        .onChange(of: mode) { _, newMode in
            if newMode != .oneUp { blinking = false }
        }
    }

    /// What a load depends on: the sources themselves, not their labels, which omit the repository.
    private struct LoadKey: Hashable {
        let a: ComparisonSource
        let b: ComparisonSource
        let revision: Int
    }

    private struct InspectionKey: Hashable {
        let isOn: Bool
        let revision: UUID?
    }

    private var taskKey: LoadKey { LoadKey(a: a, b: b, revision: changesetRevision) }
    private var differenceTaskKey: String {
        "\(mode.rawValue)|\(imageRevision?.uuidString ?? "loading")|\(tolerancePercent)|\(allowsAnySize)"
    }
    private var allowsAnySize: Bool { imageRevision != nil && allowedRevision == imageRevision }
    private var tolerance: Double { tolerancePercent / 100 }
    private var displayedA: ComparisonSource { swapped ? b : a }
    private var displayedB: ComparisonSource { swapped ? a : b }
    private var aImage: ShownImage? { (swapped ? loadedB : loadedA)?.shown }
    private var bImage: ShownImage? { (swapped ? loadedA : loadedB)?.shown }

    // MARK: - Canvas

    @ViewBuilder
    private var canvas: some View {
        let drawableA = aImage.flatMap { $0.isTooLarge ? nil : $0 }, drawableB = bImage.flatMap { $0.isTooLarge ? nil : $0 }
        if let aImage, let bImage, mode == .difference || (drawableA != nil && drawableB != nil) {
            Group {
                switch mode {
                case .twoUp: twoUp(aImage, bImage)
                case .oneUp: oneUp(aImage, bImage)
                case .split: SplitImageView(a: aImage, b: bImage, fraction: $splitFraction, zoom: zoom)
                case .difference: difference
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let single = drawableA ?? drawableB {
            // Only one side has an image to draw — an added file (no A) or a deleted file (no B).
            // Show the side we have rather than spinning forever waiting for both.
            singleSided(single, presentIsA: drawableA != nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if aImage != nil || bImage != nil {
            ContentUnavailableView("Images too large to show", systemImage: "photo.badge.exclamationmark")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError {
            ContentUnavailableView("Couldn’t load images", systemImage: "photo.badge.exclamationmark",
                                   description: Text(loadError))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// One side has no image (an added or deleted file, or an undecodable side): give the
    /// existing image the full canvas, with a status chip describing the absent side,
    /// instead of spending half the view on a placeholder pane.
    private func singleSided(_ image: ShownImage, presentIsA: Bool) -> some View {
        let absentSource = presentIsA ? displayedB : displayedA
        let absentIsEmpty = { if case .empty = absentSource { return true } else { return false } }()
        let label = absentIsEmpty
            ? (presentIsA ? "Removed — this file doesn’t exist on side B"
                          : "Added — this file doesn’t exist on side A")
            : "Side \(presentIsA ? "B" : "A") couldn’t be decoded as an image, or is too large"
        let color = absentIsEmpty ? (presentIsA ? Theme.removed : Theme.added) : Theme.conflict
        return ZStack(alignment: .top) {
            ZoomableImageView(image: image, zoom: zoom)
            StatChip(text: label, color: color,
                     systemImage: presentIsA ? "minus.circle.fill" : "plus.circle.fill")
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 10)
        }
    }

    private func twoUp(_ a: ShownImage, _ b: ShownImage) -> some View {
        GeometryReader { geo in
            let total = max(horizontal ? geo.size.width : geo.size.height, 1)
            let firstLength = max(0, total * twoUpFraction - 4.5)
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ZoomableImageView(image: a, alignedWith: b, zoom: zoom)
                    .frame(width: horizontal ? firstLength : nil,
                           height: horizontal ? nil : firstLength)
                twoUpDivider(total: total)
                ZoomableImageView(image: b, alignedWith: a, zoom: zoom)
            }
        }
    }

    /// The draggable boundary between the Two-Up panes; double-click recenters.
    private func twoUpDivider(total: CGFloat) -> some View {
        Rectangle().fill(.primary.opacity(0.12))
            .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
            .padding(horizontal ? .horizontal : .vertical, 4)
            .contentShape(Rectangle())
            .pointerStyle(horizontal ? .columnResize : .rowResize)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if twoUpDragBase == nil { twoUpDragBase = twoUpFraction }
                        let base = twoUpDragBase ?? twoUpFraction
                        let delta = (horizontal ? value.translation.width : value.translation.height) / total
                        twoUpFraction = min(0.85, max(0.15, base + delta))
                    }
                    .onEnded { _ in twoUpDragBase = nil }
            )
            .onTapGesture(count: 2) { withAnimation(.snappy) { twoUpFraction = 0.5 } }
            .help("Drag to resize the panes · double-click to recenter")
    }

    private func oneUp(_ a: ShownImage, _ b: ShownImage) -> some View {
        ZStack(alignment: .top) {
            // Both sides share one top-left-aligned canvas, so blinking only changes the pixels
            // that differ instead of rescaling and re-centering when the sizes differ.
            AlignedImageView(image: showB ? b : a,
                             layout: AlignedCanvasLayout([a.pixelSize, b.pixelSize]),
                             zoom: zoom)
            HStack(spacing: 6) {
                sideBadge("A", active: !showB, color: Theme.removed)
                sideBadge("B", active: showB, color: Theme.modified)
            }
            .padding(.top, 10)
        }
    }

    @ViewBuilder
    private var difference: some View {
        switch diffState {
        case .ready(let rendered):
            // On the pair's canvas, which the render fills, so 1:1 starts where the other modes do.
            let layout = AlignedCanvasLayout([aImage, bImage].compactMap { $0?.pixelSize })
            AlignedImageView(image: ShownImage(rendered.image, reduction: rendered.reduction), layout: layout, zoom: zoom)
        case .failed:
            ContentUnavailableView("Couldn’t compute the difference",
                                   systemImage: "photo.badge.exclamationmark",
                                   description: Text("These images couldn’t be compared pixel by pixel. The other views don’t depend on this."))
        case .tooLarge(let need, let revision):
            TooLargeView(need: need) {
                guard revision == imageRevision else { return }
                diffState = .idle
                allowedRevision = revision
            }
        case .idle:
            ProgressView("Computing difference…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sideBadge(_ text: String, active: Bool, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(active ? Theme.badgeForeground : Color.secondary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(active ? color : Theme.wellStrong, in: Capsule())
            // Keeps the inactive badge readable on any canvas background.
            .background(.regularMaterial, in: Capsule())
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbar: some View {
        GlassSegmentedControl(
            selection: $mode,
            options: ImageMode.allCases.map { .init(value: $0, title: $0.title, systemImage: $0.symbol) },
            compact: true)
        .fixedSize()

        if mode == .twoUp {
            Button { horizontal.toggle() } label: {
                // The layout it switches to: the current one's symbol is the Two-Up segment's too.
                Image(systemName: horizontal ? "rectangle.split.1x2" : "rectangle.split.2x1")
            }
            .buttonStyle(.borderless)
            .help(horizontal ? "Stack A above B" : "Place A and B side by side")
            .accessibilityLabel(horizontal ? "Stack A above B" : "Place A and B side by side")
        }
        if mode == .oneUp {
            GlassSegmentedControl(
                selection: $showB,
                options: [.init(value: false, title: "A"), .init(value: true, title: "B")],
                compact: true)
            .fixedSize()
            .help("Show A or B  ·  Space toggles, ← / → pick a side")
            Button { blinking.toggle() } label: {
                Image(systemName: blinking ? "pause.fill" : "play.fill")
                    .foregroundStyle(blinking ? Theme.brand : .secondary)
            }
            .buttonStyle(.borderless)
            .help("Auto-switch A/B (blink)")
        }

        if mode == .difference {
            toleranceControl
        }

        Button { inspectsPixels.toggle() } label: {
            Image(systemName: "eyedropper")
                .foregroundStyle(inspectsPixels ? Theme.brand : .primary)
        }
        .buttonStyle(.borderless)
        .help(inspectsPixels ? "Hide the pixel inspector" : "Inspect pixels")
        .accessibilityLabel("Pixel inspector")
        .accessibilityAddTraits(inspectsPixels ? .isSelected : [])

        FilePropertiesButton(a: displayedA, b: displayedB)
    }

    /// Difference mode's tolerance slider: changes up to this share of full scale are ignored, so
    /// compression noise (a JPEG re-encode) can be told apart from real edits.
    private var toleranceControl: some View {
        HStack(spacing: 6) {
            Text("Tolerance")
                .foregroundStyle(.secondary)
            Slider(value: $tolerancePercent,
                   in: (PixelDifference.toleranceRange.lowerBound * 100)...(PixelDifference.toleranceRange.upperBound * 100),
                   step: 0.5)
                .frame(width: 110)
                .accessibilityLabel("Difference tolerance")
                .accessibilityValue("\(Self.percentLabel(tolerancePercent)) percent")
            Text("\(Self.percentLabel(tolerancePercent))%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 38, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .font(.system(size: 11, weight: .medium))
        .controlSize(.small)
        .fixedSize()
        .help("Ignore per-channel changes up to this much (0–25%). Pixels within the tolerance render dark and aren’t counted.")
    }

    /// "2.5" or "3": half-percent steps without a trailing ".0".
    private static func percentLabel(_ percent: Double) -> String {
        percent.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// The changed-pixel summary for Difference mode, once a render for the loaded pair exists.
    /// While a new tolerance renders, the previous count stays, dimmed.
    @ViewBuilder
    private var differenceSummary: some View {
        if mode == .difference, let rendered = diffState.rendered, let aImage, let bImage {
            let stats = rendered.stats
            let sizesDiffer = aImage.pixelSize != bImage.pixelSize
            let current = rendered.tolerance == tolerance
            Label(stats.summary(sizesDiffer: sizesDiffer),
                  systemImage: stats.changedPixels == 0 ? "checkmark.circle" : "plusminus.circle")
                .monospacedDigit()
                .foregroundStyle(stats.changedPixels == 0 ? Theme.added : Theme.conflict)
                .opacity(current ? 1 : 0.5)
                .accessibilityValue(current ? "" : "Updating for the new tolerance")
                .help(stats.summary(sizesDiffer: sizesDiffer) + "\n" + (sizesDiffer
                      ? "Counted over the region both images cover; the hatched strip isn’t compared."
                      : "Pixels whose largest channel change is above the tolerance."))
        }
    }

    /// One row, or two when the pane is too narrow for the details and the zoom controls side by side.
    private var infoBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                imageDetails
                Spacer(minLength: 0)
                zoomControls
            }
            VStack(spacing: 5) {
                HStack(spacing: 14) { imageDetails }
                    .frame(maxWidth: .infinity, alignment: .leading)
                zoomControls
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var imageDetails: some View {
        if let aImage { Label("A · \(aImage.pixelSize.pixelDescription)", systemImage: "a.square").foregroundStyle(Theme.removed).help("A · \(aImage.pixelSize.pixelDescription)") }
        if let bImage { Label("B · \(bImage.pixelSize.pixelDescription)", systemImage: "b.square").foregroundStyle(Theme.modified).help("B · \(bImage.pixelSize.pixelDescription)") }
        if let aImage, let bImage, aImage.pixelSize != bImage.pixelSize {
            Text("Sizes differ")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.conflict)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Theme.conflict.opacity(0.15), in: Capsule())
                .help("A and B have different pixel dimensions. Split, One-Up, and Difference pin both to the top-left at the same scale and hatch the area only one side covers.")
        }
        differenceSummary
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            canvasBackgroundMenu

            Button { zoom.zoom(by: 0.8) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .disabled(zoom.scale <= ZoomPanState.minimumScale)
            .help("Zoom out (⌘−)")
            .accessibilityLabel("Zoom out")

            Text("\(Int(zoom.scale * 100))%")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 42)
                .accessibilityLabel("Zoom \(Int(zoom.scale * 100)) percent of \(zoom.basis == .fit ? "fit" : "actual pixels")")
                .help(zoom.basis == .fit ? "Zoom, relative to Fit" : "Zoom, relative to actual pixels (1:1)")

            Button { zoom.zoom(by: 1.25) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .disabled(zoom.scale >= ZoomPanState.maximumScale)
            .help("Zoom in (⌘+)")
            .accessibilityLabel("Zoom in")

            Button("Fit") { zoom.reset() }
                .disabled(zoom.isAtStart(of: .fit))
                .help("Fit images in the available space (⌘0)")

            Button("1:1") { zoom.showActualPixels() }
                .disabled(zoom.isAtStart(of: .actualPixels))
                .help("Actual pixels: one image pixel per screen pixel")
                .accessibilityLabel("Actual pixels")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
    }

    /// The color behind images, for judging transparent, light, or dark artwork.
    private var canvasBackgroundMenu: some View {
        Menu {
            Picker("Canvas Background", selection: $canvasBackground) {
                ForEach(CanvasBackground.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "checkerboard.rectangle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Canvas background: \(canvasBackground.title)")
        .accessibilityLabel("Canvas background")
        .accessibilityValue(canvasBackground.title)
    }

    // MARK: - Loading

    /// `inPlace` (a file changed on disk) keeps the current pair, zoom, and pan on screen until the
    /// new images are decoded; otherwise stale content is cleared so the spinner shows instead.
    private func load(inPlace: Bool = false) async {
        let token = UUID()
        loadToken = token
        decoding?.cancel()
        decoding = nil
        let keepShowing = (inPlace || loadedSources == [a, b]) && loadError == nil
            && (loadedA != nil || loadedB != nil)
        if !keepShowing {
            imageRevision = nil
            loadedA = nil
            loadedB = nil
            diffState = .idle
            loadError = nil
            zoom.reset()
            inspector.pixel = nil
        }
        let a = a, b = b
        let key = taskKey
        // Read the bytes (possibly a git blob) and decode them off the main actor. An oriented photo is
        // decoded upright here and a huge image made smaller; anything else stays a lazily decoded NSImage.
        let data = await offMain { (try? a.loadData(), try? b.loadData()) }
        guard !Task.isCancelled, token == loadToken else { return }
        let stop = RenderCancellation()
        decoding = stop
        let images = await withTaskCancellationHandler {
            await LargeWork.decoding.run {
                let first = stop.isCancelled ? nil : data.0.flatMap { ImageDecoder.image(from: $0) }
                let second = stop.isCancelled ? nil : data.1.flatMap { ImageDecoder.image(from: $0) }
                return Unchecked((first, second))
            }
        } onCancel: {
            stop.cancel()
        }.value
        guard !Task.isCancelled, token == loadToken, key == taskKey else { return }
        let decoded = Unchecked(images), halvings = ImageReducer.halvings(images.0, images.1)
        let show: @Sendable () -> Unchecked<(LoadedImage?, LoadedImage?)> = {
            let first = LoadedImage(decoded.value.0, data: data.0, halvings: halvings.a, shouldStop: { stop.isCancelled })
            let second = LoadedImage(decoded.value.1, data: data.1, halvings: halvings.b, shouldStop: { stop.isCancelled })
            return Unchecked((first?.matching(second, data: data.0) { stop.isCancelled },
                              second?.matching(first, data: data.1) { stop.isCancelled }))
        }
        let pair: (LoadedImage?, LoadedImage?)
        if halvings.a > 0 || halvings.b > 0 {
            // Copying a huge image can take a minute, so images that need no copy don't wait for it.
            pair = await withTaskCancellationHandler {
                await LargeWork.copying.run(show)
            } onCancel: {
                stop.cancel()
            }.value
        } else {
            pair = show().value
        }
        guard !Task.isCancelled, token == loadToken, key == taskKey else { return }
        loadedA = pair.0
        loadedB = pair.1
        loadedSources = [a, b]
        diffState = .idle
        loadError = nil
        if loadedA == nil && loadedB == nil {
            imageRevision = nil
            loadError = "Neither side could be decoded as an image, or both are too large."
            return
        }
        // Publishing a new revision starts difference rendering only when Difference mode is active.
        imageRevision = UUID()
    }

    /// Decodes the pair for the inspector while it is open, and lets go of it otherwise.
    private func readPixelsIfNeeded() async {
        inspector.reading = .loading
        guard inspectsPixels, imageRevision != nil else { return }
        inspector.start(on: AlignedCanvasLayout([loadedA, loadedB].compactMap { $0?.shown.pixelSize }))
        let pair = Unchecked((loadedA?.original, loadedB?.original))
        // As in `renderDifferenceIfNeeded`: a pair that is no longer shown stops being decoded.
        let stop = RenderCancellation()
        let reading = await withTaskCancellationHandler {
            await LargeWork.decoding.run { () -> PixelInspector.Reading in
                do throws(PixelSampler.Failure) {
                    return .ready(try PixelSampler(a: pair.value.0, b: pair.value.1, shouldStop: { stop.isCancelled }))
                } catch {
                    return .unavailable(error)
                }
            }
        } onCancel: {
            stop.cancel()
        }
        guard !Task.isCancelled else { return }
        inspector.reading = reading
    }

    private func renderDifferenceIfNeeded() async {
        guard mode == .difference,
              let revision = imageRevision,
              let ai = loadedA?.original,
              let bi = loadedB?.original else { return }
        let tolerance = tolerance
        switch diffState {
        case .failed, .tooLarge:
            return
        case .ready(let rendered):
            guard rendered.tolerance != tolerance else { return }
            // A slider drag changes the tolerance many times a second; this task is cancelled by
            // each change, so only the position it rests on renders. The old render stays on screen.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        case .idle:
            // A render at the default tolerance starts at once; otherwise (the slider moved during
            // the first render, or a refresh at a nonzero tolerance) it waits like above.
            if tolerance > 0 {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        // A reload during the sleep above belongs to the next task.
        guard !Task.isCancelled, revision == imageRevision else { return }
        let need = ImageDiffRenderer.memoryNeed(ai, bi)
        let allowsAnySize = allowsAnySize && need.canBeAllowed
        guard allowsAnySize || !ImageDiffRenderer.isTooLarge(ai, bi) else {
            diffState = .tooLarge(need, revision: revision)
            return
        }
        if ImageDiffRenderer.isTooLarge(ai, bi, besides: diffState.rendered?.image) { diffState = .idle }
        let key = taskKey
        let pair = Unchecked((ai, bi))
        // `offMain` work is detached, so cancelling this task alone wouldn't stop it: pass the
        // cancellation in, so renders for superseded tolerances stop instead of piling up on the
        // same images.
        let stop = RenderCancellation()
        let result = await withTaskCancellationHandler {
            await LargeWork.rendering.run {
                Unchecked(ImageDiffRenderer.differenceWithStats(pair.value.0, pair.value.1, tolerance: tolerance,
                                                                allowsAnySize: allowsAnySize, shouldStop: { stop.isCancelled }))
            }.value
        } onCancel: {
            stop.cancel()
        }
        guard !Task.isCancelled,
              mode == .difference,
              revision == imageRevision,
              tolerance == self.tolerance,
              key == taskKey else { return }
        diffState = DiffRenderState(rendered: result.map {
            RenderedDifference(image: $0.image, stats: $0.stats, tolerance: tolerance, reduction: $0.reduction)
        })
    }
}

/// A flag a cancelled render task sets so its detached pixel work can stop early.
final class RenderCancellation: Sendable {
    private let flag = Atomic<Bool>(false)
    var isCancelled: Bool { flag.load(ordering: .relaxed) }
    func cancel() { flag.store(true, ordering: .relaxed) }
}

/// Split-reveal comparison with a draggable divider.
struct SplitImageView: View {
    let a: ShownImage
    let b: ShownImage
    @Binding var fraction: CGFloat
    let zoom: ZoomPanState

    @State private var dividerDragBase: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let splitX = geo.size.width * fraction
            let layout = AlignedCanvasLayout([a.pixelSize, b.pixelSize])
            ZStack(alignment: .topLeading) {
                // A shows left of the divider and B right of it, each cut off there, so transparent
                // areas show the canvas background rather than the other image.
                // Both share one top-left-aligned canvas and fit factor, so a pixel that is the
                // same in A and B doesn't move as the divider crosses it, even when sizes differ.
                imageLayer(b, size: geo.size)
                    .mask(alignment: .trailing) {
                        Rectangle().frame(width: max(0, geo.size.width - splitX))
                    }
                imageLayer(a, size: geo.size)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: splitX)
                    }

                // A transparent interaction plane keeps pan/zoom out of the divider's hit area.
                Color.clear
                    .contentShape(Rectangle())
                    .zoomPanGestures(zoom)
                    .inspectsPixels(in: geo, extent: layout.canvas) {
                        ImagePlacement(layout: layout, viewSize: geo.size, zoom: zoom, displayScale: $0)
                    }

                ZStack {
                    Rectangle().fill(Theme.brand).frame(width: 2).frame(maxHeight: .infinity)
                    Circle().fill(Theme.brand)
                        .frame(width: 28, height: 28)
                        .overlay(Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.badgeForeground))
                        .shadow(radius: 4)
                }
                .frame(width: 32, height: geo.size.height)
                .contentShape(Rectangle())
                .position(x: splitX, y: geo.size.height / 2)
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if dividerDragBase == nil { dividerDragBase = fraction }
                            let base = dividerDragBase ?? fraction
                            setFraction(base + value.translation.width / max(geo.size.width, 1))
                        }
                        .onEnded { _ in dividerDragBase = nil }
                )
                .focusable()
                .onKeyPress(.leftArrow) {
                    adjustFraction(by: -0.02)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    adjustFraction(by: 0.02)
                    return .handled
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Image split position")
                .accessibilityValue("A \(Int(fraction * 100)) percent, B \(Int((1 - fraction) * 100)) percent")
                .accessibilityHint("Drag, or use the Left and Right Arrow keys to adjust")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: adjustFraction(by: 0.05)
                    case .decrement: adjustFraction(by: -0.05)
                    @unknown default: break
                    }
                }
                .help("Adjust split  ·  Drag or use ← / →")

                HStack {
                    Text("A").padding(6).background(Theme.removed, in: Capsule()).foregroundStyle(Theme.badgeForeground)
                    Spacer()
                    Text("B").padding(6).background(Theme.modified, in: Capsule()).foregroundStyle(Theme.badgeForeground)
                }
                .font(.system(size: 10, weight: .bold))
                .padding(10)
            }
            .background(CanvasBackgroundView())
            .clipped()
        }
    }

    private func imageLayer(_ image: ShownImage, size: CGSize) -> some View {
        AlignedImageLayer(image: image, layout: AlignedCanvasLayout([a.pixelSize, b.pixelSize]),
                          zoom: zoom, viewSize: size)
    }

    private func adjustFraction(by amount: CGFloat) {
        setFraction(fraction + amount)
    }

    private func setFraction(_ value: CGFloat) {
        fraction = min(1, max(0, value))
    }
}
