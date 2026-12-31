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
    @Test func memory() async {
        let d = MarkdownDrawings(restartMemory: .max)
        await run(d, "first formula", .math, "x")
        for i in 0..<400 {
            let source = "\\frac{\(i)}{n}\\sum_{i=1}^{\(i)} \\sqrt{x_i^{\(i)}} + \\begin{pmatrix}a&b\\\\c&\(i)\\end{pmatrix}"
            if i % 100 == 99 { await run(d, "formula \(i)", .math, source) } else {
                _ = await d.attempt(.init(drawing: MarkdownDrawing(kind: .math, source: source, isInline: false, isDisplay: true), isDark: false, fontSize: 16))
            }
        }
        for i in 0..<60 {
            let source = graph(6, "a\(i)n")
            if i % 10 == 0 { await run(d, "diagram \(i)", .mermaid, source) } else {
                _ = await d.attempt(.init(drawing: MarkdownDrawing(kind: .mermaid, source: source, isInline: false, isDisplay: true), isDark: false, fontSize: 0))
            }
        }
        for i in 0..<12 { await run(d, "large diagram \(i)", .mermaid, graph(60 + i * 10, "b\(i)n")) }
        await run(d, "after", .math, "q")
    }
    @Test func restart() async {
        let d = MarkdownDrawings(restartMemory: 1)
        for i in 0..<5 { await run(d, "restart at once \(i)", .math, "r_{\(i)}") }
        for i in 0..<3 {
            try? await Task.sleep(for: .seconds(12))
            await run(d, "restarted, 12 s idle \(i)", .math, "s_{\(i)}")
        }
        await d.restart?.value
        let e = MarkdownDrawings(restartMemory: .max)
        await run(e, "long-lived first", .math, "t")
        try? await Task.sleep(for: .seconds(15))
        await run(e, "long-lived last", .math, "u")
        await run(d, "same process", .math, "v")
        await run(d, "after a process 15 s old was ended", .math, "w")
        await d.restart?.value
    }
}
