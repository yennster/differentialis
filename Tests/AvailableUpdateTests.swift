import Foundation
import Testing
@testable import Differentialis

@Suite("Update banner release notes")
struct AvailableUpdateTests {
    private func md(_ notes: String) -> String { AvailableUpdate.summary(of: notes, format: .markdown) }
    private func html(_ notes: String) -> String { AvailableUpdate.summary(of: notes, format: .html) }

    // MARK: - Markdown (what release.yml embeds)

    @Test func changelogBulletWithBoldLeadInIsSummarizedByThatSentence() {
        // Copied verbatim from CHANGELOG.md [Unreleased] (bullets are hard-wrapped at ~100 columns).
        let notes = """
        ### Added
        - **Copy or export a comparison as a unified patch.** In a text comparison, **Edit ▸ Copy as
          Patch** copies the whole diff, **Edit ▸ Copy Current Change as Patch** copies just the hunk you
          stepped to with `⌘]` / `⌘[`, and **File ▸ Export ▸ Unified Diff…** saves it as a `.patch`
          file.
        - **Folder comparisons skip noise.** `.DS_Store`, `node_modules`, `.build`, and `DerivedData` are
          left out by default.
        """
        #expect(md(notes) == "Copy or export a comparison as a unified patch.")
    }

    @Test func wrappedBulletIsJoinedAndBracketsInCodeSpansSurviveLinks() {
        let notes = """
        - Step with `⌘]` / `⌘[`, and **File ▸ Export ▸ Unified Diff…** saves it
          ([#65](https://github.com/yennster/differentialis/issues/65)).
        - Next
        """
        #expect(md(notes) == "Step with ⌘] / ⌘[, and File ▸ Export ▸ Unified Diff… saves it (#65).")
    }

    @Test func boldLeadInStopsAtItsOwnClosingMarker() {
        #expect(md("- **Note:** foo bar. **Bar.** baz") == "Note: foo bar. Bar. baz")
    }

    @Test func longNotesAreCappedButStillSummarized() {
        let notes = "- First item\n\n" + String(repeating: "[a](", count: 20_000)
        #expect(md(notes) == "First item")
    }

    @Test func codeSpansKeepTheirContents() {
        #expect(md("- Use `2 ** 3` and `__init__` and `snake_case`") == "Use 2 ** 3 and __init__ and snake_case")
    }

    @Test func linkWrappedAcrossLinesBecomesItsText() {
        #expect(md("- See [Keep a\n  Changelog](https://keepachangelog.com/) for details") == "See Keep a Changelog for details")
    }

    @Test func firstListItemWinsOverIntroProse() {
        let notes = "This release follows 0.3.1 (there was no public 0.4.0), so it\nincludes *everything* below.\n\n### Added\n- The item"
        #expect(md(notes) == "The item")
    }

    @Test func proseOnlyNotesUseTheFirstParagraph() {
        #expect(md("Bug fixes and\n*speed* improvements.\n\nMore later.") == "Bug fixes and speed improvements.")
        #expect(md("#93 is fixed now") == "#93 is fixed now")
        #expect(md("- Fixed crash in\n  #93 flow") == "Fixed crash in #93 flow")
        #expect(md("Title\n=====\n\nBody") == "Body")
        #expect(md("```swift\ncode\n~~~\nmore code\n```\nProse") == "Prose")
    }

    @Test func angleBracketsInMarkdownAreKept() {
        #expect(md("- `--output <file>` saves merges") == "--output <file> saves merges")
        #expect(md("Use `Vec<String>` now") == "Use Vec<String> now")
    }

    @Test func blockMarkersRulesAndEmphasis() {
        #expect(md("---\n\n1. Fixed snake_case_names in _paths_") == "Fixed snake_case_names in paths")
        #expect(md("+ Plus bullet") == "Plus bullet")
        #expect(md("* Star bullet with 2 * 3") == "Star bullet with 2 * 3")
        #expect(md("***Important:*** read this") == "Important: read this")
        #expect(md("> - [x] Quoted task") == "Quoted task")
        #expect(md("- \n- Real item") == "Real item")
        #expect(md("| a | b |\n|---|---|\n\nAfter the table") == "After the table")
        #expect(md("```\ncode\n```\nProse") == "Prose")
    }

