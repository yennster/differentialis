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
    private var queue = MarkdownDrawingQueue<CheckedContinuation<Void, Never>>()
    private let restartMemory: UInt64
    /// What the process held after its last drawing.
    private(set) var memory: UInt64 = 0
    /// Set while the process is being ended because it grew.
    private(set) var restart: Task<Void, Never>?
    /// When the process last broke off, to leave it alone for a while if it keeps doing so.
    private var breaks: [ContinuousClock.Instant] = []
    /// The process has answered since it last broke off, so a drawing that breaks it now is to blame.
    private var hasAnswered = false
    private static let maximumBreaks = 5
    private static let rest = Duration.seconds(30)

    init(restartMemory: UInt64 = DrawingLimits.restartMemory) { self.restartMemory = restartMemory }

    /// The process that answered last, for tests.
    private(set) var lastProcess: pid_t?

    func attempt(_ request: Request) async -> Answer {
        let key = Key(request)
        if let known = cache.object(forKey: key) { return .picture(known.drawn) }
        if isBusy { await withCheckedContinuation { queue.add($0, for: request.drawing.kind) } } else { isBusy = true }
        defer { endTurn() }
        if let known = cache.object(forKey: key) { return .picture(known.drawn) }
        guard !Task.isCancelled else { return .picture(nil) }
        breaks.removeAll { ContinuousClock.now - $0 > Self.rest }
        if breaks.count >= Self.maximumBreaks { return .resting(Self.rest - (ContinuousClock.now - breaks[0])) }
        queue.willDraw(request.drawing.kind)
        let drawn: MarkdownDrawn?
        switch await askTwice(request) {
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

    /// Lets the next one draw, once a process that has grown large is gone. The drawing just made doesn't wait for that.
    private func endTurn() {
        guard memory >= restartMemory else { return passTurn() }
        restart = Task {
            await quit()
            restart = nil
            passTurn()
        }
    }

    private func passTurn() {
        if let turn = queue.next() { turn.resume() } else { isBusy = false }
    }

    private func quit() async {
        if let connection {
            await withCheckedContinuation { continuation in
                let end = Once<Void>(continuation)
                let service = connection.remoteObjectProxyWithErrorHandler { _ in end.give(()) } as? any DrawingService
                guard let service else { return end.give(()) }
                DispatchQueue.global().asyncAfter(deadline: .now() + DrawingLimits.seconds) { end.give(()) }
                service.quit { end.give(()) }
            }
        }
        await disconnect()
        // The next drawing may still reach the old process, and then isn't to blame.
        hasAnswered = false
    }

    private func disconnect() async {
        connection?.invalidate()
        connection = nil
        memory = 0
        // Not cut short by scrolling away, which would leave the next one the same dying process.
        await Task.detached { try? await Task.sleep(for: .milliseconds(300)) }.value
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
            await disconnect()
            if isLast || ContinuousClock.now - start > .seconds(DrawingLimits.seconds / 2) { break }
        }
        return .broke
    }

    private func ask(_ request: Request) async -> Answer {
        let connection = connection ?? Self.connect()
        self.connection = connection
        let reply: Reply = await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            let service = connection.remoteObjectProxyWithErrorHandler { _ in answer.give(Reply(answer: .broke)) } as? any DrawingService
            guard let service else { return answer.give(Reply(answer: .broke)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + DrawingLimits.patience) { answer.give(Reply(answer: .broke)) }
            service.draw(request.drawing.kind.rawValue, source: request.drawing.source, isInline: request.drawing.isInline,
                         isDisplay: request.drawing.isDisplay, isDark: request.isDark, fontSize: request.fontSize) { pixels, width, height, baseline, memory in
                let picture = MarkdownDrawn(pixels: pixels, width: width, height: height, baseline: baseline,
                                            isInline: request.drawing.isInline)
                answer.give(Reply(answer: .picture(picture), memory: memory))
            }
        }
        memory = reply.memory
        if case .picture = reply.answer { lastProcess = connection.processIdentifier }
        return reply.answer
    }

    private struct Reply: Sendable {
        var answer: Answer
        var memory: UInt64 = 0
    }

    private static func connect() -> NSXPCConnection {
        let connection = NSXPCConnection(serviceName: DrawingLimits.serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: DrawingService.self)
        connection.resume()
        return connection
    }

    /// Resumes with the first answer: a reply, an error, or running out of patience.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?
        init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }

        func give(_ value: Value) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: value)
        }
    }
}

/// The formulas drawn in one block's text.
struct MarkdownFormulas {
    private(set) var drawn: [MarkdownFormula: MarkdownDrawn] = [:]

    subscript(_ formula: MarkdownFormula) -> MarkdownDrawn? { drawn[formula] }

    /// Off screen. Their size stays, so the page doesn't move when they come back.
    mutating func empty() { drawn = drawn.mapValues(\.emptied) }

    /// Draws `wanted` in order. Those still to come keep the room they had, but one that can't be drawn again, or
    /// not for a while, shows its source at once.
    /// - Parameters:
    ///   - maximumBytes: Those past it show their source.
    ///   - show: Called with each update, not more often than needed: the text is laid out again.
    @MainActor
    mutating func draw(_ wanted: some Sequence<MarkdownFormula>, maximumBytes: Int,
                       attempt: (MarkdownFormula) async -> MarkdownDrawings.Answer, show: (Self) -> Void) async {
        var fresh: [MarkdownFormula: MarkdownDrawn] = [:]
        var bytes = 0
        var shown = ContinuousClock.now
        for formula in wanted {
            var result: MarkdownDrawn?
            attempts: while true {
                let answer = await attempt(formula)
                guard !Task.isCancelled else { return }
                switch answer {
                case .picture(let picture):
                    result = picture
                    break attempts
                case .broke: break attempts
                case .resting(let duration):
                    drawn = drawn.merging(fresh) { $1 }.filter { $0.value.image != nil }
                    show(self)
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                }
            }
            bytes += result?.bytes ?? 0
            guard bytes <= maximumBytes else { break }
            fresh[formula] = result
            let isLost = result == nil && drawn[formula] != nil
            if isLost { drawn[formula] = nil }
            if isLost || ContinuousClock.now - shown > .milliseconds(200) {
                drawn.merge(fresh) { $1 }
                show(self)
                shown = .now
            }
        }
        drawn = fresh
        show(self)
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
                    if drawn?.image == nil { drawn = nil }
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
