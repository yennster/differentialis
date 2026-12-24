import SwiftUI
import Testing
@testable import Differentialis

@Suite("Comparison header controls")
@MainActor
struct PathBarControlsTests {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 1000))
    }

    private var blocks: some View {
        TrailingRowsLayout(spacing: 10, rowSpacing: 5) {
            ForEach(0..<5, id: \.self) { _ in Color.clear.frame(width: 100, height: 20) }
        }
    }

    @Test("controls stay on one row when they fit")
    func oneRow() {
        #expect(size(blocks, width: 540) == CGSize(width: 540, height: 20))
    }

    @Test("controls that don't fit wrap instead of running past the edge")
    func wraps() {
        #expect(size(blocks, width: 539) == CGSize(width: 430, height: 45))
        #expect(size(blocks, width: 330) == CGSize(width: 320, height: 45))
        #expect(size(blocks, width: 105) == CGSize(width: 100, height: 120))
    }

    @Test("segments without titles are narrower, and a segment without a symbol keeps its title")
    func symbolsOnly() {
        func control(symbol: String?) -> some View {
            GlassSegmentedControl(selection: .constant(true),
                                  options: [.init(value: true, title: "Split", systemImage: symbol),
                                            .init(value: false, title: "Unified", systemImage: symbol)],
                                  compact: true).fixedSize()
        }
        let titled = NSHostingView(rootView: control(symbol: "list.bullet")).fittingSize.width
        let symbols = NSHostingView(rootView: control(symbol: "list.bullet")
            .environment(\.showsSegmentTitles, false)).fittingSize.width
        #expect(symbols < titled - 40)
        #expect(NSHostingView(rootView: control(symbol: nil)).fittingSize.width
                == NSHostingView(rootView: control(symbol: nil)
                    .environment(\.showsSegmentTitles, false)).fittingSize.width)
    }

    @Test("the header grows taller, not wider, in a narrow pane")
    func header() {
        let source = ComparisonSource.text(content: "a", name: "A")
        let bar = PathBar(a: source, b: source) {
            ForEach(0..<6, id: \.self) { _ in Color.clear.frame(width: 100, height: 20) }
        }
        let narrow = size(bar, width: 350), wide = size(bar, width: 1900)
        #expect(narrow.width <= 350)
        #expect(narrow.height >= wide.height + 40)
    }
}
