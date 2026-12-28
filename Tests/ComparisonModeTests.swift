import Foundation
import Testing
@testable import Differentialis

/// "View as" mode overrides: which modes a detected mode offers, how an override resolves, the
/// session store keyed by a comparison's sources, and the large forced-text check (issue #26).
@Suite("Comparison mode overrides")
struct ComparisonModeTests {
    private func file(_ name: String) -> ComparisonSource {
        .file(URL(fileURLWithPath: "/nonexistent/\(name)"))
    }

    @Test("Text, image, and binary comparisons offer their alternatives; others offer none")
    func viewAsModes() {
        #expect(Comparison.viewAsModes(detected: .text) == [.text, .binary])
        #expect(Comparison.viewAsModes(detected: .binary) == [.text, .image, .binary])
        #expect(Comparison.viewAsModes(detected: .image) == [.text, .image, .binary])
        #expect(Comparison.viewAsModes(detected: .folder).isEmpty)
        #expect(Comparison.viewAsModes(detected: .merge).isEmpty)
        #expect(Comparison.viewAsModes(detected: .pasted).isEmpty)
    }

    @Test("An override applies only when the detected mode offers it")
    func resolvedMode() {
        #expect(Comparison.resolvedMode(detected: .text, override: nil) == .text)
        #expect(Comparison.resolvedMode(detected: .binary, override: .text) == .text)
        #expect(Comparison.resolvedMode(detected: .binary, override: .image) == .image)
        #expect(Comparison.resolvedMode(detected: .text, override: .binary) == .binary)
        #expect(Comparison.resolvedMode(detected: .image, override: .text) == .text)
        #expect(Comparison.resolvedMode(detected: .image, override: .binary) == .binary)
        // Not offered: a text file can't be forced into the image view, nor a folder into text.
        #expect(Comparison.resolvedMode(detected: .text, override: .image) == .text)
        #expect(Comparison.resolvedMode(detected: .folder, override: .text) == .folder)
        #expect(Comparison.resolvedMode(detected: .merge, override: .binary) == .merge)
        #expect(Comparison.resolvedMode(detected: .pasted, override: .text) == .pasted)
    }

    @Test("Markdown files can be previewed, on either side of a rename, and other text can't")
    func markdownPreview() {
        #expect(Comparison.viewAsModes(detected: .text, hasPreview: true) == [.text, .markdown, .binary])
        for (a, b, offered) in [("README.md", "README.md", true), ("notes.txt", "notes.markdown", true),
                                ("page.mdx", "page.mdx", true), ("a.ipynb", "a.ipynb", true),
                                ("main.swift", "main.swift", false)] {
            let comparison = Comparison.make(a: file(a), b: file(b))
            var overrides = ComparisonModeOverrides()
            overrides.set(.markdown, for: comparison)
            #expect(overrides.mode(for: comparison) == (offered ? .markdown : .text))
            overrides.set(.text, for: comparison)
            #expect(overrides.mode(for: comparison) == .text)
        }
    }

    @Test("An SVG comparison flips to the binary view and back to its text diff")
    func svgFlipsAndBack() {
        let comparison = Comparison.make(a: file("icon.svg"), b: file("icon-new.svg"))
        #expect(comparison.mode == .text)
        var overrides = ComparisonModeOverrides()
        overrides.set(.binary, for: comparison)
        #expect(overrides.mode(for: comparison) == .binary)
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
    }

    @Test("A binary-detected file can be opened as text or tried as an image")
    func binaryAlternatives() {
        let comparison = Comparison.make(a: file("archive.zip"), b: file("archive-2.zip"))
        #expect(comparison.mode == .binary)
        var overrides = ComparisonModeOverrides()
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
        overrides.set(.image, for: comparison)
        #expect(overrides.mode(for: comparison) == .image)
        overrides.set(.binary, for: comparison)
        #expect(overrides.mode(for: comparison) == .binary)
    }

    #if canImport(AppKit)  // Image types come from UTType, which Linux lacks.
    @Test("An image can be viewed as text or binary and back")
    func imageAlternatives() {
        let comparison = Comparison.make(a: file("logo.png"), b: file("logo@2x.png"))
        #expect(comparison.mode == .image)
        var overrides = ComparisonModeOverrides()
        overrides.set(.binary, for: comparison)
        #expect(overrides.mode(for: comparison) == .binary)
        overrides.set(.text, for: comparison)
        #expect(overrides.mode(for: comparison) == .text)
        overrides.set(.image, for: comparison)
        #expect(overrides.mode(for: comparison) == .image)
    }
    #endif

    @Test("A mode the detected one doesn't offer is ignored")
    func unofferedModeIgnored() {
        let comparison = Comparison.make(a: file("main.swift"), b: file("main-2.swift"))
        var overrides = ComparisonModeOverrides()
        overrides.set(.binary, for: comparison)
        overrides.set(.image, for: comparison)
        // Setting an un-offered mode clears the earlier choice rather than keeping either.
        #expect(overrides.mode(for: comparison) == .text)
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
    }

    @Test("Forcing text, or an image view on binary, asks first for large files")
    func largeForcedViews() {
        let limit = Comparison.largeForcedViewBytes
        #expect(Comparison.needsLargeFileConfirmation(detected: .binary, shown: .text, sizes: [limit + 1, 10]))
        #expect(Comparison.needsLargeFileConfirmation(detected: .image, shown: .text, sizes: [nil, limit + 1]))
        #expect(Comparison.needsLargeFileConfirmation(detected: .binary, shown: .image, sizes: [limit + 1, nil]))
        #expect(!Comparison.needsLargeFileConfirmation(detected: .binary, shown: .text, sizes: [limit, limit]))
        // Unknown sizes (git blobs) don't block.
        #expect(!Comparison.needsLargeFileConfirmation(detected: .binary, shown: .text, sizes: [nil, nil]))
        // The detected view, the binary summary, or an image's own view never asks.
        #expect(!Comparison.needsLargeFileConfirmation(detected: .text, shown: .text, sizes: [limit + 1, nil]))
        #expect(!Comparison.needsLargeFileConfirmation(detected: .binary, shown: .binary, sizes: [limit + 1, nil]))
        #expect(!Comparison.needsLargeFileConfirmation(detected: .image, shown: .binary, sizes: [limit + 1, nil]))
        #expect(!Comparison.needsLargeFileConfirmation(detected: .image, shown: .image, sizes: [limit + 1, nil]))
    }

    @Test("A confirmed large-file prompt stays confirmed for those sources")
    func largeFileConfirmation() {
        let comparison = Comparison.make(a: file("disk.dmg"), b: file("disk-2.dmg"))
        var overrides = ComparisonModeOverrides()
        #expect(!overrides.isLargeFileConfirmed(comparison))
        overrides.confirmLargeFile(for: comparison)
        // A rebuilt comparison of the same files (new id) is still confirmed; other files aren't.
        #expect(overrides.isLargeFileConfirmed(Comparison.make(a: file("disk.dmg"), b: file("disk-2.dmg"))))
        #expect(!overrides.isLargeFileConfirmed(Comparison.make(a: file("disk.dmg"), b: file("other.dmg"))))
    }
}
