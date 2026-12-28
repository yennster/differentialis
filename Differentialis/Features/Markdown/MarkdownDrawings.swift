import SwiftUI

/// A formula or diagram as the drawing process returned it.
struct MarkdownDrawn: @unchecked Sendable {
    /// Nil off screen, where only the room it takes is kept.
    private(set) var image: CGImage?
    /// In points.
    let size: CGSize
    /// How far down the line of text goes, in points.
    let baseline: Double

    /// Nil unless the pixels are what they say they are: the process that sent them may have been taken over.
    init?(pixels: Data?, width: Int, height: Int, baseline: Double, isInline: Bool = false) {
        guard let pixels, DrawingLimits.allows(width: width, height: height, isInline: isInline), pixels.count == width * height * 4,
              baseline.isFinite, let provider = CGDataProvider(data: pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        self.image = image
        size = CGSize(width: Double(width) / DrawingLimits.scale, height: Double(height) / DrawingLimits.scale)
        self.baseline = min(max(0, baseline), size.height)
    }

    var bytes: Int { image.map { $0.bytesPerRow * $0.height } ?? 0 }

    var emptied: MarkdownDrawn {
        var result = self
        result.image = nil
        return result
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
    /// Formulas go first: they are quick, and it is diagrams that break the process.
    private var waiting: [(kind: MarkdownDrawing.Kind, turn: CheckedContinuation<Void, Never>)] = []
    /// When the process last broke off, to leave it alone for a while if it keeps doing so.
    private var breaks: [ContinuousClock.Instant] = []
    /// The process has answered since it last broke off, so a drawing that breaks it now is to blame.
    private var hasAnswered = false
    private static let maximumBreaks = 5
    private static let rest = Duration.seconds(30)

    /// Nil when it can't be drawn. Waits while the process rests.
    func draw(_ request: Request) async -> MarkdownDrawn? {
        while !Task.isCancelled {
            switch await attempt(request) {
            case .picture(let drawn): return drawn
            case .broke: return nil
            case .resting(let duration): try? await Task.sleep(for: duration)
            }
        }
        return nil
    }

    func attempt(_ request: Request) async -> Answer {
        let key = Key(request)
        if let known = cache.object(forKey: key) { return .picture(known.drawn) }
        if isBusy { await withCheckedContinuation { waiting.append((request.drawing.kind, $0)) } } else { isBusy = true }
        defer {
            if waiting.isEmpty { isBusy = false } else {
                waiting.remove(at: waiting.firstIndex { $0.kind == .math } ?? 0).turn.resume()
            }
        }
        if let known = cache.object(forKey: key) { return .picture(known.drawn) }
        guard !Task.isCancelled else { return .picture(nil) }
        breaks.removeAll { ContinuousClock.now - $0 > Self.rest }
        if breaks.count >= Self.maximumBreaks { return .resting(Self.rest - (ContinuousClock.now - breaks[0])) }
        let drawn: MarkdownDrawn?
        drawTrace("ask \(request.drawing.source.debugDescription) waiting \(waiting.count)")
        let traced = await askTwice(request)
        drawTrace("got \(request.drawing.source.debugDescription) \(String(describing: traced).prefix(70)) hasAnswered \(hasAnswered) breaks \(breaks.count)")
        switch traced {
        case .picture(let picture):
            drawn = picture
            hasAnswered = true
        case .broke, .resting:
            breaks.append(.now)
            guard hasAnswered else { return .broke }
            hasAnswered = false
            drawn = nil
        }
        // Also what broke it, so that scrolling back doesn't break it again.
        cache.setObject(Entry(drawn), forKey: key, cost: drawn?.bytes ?? 100)
        return .picture(drawn)
    }

    enum Answer: Sendable {
        /// Nil when it can't be drawn.
        case picture(MarkdownDrawn?)
        /// The process ended, or took too long.
        case broke
        /// Too many drawings broke the process. Ask again after this long.
        case resting(Duration)
    }

    /// The first request after a break can reach the process while it is still going down, and break off for no
    /// fault of its own. So that one gets another try, unless it took so long that it hung. Others don't: macOS
    /// waits ten seconds before it starts a process again that keeps ending.
    private func askTwice(_ request: Request) async -> Answer {
        for isLast in [hasAnswered, true] {
            let start = ContinuousClock.now
            let answer = await ask(request)
            guard case .broke = answer else { return answer }
            connection?.invalidate()
            connection = nil
            // Not cut short by scrolling away, which would leave the next one the same dying process.
            await Task.detached { try? await Task.sleep(for: .milliseconds(300)) }.value
            if isLast || ContinuousClock.now - start > .seconds(DrawingLimits.seconds / 2) { break }
        }
        return .broke
    }

    private func ask(_ request: Request) async -> Answer {
        let connection = connection ?? Self.connect()
        self.connection = connection
        return await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            let service = connection.remoteObjectProxyWithErrorHandler { _ in answer.give(.broke) } as? any DrawingService
            guard let service else { return answer.give(.broke) }
            DispatchQueue.global().asyncAfter(deadline: .now() + DrawingLimits.patience) { answer.give(.broke) }
            service.draw(request.drawing.kind.rawValue, source: request.drawing.source, isInline: request.drawing.isInline,
                         isDisplay: request.drawing.isDisplay, isDark: request.isDark, fontSize: request.fontSize) { pixels, width, height, baseline in
                answer.give(.picture(MarkdownDrawn(pixels: pixels, width: width, height: height, baseline: baseline,
                                                    isInline: request.drawing.isInline)))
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
                ZStack {
                    if let image = drawn.image {
                        Image(decorative: image, scale: DrawingLimits.scale).resizable().interpolation(.high)
                    } else {
                        Color.clear
                    }
                }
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
            while !Task.isCancelled {
                let answer = await MarkdownDrawings.shared.attempt(request)
                guard !Task.isCancelled else { return }
                isPending = false
                if case .resting(let duration) = answer {
                    try? await Task.sleep(for: duration)
                    continue
                }
                if case .picture(let picture) = answer { drawn = picture } else { drawn = nil }
                return
            }
        }
        // A lazy stack keeps the state of rows that scrolled away. Their size stays, so the page doesn't move.
        .onDisappear { drawn = drawn?.emptied }
    }
}

func drawTrace(_ text: String) {
    guard let file = fopen("/tmp/drawtrace.txt", "a") else { return }
    fputs("\(Date().timeIntervalSince1970) \(text)\n", file)
    fclose(file)
}
