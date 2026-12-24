import SwiftUI
import Testing
@testable import Differentialis

@Suite("Files list scopes")
@MainActor
struct FilesScopeTests {
    @Test("every scope's title fits the narrowest Files list")
    func segmentsFit() {
        let control = GlassSegmentedControl(selection: .constant(FilesScope.checkpoint), options: FilesScope.segments,
                                            compact: true, fitsTitles: true)
        let width = NSHostingView(rootView: control).fittingSize.width
        #expect(width > 150)
        #expect(width <= FilesScope.minimumListWidth - 24, "\(width)")
    }
}
