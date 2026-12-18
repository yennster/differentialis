import AppKit
import Foundation
import Testing
@testable import Differentialis

@Suite("Dropping files on the window")
struct FileDropTests {
    @Test("Dropped URLs keep drop order whatever order their loads finish in")
    func collectorKeepsDropOrder() {
        let a = URL(fileURLWithPath: "/tmp/a.txt"), b = URL(fileURLWithPath: "/tmp/b.txt")
        let collector = DropURLCollector(count: 2)
        collector.store(b, at: 1)
        #expect(collector.completedURLs() == nil)
        collector.store(a, at: 0)
        #expect(collector.completedURLs() == [a, b])
    }

    @Test("An item that couldn't be loaded leaves the drop incomplete")
    func collectorMissingItem() {
        let collector = DropURLCollector(count: 2)
        collector.store(URL(fileURLWithPath: "/tmp/a.txt"), at: 0)
        collector.store(nil, at: 1)
        #expect(collector.completedURLs() == nil)
    }

    @Test("A drag's file URLs are read in order; text and web links are not files")
    @MainActor
    func fileURLsOnPasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("FileDropTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let a = URL(fileURLWithPath: "/tmp/left.txt"), b = URL(fileURLWithPath: "/tmp/right.txt")
        pasteboard.clearContents()
        pasteboard.writeObjects([a as NSURL, b as NSURL])
        #expect(AppFileDrop.fileURLs(on: pasteboard).map(\.path) == [a.path, b.path])

        pasteboard.clearContents()
        pasteboard.setString("/tmp/left.txt", forType: .string)
        #expect(AppFileDrop.fileURLs(on: pasteboard).isEmpty)

        pasteboard.clearContents()
        pasteboard.writeObjects([URL(string: "https://example.com/a.txt")! as NSURL])
        #expect(AppFileDrop.fileURLs(on: pasteboard).isEmpty)
    }
}
