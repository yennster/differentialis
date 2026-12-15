import Foundation
import Testing
@testable import Differentialis

/// "View as" mode overrides: which modes a detected mode offers, how an override resolves, and the
/// session store keyed by a comparison's sources (issue #26).
@Suite("Comparison mode overrides")
struct ComparisonModeTests {
    private func file(_ name: String) -> ComparisonSource {
        .file(URL(fileURLWithPath: "/nonexistent/\(name)"))
    }

    @Test("Text, image, and binary comparisons offer their alternatives; others offer none")
    func viewAsModes() {
        #expect(Comparison.viewAsModes(detected: .text) == [.text, .binary])
        #expect(Comparison.viewAsModes(detected: .binary) == [.text, .binary])
        #expect(Comparison.viewAsModes(detected: .image) == [.image, .text, .binary])
        #expect(Comparison.viewAsModes(detected: .folder).isEmpty)
        #expect(Comparison.viewAsModes(detected: .merge).isEmpty)
        #expect(Comparison.viewAsModes(detected: .pasted).isEmpty)
    }

    @Test("An override applies only when the detected mode offers it")
    func resolvedMode() {
        #expect(Comparison.resolvedMode(detected: .text, override: nil) == .text)
        #expect(Comparison.resolvedMode(detected: .binary, override: .text) == .text)
        #expect(Comparison.resolvedMode(detected: .text, override: .binary) == .binary)
        #expect(Comparison.resolvedMode(detected: .image, override: .text) == .text)
        #expect(Comparison.resolvedMode(detected: .image, override: .binary) == .binary)
        // Not offered: a text file can't be forced into the image view, nor a folder into text.
        #expect(Comparison.resolvedMode(detected: .text, override: .image) == .text)
        #expect(Comparison.resolvedMode(detected: .folder, override: .text) == .folder)
        #expect(Comparison.resolvedMode(detected: .merge, override: .binary) == .merge)
        #expect(Comparison.resolvedMode(detected: .pasted, override: .text) == .pasted)
    }

    @Test("An SVG comparison flips to the binary view and back to its text diff")
    func svgFlipsAndBack() {
        let comparison = Comparison.make(a: file("icon.svg"), b: file("icon-new.svg"))
        #expect(comparison.mode == .text)
        var overrides = ComparisonModeOverrides()
        overrides.set(.binary, for: comparison)
        #expect(overrides.mode(for: comparison) == .binary)
        #expect(overrides.isOverridden(comparison))
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
        #expect(!overrides.isOverridden(comparison))
        // Choosing the detected mode clears the entry rather than storing it.
        #expect(overrides.isEmpty)
    }

    @Test("A binary-detected file can be opened as text")
    func binaryAsText() {
        let comparison = Comparison.make(a: file("archive.zip"), b: file("archive-2.zip"))
        #expect(comparison.mode == .binary)
        var overrides = ComparisonModeOverrides()
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
    }

    @Test("An image can be viewed as text or binary")
    func imageAlternatives() {
        let comparison = Comparison.make(a: file("logo.png"), b: file("logo@2x.png"))
        #expect(comparison.mode == .image)
        var overrides = ComparisonModeOverrides()
        overrides.set(.binary, for: comparison)
        #expect(overrides.mode(for: comparison) == .binary)
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
        overrides.set(.image, for: comparison)
        #expect(overrides.isEmpty)
    }

    @Test("A mode the detected one doesn't offer is ignored")
    func unofferedModeIgnored() {
        let comparison = Comparison.make(a: file("main.swift"), b: file("main-2.swift"))
        var overrides = ComparisonModeOverrides()
        overrides.set(.image, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
        #expect(overrides.isEmpty)
    }

    @Test("The choice follows the sources, so a rebuilt comparison of the same files keeps it")
    func keyedBySources() {
        let a = file("blob.dat"), b = file("blob-2.dat")
        var first = Comparison.make(a: a, b: b)
        first.mode = .binary   // As detected for unreadable bytes, without touching the disk.
        var overrides = ComparisonModeOverrides()
        overrides.set(.text, for: first)

        // A repository or folder view builds a new `Comparison` (new id) on every selection.
        var rebuilt = Comparison.make(a: a, b: b)
        rebuilt.mode = .binary
        #expect(rebuilt.id != first.id)
        #expect(overrides.mode(for: rebuilt) == .text)

        // Other files, or the same files swapped, keep their detected mode.
        var other = Comparison.make(a: file("other.dat"), b: b)
        other.mode = .binary
        #expect(overrides.mode(for: other) == .binary)
        var swapped = Comparison.make(a: b, b: a)
        swapped.mode = .binary
        #expect(overrides.mode(for: swapped) == .binary)

        overrides.clear(for: rebuilt)
        #expect(overrides.mode(for: first) == .binary)
        #expect(overrides.isEmpty)
    }

    @Test("Closing the last tab of a pair forgets its choice; another open tab keeps it")
    func closingForgetsChoice() {
        let first = Comparison.make(a: file("archive.zip"), b: file("archive-2.zip"))
        let second = Comparison.make(a: file("archive.zip"), b: file("archive-2.zip"))
        var overrides = ComparisonModeOverrides()
        overrides.set(.text, for: first)

        overrides.closed(first, stillOpen: [second])
        #expect(overrides.mode(for: second) == .text)
        overrides.closed(second, stillOpen: [])
        #expect(overrides.isEmpty)
    }
}
