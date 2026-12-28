import SwiftUI

/// A formula or diagram as the drawing process returned it.
struct MarkdownDrawn: @unchecked Sendable {
    let image: CGImage
    /// In points.
    let size: CGSize
    /// How far down the line of text goes, in points.
    let baseline: Double

    /// Nil unless the pixels are what they say they are: the process that sent them may have been taken over.
    init?(pixels: Data?, width: Int, height: Int, baseline: Double) {
        guard let pixels, DrawingLimits.allows(width: width, height: height), pixels.count == width * height * 4,
              baseline.isFinite, let provider = CGDataProvider(data: pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        self.image = image
        size = CGSize(width: Double(width) / DrawingLimits.scale, height: Double(height) / DrawingLimits.scale)
        self.baseline = min(max(0, baseline), size.height)
    }
}

/// Asks the drawing process for formulas and diagrams, one at a time, so that one it can't survive takes no
/// other with it.
actor MarkdownDrawings {
    static let shared = MarkdownDrawings()

    struct Request: Hashable, Sendable {
        var drawing: MarkdownDrawing
        var isDark: Bool
        var fontSize: Double
    }

    private final class Entry {
        let drawn: MarkdownDrawn?
        init(_ drawn: MarkdownDrawn?) { self.drawn = drawn }
    }

    private final class Key: NSObject {
        let request: Request
        init(_ request: Request) { self.request = request }
        override var hash: Int { request.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.request == request }
    }

    private let cache = {
        let cache = NSCache<Key, Entry>()
        cache.totalCostLimit = 200 << 20
        cache.countLimit = 5_000
        return cache
    }()
    private var connection: NSXPCConnection?
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// When the process last broke off, to leave it alone for a while if it keeps doing so.
    private var breaks: [ContinuousClock.Instant] = []
    private static let maximumBreaks = 10

    /// Nil when it can't be drawn.
    func draw(_ request: Request) async -> MarkdownDrawn? {
        let key = Key(request)
        if let known = cache.object(forKey: key) { return known.drawn }
        if isBusy { await withCheckedContinuation { waiting.append($0) } } else { isBusy = true }
        defer { if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() } }
        if let known = cache.object(forKey: key) { return known.drawn }
        breaks.removeAll { ContinuousClock.now - $0 > .seconds(60) }
        guard !Task.isCancelled, breaks.count < Self.maximumBreaks else { return nil }
        let drawn: MarkdownDrawn?
        switch await ask(request) {
        case .picture(let picture): drawn = picture
        case .broke:
            breaks.append(.now)
            connection?.invalidate()
            connection = nil
            drawn = nil
        }
        // Also what broke it, so that scrolling back doesn't break it again.
        cache.setObject(Entry(drawn), forKey: key, cost: drawn.map { $0.image.bytesPerRow * $0.image.height } ?? 100)
        return drawn
    }

    private enum Answer: Sendable { case picture(MarkdownDrawn?), broke }

    private func ask(_ request: Request) async -> Answer {
        let connection = connection ?? Self.connect()
        self.connection = connection
        return await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            let service = connection.remoteObjectProxyWithErrorHandler { _ in answer.give(.broke) } as? any DrawingService
            guard let service else { return answer.give(.broke) }
            DispatchQueue.global().asyncAfter(deadline: .now() + DrawingLimits.patience) { answer.give(.broke) }
            service.draw(request.drawing.kind.rawValue, source: request.drawing.source, isInline: request.drawing.isInline,
                         isDark: request.isDark, fontSize: request.fontSize) { pixels, width, height, baseline in
                answer.give(.picture(MarkdownDrawn(pixels: pixels, width: width, height: height, baseline: baseline)))
            }
        }
    }

    private static func connect() -> NSXPCConnection {
        let connection = NSXPCConnection(serviceName: DrawingLimits.serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: DrawingService.self)
        connection.resume()
        return connection
    }

    /// Resumes with the first answer: a reply, an error, or running out of patience.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer, Never>?
        init(_ continuation: CheckedContinuation<Answer, Never>) { self.continuation = continuation }

        func give(_ answer: Answer) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: answer)
        }
    }
}

/// A formula or diagram on its own, at its own size or as large as fits. Its source shows until it is drawn,
/// and stays if it can't be.
struct MarkdownDrawingView<Source: View>: View {
    let drawing: MarkdownDrawing
    let fontSize: Double
    /// Set for one that changed.
    var border: Color?
    @ViewBuilder let source: Source
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawn: MarkdownDrawn?
    @State private var isPending = true

    private static var maximumHeight: Double { 700 }

    private var request: MarkdownDrawings.Request {
        .init(drawing: drawing, isDark: colorScheme == .dark, fontSize: drawing.kind == .math ? fontSize : 0)
    }

    var body: some View {
        Group {
            if let drawn {
                let shape = RoundedRectangle(cornerRadius: 6)
                Image(decorative: drawn.image, scale: DrawingLimits.scale)
                    .resizable().interpolation(.high)
                    .aspectRatio(drawn.size, contentMode: .fit)
                    .frame(maxWidth: drawn.size.width, maxHeight: min(drawn.size.height, Self.maximumHeight))
                    .padding(border == nil ? 0 : 8)
                    .overlay { if let border { shape.strokeBorder(border, lineWidth: 2) } }
                    .frame(maxWidth: .infinity, alignment: drawing.kind == .math ? .center : .leading)
                    .padding(.vertical, 4)
                    .accessibilityElement()
                    .accessibilityLabel(drawing.source)
                    .accessibilityAddTraits(.isImage)
            } else {
                source.opacity(isPending ? 0.35 : 1)
            }
        }
        .task(id: request) {
            let result = await MarkdownDrawings.shared.draw(request)
            guard !Task.isCancelled else { return }
            drawn = result
            isPending = false
        }
    }
}
