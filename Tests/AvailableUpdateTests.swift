import Foundation
import Testing
@testable import Differentialis

@Suite("Update banner release notes")
struct AvailableUpdateTests {
    // MARK: - Summary line

    @Test func markdownChangelogSectionSkipsHeadingsAndStripsInlineMarkup() {
        let notes = """
        ### Added
        - **Copy or export a comparison as a unified patch.** In a text comparison, `⌘]` steps \
        ([#65](https://github.com/yennster/differentialis/issues/65)).
        - Second item
        """
        #expect(AvailableUpdate.summary(of: notes)
                == "Copy or export a comparison as a unified patch. In a text comparison, ⌘] steps (#65).")
    }

    @Test func markdownIntroProseComesBeforeTheFirstHeading() {
        let notes = "This release follows 0.3.1, so it includes *everything* below.\n\n### Added\n- Item"
        #expect(AvailableUpdate.summary(of: notes) == "This release follows 0.3.1, so it includes everything below.")
    }

    @Test func markdownListMarkersRulesAndUnderscoresInWords() {
        #expect(AvailableUpdate.summary(of: "---\n\n1. Fixed snake_case_names in _paths_") == "Fixed snake_case_names in paths")
        #expect(AvailableUpdate.summary(of: "+ Plus bullet") == "Plus bullet")
        #expect(AvailableUpdate.summary(of: "* Star bullet with 2 * 3") == "Star bullet with 2 * 3")
    }

    @Test func htmlNotesDropHeadingsTagsAndDecodeEntities() {
        let notes = """
        <h2>What&#39;s new</h2>
        <ul>
          <li><strong>Faster</strong> folder scans &amp; fewer &lt;stalls&gt;&nbsp;&#x2014; really</li>
          <li>Second</li>
        </ul>
        """
        #expect(AvailableUpdate.summary(of: notes) == "Faster folder scans & fewer <stalls> — really")
    }

    @Test func fullHTMLDocumentIgnoresHeadAndStyle() {
        let notes = """
        <!DOCTYPE html><html><head><title>Notes</title><style>p { color: red }</style></head>
        <body><p>First paragraph<br>second line</p></body></html>
        """
        #expect(AvailableUpdate.summary(of: notes) == "First paragraph")
    }

    @Test func signingWarningCommentIsIgnored() {
        let notes = "<!-- sparkle-sign-warning:\nIMPORTANT: This file was signed by Sparkle.\n-->\n### Fixed\n- The fix"
        #expect(AvailableUpdate.summary(of: notes) == "The fix")
    }

    @Test func emptyOrHeadingOnlyNotesFallBack() {
        #expect(AvailableUpdate.summary(of: "") == AvailableUpdate.fallbackSummary)
        #expect(AvailableUpdate.summary(of: "## [0.6.0]\n\n### Added\n") == AvailableUpdate.fallbackSummary)
        #expect(AvailableUpdate.summary(of: "<h2>Only a heading</h2>") == AvailableUpdate.fallbackSummary)
    }

    @Test func summaryPropertyUsesNotes() {
        let update = AvailableUpdate(version: "0.6.0", notes: "- Hello", releaseURL: AvailableUpdate.releasesIndexURL)
        #expect(update.summary == "Hello")
    }

    // MARK: - Notes button URL

    private let full = URL(string: "https://example.com/full")!
    private let info = URL(string: "https://github.com/yennster/differentialis/releases/tag/v0.6.0")!
    private let notesFile = URL(string: "https://example.com/notes.html")!

    @Test func releaseURLPrefersFullNotesThenLinkThenNotesFile() {
        #expect(AvailableUpdate.releaseURL(fullReleaseNotes: full, info: info, releaseNotes: notesFile) == full)
        #expect(AvailableUpdate.releaseURL(fullReleaseNotes: nil, info: info, releaseNotes: notesFile) == info)
        #expect(AvailableUpdate.releaseURL(fullReleaseNotes: nil, info: nil, releaseNotes: notesFile) == notesFile)
    }

    @Test func releaseURLFallsBackToReleasesIndex() {
        #expect(AvailableUpdate.releaseURL(fullReleaseNotes: nil, info: nil, releaseNotes: nil)
                == AvailableUpdate.releasesIndexURL)
    }
}
