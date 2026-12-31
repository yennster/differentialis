import AppKit
import Testing
@testable import Differentialis

/// The process that draws formulas and diagrams (issue #237), as it is in the built app.
@Suite("Drawing service", .serialized)
struct MarkdownDrawingTests {
    private func draw(_ kind: MarkdownDrawing.Kind, _ source: String, isInline: Bool = false, size: Double = 16) async -> MarkdownDrawn? {
        await draw(request(kind, source, isInline: isInline, size: size), with: .shared)
    }

    private func request(_ kind: MarkdownDrawing.Kind, _ source: String, isInline: Bool = false,
                         size: Double = 16) -> MarkdownDrawings.Request {
        .init(drawing: MarkdownDrawing(kind: kind, source: source, isInline: isInline, isDisplay: !isInline), isDark: false, fontSize: size)
    }

    private func draw(_ request: MarkdownDrawings.Request, with drawings: MarkdownDrawings) async -> MarkdownDrawn? {
        while true {
            switch await drawings.attempt(request) {
            case .picture(let drawn): return drawn
            case .broke: return nil
            case .resting(let duration): try? await Task.sleep(for: duration)
            }
        }
    }

    /// How many pixels aren't empty.
    private func ink(_ drawn: MarkdownDrawn) throws -> Int {
        let data = try #require(drawn.image?.dataProvider?.data as Data?)
        return stride(from: 3, to: data.count, by: 4).count { data[$0] > 0 }
    }

    @Test("Formulas are drawn, with a line of text to sit on")
    func formulas() async throws {
        let inline = try #require(await draw(.math, "x_1 + \\frac{a}{b}", isInline: true))
        #expect(try ink(inline) > 50)
        #expect(inline.baseline > 4 && inline.baseline < inline.size.height)
        #expect(inline.size.width > 20 && inline.size.width < 120 && inline.size.height < 60)
        let display = try #require(await draw(.math, "\\frac{1}{n}\\sum_{i=1}^{n} x_i"))
        #expect(display.size.height > inline.size.height)
        #expect(await draw(.math, "\\frac{1") == nil)
    }

    @Test("Short formulas with any digit are drawn", arguments: [16, 17.25])
    func digits(_ size: Double) async {
        for source in (0...9).map({ "w_a = 0.\($0)" }) + ["w_p = 0.4"] {
            #expect(await draw(.math, source, isInline: true, size: size) != nil, "\(source)")
        }
    }

    @Test("Diagrams are drawn", arguments: [
        "graph LR\n  A[Order] --> B[Pack] --> C[Ship]", "sequenceDiagram\n  A->>B: Hello\n  B-->>A: Hi",
        "pie title Fruit\n  \"Apples\" : 3\n  \"Pears\" : 2",
    ])
    func diagrams(_ source: String) async throws {
        let drawn = try #require(await draw(.mermaid, source))
        #expect(try ink(drawn) > 500)
        #expect(drawn.size.width > 50 && drawn.size.height > 20)
    }

