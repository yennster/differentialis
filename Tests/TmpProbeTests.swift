import AppKit
import Testing
@testable import Differentialis

@Suite("Probe", .serialized)
struct TmpProbeTests {
    private func log(_ s: String) {
        let url = URL(fileURLWithPath: "/tmp/probe.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + s + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    private func run(_ d: MarkdownDrawings, _ label: String, _ kind: MarkdownDrawing.Kind, _ source: String) async {
        let start = ContinuousClock.now
        let answer = await d.attempt(.init(drawing: MarkdownDrawing(kind: kind, source: source, isInline: false, isDisplay: true), isDark: false, fontSize: 16))
        var what = "\(answer)"; if case .picture(let p) = answer { what = p == nil ? "nil" : "\(p!.size)" }
        log("\(label): \(ContinuousClock.now - start) \(what) mem \(await d.memory >> 20)MB pid \(await d.lastProcess ?? 0)")
    }
    private func graph(_ n: Int, _ tag: String) -> String {
        "graph TD\n" + (0..<n).map { "  \(tag)\($0)[Step \($0)] --> \(tag)\($0 + 1)[Step \($0 + 1)]\n  \(tag)\($0) --> x\(tag)\($0)[Side \($0)]" }.joined(separator: "\n")
    }
    @Test func aged() async {
        let d = MarkdownDrawings(restartMemory: 20 << 20)
        await run(d, "first", .math, "x")
        try? await Task.sleep(for: .seconds(12))
        for i in 0..<2 {
            await run(d, "large", .mermaid, graph(80 + i, "b"))
            let start = ContinuousClock.now
            await d.restart?.value
            log("ending took \(ContinuousClock.now - start)")
            await run(d, "next", .math, "y_\(i)")
        }
    }
}
