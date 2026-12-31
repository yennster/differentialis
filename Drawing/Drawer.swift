import AppKit
import MermaidRender
import SwaTex
import SwaTexRender

final class Drawer: NSObject, DrawingService {
    func draw(_ kind: String, source: String, isInline: Bool, isDisplay: Bool, isDark: Bool, fontSize: Double,
              reply: @escaping @Sendable (Data?, Int, Int, Double, UInt64) -> Void) {
        // Both packages follow nesting one call inside another, and the stack of the thread that calls this is
        // small.
        let thread = Thread {
            let watchdog = Watchdog()
            let picture = autoreleasepool {
                switch Kind(rawValue: kind) {
                case .math: Self.formula(source, isInline: isInline, isDisplay: isDisplay, isDark: isDark, fontSize: fontSize)
                case .mermaid: Self.diagram(source, isDark: isDark)
                case nil: nil as Picture?
                }
            }
            watchdog.stop()
            reply(picture?.pixels, picture?.width ?? 0, picture?.height ?? 0, picture?.baseline ?? 0, Memory.kept())
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func quit(reply: @escaping @Sendable () -> Void) { _exit(0) }

    private enum Kind: String { case math, mermaid }

    private struct Picture {
        var pixels: Data
        var width: Int
        var height: Int
        var baseline = 0.0
    }

    private static func formula(_ source: String, isInline: Bool, isDisplay: Bool, isDark: Bool, fontSize: Double) -> Picture? {
        guard (4...200).contains(fontSize) else { return nil }
        let ink: SwaTex.Color = isDark ? Color(r: 0.95, g: 0.95, b: 0.96) : Color(r: 0.11, g: 0.11, b: 0.12)
        guard let list = try? SwaTexEngine.displayList(for: source, style: isDisplay ? .display : .text, color: ink) else { return nil }
        // Slanted letters reach a little past their own box.
        let options = RenderOptions(fontSize: fontSize, padding: isInline ? 1 : 3)
        guard let image = ImageRenderer.image(for: list, options: options, displayScale: DrawingLimits.scale) else { return nil }
        guard DrawingLimits.allows(width: image.width, height: image.height, isInline: isInline) else { return nil }
        return picture(width: image.width, height: image.height, baseline: DisplayListRenderer.metrics(for: list, options: options).baseline) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    private static func diagram(_ source: String, isDark: Bool) -> Picture? {
        guard let image = MermaidRenderer.image(source: source, theme: theme(isDark: isDark)) else { return nil }
        let size = image.size
        guard size.width >= 1, size.height >= 1, size.width.isFinite, size.height.isFinite else { return nil }
        let scale = min(DrawingLimits.scale, Double(DrawingLimits.maximumSide) / max(size.width, size.height),
                        (Double(DrawingLimits.maximumPixels) / (size.width * size.height)).squareRoot())
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
        return picture(width: width, height: height) { context in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func theme(isDark: Bool) -> DiagramTheme {
        func gray(_ white: Double, _ alpha: Double = 1) -> NSColor { NSColor(srgbRed: white, green: white, blue: white, alpha: alpha) }
        let ink = isDark ? 0.95 : 0.11
        return DiagramTheme(
            ink: gray(ink), secondaryTextColor: gray(ink, 0.7), tertiaryTextColor: gray(ink, 0.5), canvas: gray(isDark ? 0.09 : 1),
            accent: isDark ? NSColor(srgbRed: 0.65, green: 0.47, blue: 1, alpha: 1) : NSColor(srgbRed: 0.45, green: 0.27, blue: 0.85, alpha: 1),
            hairline: gray(isDark ? 1 : 0, 0.18), prefersDark: isDark)
    }

    private static func picture(width: Int, height: Int, baseline: Double = 0, _ draw: (CGContext) -> Void) -> Picture? {
        guard DrawingLimits.allows(width: width, height: height), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = Data(count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            draw(context)
            return true
        }
        return isDrawn ? Picture(pixels: pixels, width: width, height: height, baseline: baseline) : nil
    }
}

/// Ends the process when a drawing takes too long or too much memory: nothing else stops code that hangs.
/// The app sees the connection break and shows the source instead, and macOS starts the process again.
private final class Watchdog: @unchecked Sendable {
    private let timer: any DispatchSourceTimer

    init() {
        let start = DispatchTime.now().uptimeNanoseconds
        let maximumMemory = Memory.used() + DrawingLimits.maximumMemory
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "watchdog", qos: .userInteractive))
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler {
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            if seconds > DrawingLimits.seconds || Memory.used() > maximumMemory { _exit(1) }
        }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

private enum Memory {
    /// What stays in use between drawings, after giving back what is only set aside for reuse.
    static func kept() -> UInt64 {
        if used() > DrawingLimits.restartMemory { malloc_zone_pressure_relief(nil, 0) }
        return used()
    }

    static func used() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
