import Testing
@testable import Differentialis

/// The order formulas and diagrams are drawn in (issue #249).
@Suite("Drawing queue")
struct MarkdownDrawingQueueTests {
    private func queue(formulas: Int, diagrams: Int) -> MarkdownDrawingQueue<String> {
        var queue = MarkdownDrawingQueue<String>()
        for index in 0..<formulas { queue.add("f\(index)", for: .math) }
        for index in 0..<diagrams { queue.add("d\(index)", for: .mermaid) }
        return queue
    }

    private func drain(_ queue: inout MarkdownDrawingQueue<String>) -> [String] {
        var order: [String] = []
        while let turn = queue.next() {
            order.append(turn)
            queue.willDraw(turn.hasPrefix("f") ? .math : .mermaid)
        }
        return order
    }

    @Test("A diagram goes after every four formulas")
    func fair() {
        var queue = queue(formulas: 10, diagrams: 3)
        #expect(drain(&queue).joined(separator: " ") == "f0 f1 f2 f3 d0 f4 f5 f6 f7 d1 f8 f9 d2")
    }

    @Test("Formulas that keep coming don't hold a diagram back")
    func endless() {
        var queue = queue(formulas: 1, diagrams: 1)
        var turns = 0
        while let turn = queue.next(), turn != "d0", turns < 100 {
            turns += 1
            queue.willDraw(.math)
            queue.add("f", for: .math)
        }
        #expect(turns == 4)
    }

    @Test("One kind alone goes in order")
    func alone() {
        var formulas = queue(formulas: 6, diagrams: 0), diagrams = queue(formulas: 0, diagrams: 3)
        #expect(drain(&formulas) == (0..<6).map { "f\($0)" })
        #expect(drain(&diagrams) == ["d0", "d1", "d2"])
        #expect(formulas.next() == nil)
    }

    @Test("Turns that draw nothing don't count")
    func skipped() {
        var queue = queue(formulas: 6, diagrams: 2)
        // Scrolled away, so they give their turn up.
        for index in 0..<5 { #expect(queue.next() == "f\(index)") }
        #expect(queue.next() == "f5")
        for _ in 0..<4 { queue.willDraw(.math) }
        queue.add("f6", for: .math)
        // A diagram that gives its turn up leaves it to the next one.
        #expect(queue.next() == "d0")
        #expect(queue.next() == "d1")
        #expect(queue.next() == "f6")
    }
}