    @Test func nextBulletEndsTheBlock() {
        #expect(md("- First\n- Second") == "First")
        #expect(md("- First\n1. Second") == "First")
    }

    @Test func htmlCommentIsIgnored() {
        #expect(md("<!-- note:\nIMPORTANT: keep\n-->\n### Fixed\n- The fix") == "The fix")
    }

    @Test func emptyOrHeadingOnlyNotesFallBack() {
        #expect(md("") == AvailableUpdate.fallbackSummary)
        #expect(md("## [0.6.0]\n\n### Added\n") == AvailableUpdate.fallbackSummary)
        #expect(html("<h2>Only a heading</h2>") == AvailableUpdate.fallbackSummary)
        #expect(AvailableUpdate.summary(of: "  \n", format: .plainText) == AvailableUpdate.fallbackSummary)
    }

    // MARK: - HTML (Sparkle's default description format)

    @Test func htmlDropsHeadingsTagsAndDecodesEntities() {
        let notes = """
        <h2>What&#39;s new</h2>
        <ul>
          <li><strong>Faster</strong> folder scans &amp; fewer &lt;stalls&gt;&nbsp;&#x2014;
              really</li>
          <li>Second</li>
        </ul>
        """
        #expect(html(notes) == "Faster folder scans & fewer <stalls> — really")
    }

    @Test func fullHTMLDocumentIgnoresHeadAndStyle() {
        let notes = """
        <!DOCTYPE html><html><head><title>Notes</title><style>p { color: red }</style></head>
        <body><p>First paragraph<br>second line</p></body></html>
        """
        #expect(html(notes) == "First paragraph")
    }

    @Test func htmlTableCellsAreSeparated() {
        #expect(html("<table><tr><td>A</td><td>B</td></tr></table>") == "A B")
        #expect(html("<p>A&#0;B</p>") == "A&#0;B")
    }

    @Test func htmlDoesNotStripMarkdownLookalikes() {
        #expect(html("<p>Fixed snake_case and 2 * 3</p>") == "Fixed snake_case and 2 * 3")
    }

    // MARK: - Plain text

    @Test func plainTextUsesFirstParagraph() {
        #expect(AvailableUpdate.summary(of: "\nLine one\nline two\n\nNext", format: .plainText) == "Line one line two")
    }

    // MARK: - Format and init

    @Test func sparkleFormatMapping() {
        #expect(AvailableUpdate.NotesFormat(sparkleFormat: "markdown") == .markdown)
        #expect(AvailableUpdate.NotesFormat(sparkleFormat: "plain-text") == .plainText)
        #expect(AvailableUpdate.NotesFormat(sparkleFormat: "html") == .html)
        #expect(AvailableUpdate.NotesFormat(sparkleFormat: nil) == .html)
    }

    @Test func summaryIsComputedFromNotesAndFormat() {
        let update = AvailableUpdate(version: "0.6.0", notes: "- Hello `world`", format: .markdown,
                                     releaseURL: AvailableUpdate.releasesIndexURL)
        #expect(update.summary == "Hello world")
    }

    // MARK: - Notes button URL

    private let info = URL(string: "https://github.com/yennster/differentialis/releases/tag/v0.6.0")!
    private let full = URL(string: "https://github.com/yennster/differentialis/blob/main/CHANGELOG.md")!
    private let notesFile = URL(string: "https://example.com/notes.html")!

    @Test func releaseURLPrefersLinkThenFullNotesThenNotesFile() {
        #expect(AvailableUpdate.releaseURL(info: info, fullReleaseNotes: full, releaseNotes: notesFile) == info)
        #expect(AvailableUpdate.releaseURL(info: nil, fullReleaseNotes: full, releaseNotes: notesFile) == full)
        #expect(AvailableUpdate.releaseURL(info: nil, fullReleaseNotes: nil, releaseNotes: notesFile) == notesFile)
    }

    @Test func releaseURLFallsBackToReleasesIndex() {
        #expect(AvailableUpdate.releaseURL(info: nil, fullReleaseNotes: nil, releaseNotes: nil)
                == AvailableUpdate.releasesIndexURL)
    }
}