    @Test("A process that hasn't grown is kept")
    func keeps() async throws {
        let drawings = MarkdownDrawings()
        var processes: Set<pid_t> = []
        for round in 1...20 {
            #expect(await draw(request(.math, "z_{\(round)}", isInline: true), with: drawings) != nil)
            processes.insert(try #require(await drawings.lastProcess))
        }
        #expect(processes.count == 1)
    }

    @Test("A diagram that crashes the service leaves the next one working")
    func crash() async throws {
        for round in 1...3 {
            #expect(await draw(.mermaid, "kanban\n  todo[Todo]\n    card[A } b]@{ ticket: \(round)") == nil)
            #expect(await draw(.math, "x_\(round)", isInline: true) != nil)
        }
    }

    @Test("A process that has grown large is ended, and the next drawing gets a new one")
    func restarts() async throws {
        let drawings = MarkdownDrawings(restartMemory: 1)
        var processes: Set<pid_t> = []
        for round in 1...2 {
            #expect(await draw(request(.math, "y_\(round)", isInline: true), with: drawings) != nil)
            processes.insert(try #require(await drawings.lastProcess))
        }
        await drawings.restart?.value
        #expect(processes.count == 2)
    }

    @Test("After scrolling back, a formula that can't be drawn again shows its source before the rest is done")
    @MainActor
    func lost() async throws {
        let wanted = ["a", "b", "c"].map { MarkdownFormula(source: $0, isDisplay: false) }
        let picture = try #require(MarkdownDrawn(pixels: Data(count: 400), width: 10, height: 10, baseline: 1))
        var formulas = MarkdownFormulas()
        await formulas.draw(wanted, maximumBytes: .max) { _ in .picture(picture) } show: { _ in }
        #expect(wanted.allSatisfy { formulas[$0]?.image != nil })
        formulas.empty()
        #expect(wanted.allSatisfy { formulas[$0] != nil && formulas[$0]?.image == nil })

        var shown = formulas
        var again = formulas
        await again.draw(wanted, maximumBytes: .max) { formula in
            if formula == wanted[2] {
                #expect(shown[wanted[0]]?.image != nil)
                #expect(shown[wanted[1]] == nil)
                // Still to come, so it keeps its room.
                #expect(shown[wanted[2]] != nil)
            }
            return .picture(formula == wanted[1] ? nil : picture)
        } show: { shown = $0 }
        #expect(shown[wanted[1]] == nil && shown[wanted[2]]?.image != nil)
    }

    @Test("While the process rests, formulas scrolled back to show their source")
    @MainActor
    func resting() async throws {
        let wanted = ["a", "b"].map { MarkdownFormula(source: $0, isDisplay: false) }
        let picture = try #require(MarkdownDrawn(pixels: Data(count: 400), width: 10, height: 10, baseline: 1))
        var formulas = MarkdownFormulas()
        await formulas.draw(wanted, maximumBytes: .max) { _ in .picture(picture) } show: { _ in }
        formulas.empty()
        var updates: [MarkdownFormulas] = []
        var hasRested = false
        await formulas.draw(wanted, maximumBytes: .max) { formula in
            if formula == wanted[1], !hasRested {
                hasRested = true
                return .resting(.milliseconds(1))
            }
            return .picture(picture)
        } show: { updates.append($0) }
        #expect(updates.first?[wanted[0]]?.image != nil && updates.first?[wanted[1]] == nil)
        #expect(updates.last?[wanted[1]]?.image != nil)
    }

    @Test("What isn't a diagram, or would be too large, isn't drawn")
    func refused() async {
        #expect(await draw(.mermaid, "not a diagram") == nil)
        #expect(await draw(.math, "x", size: 5_000) == nil)
        #expect(await draw(.math, "\\rule{99em}{1em}", isInline: true) == nil)
        #expect(await draw(.math, "\\rule{9999em}{9999em}") == nil)
        #expect(await draw(.math, String(repeating: "{", count: 20_000)) == nil)
        #expect(await draw(.math, "\\def\\a{\\a\\a}\\a") == nil)
    }

    @Test("Pixels that don't fit the size they claim are refused")
    func pixels() {
        func drawn(_ bytes: Int, _ width: Int, _ height: Int, _ baseline: Double = 1) -> MarkdownDrawn? {
            MarkdownDrawn(pixels: Data(count: bytes), width: width, height: height, baseline: baseline)
        }
        #expect(drawn(400, 10, 10) != nil)
        #expect(drawn(399, 10, 10) == nil && drawn(0, 0, 0) == nil && drawn(4, -1, -1) == nil)
        #expect(drawn(400, .max, 2) == nil && drawn(400, 10, 10, .nan) == nil)
        #expect(drawn(400, 10, 10, 900)?.baseline == 5)
        #expect(MarkdownDrawn(pixels: nil, width: 10, height: 10, baseline: 0) == nil)
    }

    @Test("The service is in the app, sandboxed, and has no other rights")
    func sandbox() throws {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices/DifferentialisDrawing.xpc")
        var code: SecStaticCode?
        #expect(SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess)
        var info: CFDictionary?
        let status = try SecCodeCopySigningInformation(#require(code), SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        #expect(status == errSecSuccess)
        let rights = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        #expect(rights["com.apple.security.app-sandbox"] as? Bool == true)
        // Xcode adds some of its own while testing.
        #expect(!rights.keys.contains { $0.contains(".network.") || $0.contains(".files.user-selected") || $0.contains(".files.downloads") })
    }
}
