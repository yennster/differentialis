# AGENTS.md

Guidance for AI coding agents working in the **Differentialis** repository.

## What this is

Differentialis is a native **macOS 26 (Tahoe)** app for comparing and merging
text, pasted snippets, images, and folders, with git built in. It is written in
**Swift 6 / SwiftUI**, with AppKit bridges and Apple's Liquid Glass APIs. The diff,
merge, and git engines have no third-party dependencies, and **Sparkle is the only
package in the app itself**, used for in-app updates. `Drawing/`, the sandboxed
service that draws formulas and diagrams, also has MermaidKit and SwaTex. Don't add
other packages, or link those two into the app. Git runs through `/usr/bin/git`.

There is no backend, database, account system, or runtime service to start. App
content comes from local files, in-memory text, and local git repositories;
preferences and saved comparison definitions live on the user's Mac.

This guide maps ownership and contracts, not every implementation detail. Read the
owning code and tests before editing, and update this guide when those boundaries
change. `project.yml` is authoritative for targets, dependencies, and build settings.

## Requirements

- **macOS 26 (Tahoe)** or later (the app uses Liquid Glass APIs).
- **Xcode 26** / **Swift 6**.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

> The `.xcodeproj` is **generated** and is not committed. Always run
> `xcodegen generate` before building if it is missing or after editing
> `project.yml`.

## Amp orbs

`.agents/setup` installs tools once for the reusable orb snapshot; reruns reuse
installed packages. `.agents/resume` does no installation or authentication.

- **Linux (Debian 12):** setup installs Swift 6.2.4 via Swiftly and its system
  dependencies, plus Python for website checks. New Bash login shells in this
  repository get Swift on `PATH`. No Xcode, AppKit, SwiftUI, or Sparkle is available;
  do not attempt to install Apple's SDKs on Linux. Useful checks are:

  ```bash
  scripts/test-linux.sh
  python3 scripts/check-site.py
  scripts/check-cli-wait.sh
  ```

  `scripts/test-linux.sh` runs the tests that need no Mac (diff, merge, git, syntax, models) from a
  package it assembles in `build/linux-tests`. It is not a substitute for the macOS test suite. There
  is no root SwiftPM manifest, so a bare `swift test` does not run the app's tests.
- **macOS 26+:** start with full Xcode 26+ selected and Homebrew installed. Setup
  installs missing XcodeGen/Python, generates the project, and resolves the Sparkle
  dependency declared in `project.yml` into the `build/` cache used by CI. It does
  not install Xcode, sign releases, or authenticate with Apple.
- The website is static: no npm install, database, env file, or server is required
  for its checks. `tools/og-card/render.mjs` still requires macOS, Chrome, and `sips`.

## Build & run

```bash
# 1. Generate the Xcode project from project.yml
xcodegen generate

# 2a. Open in Xcode and hit Run
open Differentialis.xcodeproj

# 2b. …or build & launch from the command line
xcodebuild -project Differentialis.xcodeproj -scheme Differentialis \
    -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Differentialis.app
```

## Tests

```bash
xcodebuild -project Differentialis.xcodeproj -scheme Differentialis test
```

CI (`.github/workflows/ci.yml`) runs this on a Mac for every push to `main` and every pull
request, so keep the suite green. The Mac job is skipped when `scripts/ci-needs-mac.sh` finds that
a Mac already passed the same files (recorded as a `mac-tested-<key>` artifact), or that a pull
request changes nothing the app is built from; a new file that can't affect the app goes in its `no_mac`. GitHub sometimes has no Mac free and gives the job up after 15
minutes with no step run; `retry-ci.yml` re-runs those, on an Intel Mac every other attempt (to try one: run CI by hand with `intel` on).

A Linux job runs `scripts/test-linux.sh` on every push too. A new test file is included unless the
script's `mac_only` lists it; code in `Diff/`, `Git/`, `Markdown/`, and `Syntax/` must build without Apple's
frameworks, and a test there that needs one goes in `#if canImport(AppKit)`.

Tests use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) with
`@testable import Differentialis`, not XCTest. The `DifferentialisTests` target
includes `Tests/` automatically through XcodeGen.

| Test file | Coverage |
| --- | --- |
| `Tests/DiffTests.swift` | Myers reconstruction/bounded fallback, budget-sized working array, opt-in cancellation (`offMainCancellable` vs `offMain`), character and line diffs, whitespace/case/blank-line matching, format diagnostics, git parsing, diff3 conflicts and line styles, Both in either order, marks on both sides' edits to neighboring lines, simple-conflict word merges (safe and unsafe cases, exact bytes), conflict-marker labels, merge Review Result line numbers and conflict-card highlights (Left vs Right, each against Base, add/add) |
| `Tests/ChangeSliderTests.swift` | Where added and removed blocks land: functions and SwiftUI blocks between siblings, file start and end, blocks that meet, replacements keeping their line pairs, relaxed matching, the patch agreeing with the diff, randomized invariants, bounded time |
| `Tests/WordDiffTests.swift` | Highlights inside a changed line: renamed identifiers, typos, parts of names, numbers, punctuation, whitespace, emoji, scripts without spaces, text filters, ignored case, similarity unaffected, randomized invariants |
| `Tests/MovedLinesTests.swift` | Moved-block detection: unchanged and edited moves (highlights against the original line), re-indented moves and the whitespace option, lines added inside a move, a line removed before an edited one, new code written where a block left (modified row split), in-place rewrites not moves, Ignore Case and text-filter highlights, bounded work on many sharing blocks, randomized invariants, minimum size and trivial lines, unrelated changes left alone, rows/stats/sections unchanged, blocks that swap places, duplicated destinations, NFC vs NFD, ignored blank lines, the size limit |
| `Tests/TextFilterTests.swift` | Text filters: filtered-only differences match and dim, highlights skip filtered text, comment-only lines skipped like blank lines, combining with whitespace/case and overlapping filters, Character offsets with emoji and partial-character matches, the similarity gate and masking with case ignored, invalid/disabled/empty-match filters skipped, built-in patterns and what they must not match, linear time on whitespace runs and the long-line limit, stored-list decoding (built-ins added later, unreadable entries dropped alone) and the compiled-set cache, randomized line-order invariants |
| `Tests/MergeSessionTests.swift` | Merge session state: choices, manual Result edits, unsaved-work tracking, reload, ownership by `Comparison`, undo/redo of Review choices and the saved state they return to, per-load conflict highlights and Show Base highlights added after a load, Resolve All Remaining, Resolve Simple Conflicts, line styles per choice and changing them later, nearby edits, conflict-marker labels, saving in the sources' encoding, noticing an output file changed on disk, noticing a source changed on disk (but not the merge's own save over it), code colors' language and reset on reload |
| `Tests/MergeEncodingTests.swift` | The encoding a merge is saved in: shared encodings and BOMs, sides that differ, empty and ASCII sides, bytes that don't round-trip |
| `Tests/SyntaxMergeTests.swift` | Mergiraf through a stand-in script: finding it, supported file names, arguments and exact output, exit statuses, timeout, large output, the private temporary folder and its removal, and (Mac only) proposals: nothing changes until accepted, Reset from Review, final newlines, choices made before or during a run, reloads |
| `Tests/MergeSyntaxTests.swift` | Merge Review's code colors: languages borrowed between sides, state carried across hunks per side, tokens following each choice, word-level merges, size limit |
| `Tests/TextSearchTests.swift` | Find matching (Character offsets, case, changed-only, unified context, merge Review parts, Show Base's Base column and anchors in it), match stepping, Go to Line rows and UTF-16 line ranges |
| `Tests/OverviewRulerTests.swift` | Change overview ruler math: runs of marks, proportional and minimum-height ticks, bounded merging of overlapping (interleaved) ticks and their drawing order (conflicts on top), viewport from partly visible item frames, grown viewport placement and its drag inverse, strip point → item and fraction, diff (gaps, unified weights) and merge (unresolved vs resolved conflicts, line inside a card, a taller Base column with Show Base) items, merge Review's row split and per-row viewport parts |
| `Tests/MergeNavigationTests.swift` | Merge Next/Previous Change: conflict-first stops, wraparound, fallback to changes, continuing after a resolve, auto-advance after a choice, stepping through nearby edits |
| `Tests/PastedTextTests.swift` | Two-way hunk copying, line correspondence, terminator preservation, UTF-16 ranges, editor decorations and finding the ones on screen |
| `Tests/DiffEditorDrawingTests.swift` | Side-by-side editors painted band by band match the whole text painted at once (culled fills, markers, current change), revealing a far change and syncing a far scroll before the text is laid out, what makes a diff line redraw |
| `Tests/FileEditTests.swift` | Text file encodings that write back byte-for-byte (BOMs, UTF-16/32, Latin-1, lossy decodes refused), which sources are editable, uncertain decodes, Copy Change into a file and Save (encoding, CRLF, permissions, picked links), undo/redo and undo after discard, unwritable folders, unencodable text, changed-on-disk detection and when it needs a notice (Keep Edits, newer changes), finding buffers by source and unsaved files by comparison and folder, typing into a file (no undo step, continuing after a save, stale clean buffers, unencodable text, typed line endings), row-to-hunk lookup and hunk alignment under every line-matching option, telling whether an earlier load is still current (file, permissions, link targets, unsaved edits) |
| `Tests/ComparisonSourcePathTests.swift` | Path bar text per source kind: name and snapshot label, on-disk vs repository path (what Copy Path copies, whether Reveal in Finder shows), tooltip; the folder revealed for a deleted file |
| `Tests/GitComparisonTests.swift` | Real disposable git repos: index/worktree snapshots, merge-base (A…B) comparisons and unrelated histories, full ref names, staged reversions, conflicts and their 3-way merge stages, working layers, numstat line counts, unborn HEAD, SHA-256 empty trees, option-like/unknown/file-named refs, `.gitattributes` eol/smudge filters on snapshot reads and raw-blob fallback, LFS pointer parsing, re-resolving a Working Copy changeset, refresh selection and stale-request rules, file mode changes and their patches, a repository's file system monitor and hooks never running, symlink and submodule (gitlink) entries, history paging from a fixed start and other branches/tags, `%D` decoration labels and lazily read message bodies, file history (`--follow` renames, paging that tiles exactly, deletions, merges, previous-version and two-revision comparisons, where Show File History starts) |
| `Tests/CommitPatchTests.swift` | Whole-commit patches: `git apply` turns the first parent back into the commit (binary files, modes, renames, links, submodules, root and merge commits), diff programs, monitors, and settings the repository configures, uncommitted edits git is made to overlook; export file names |
| `Tests/RepositoryTrustTests.swift` | Programs a repository, its included settings, or a (nested) submodule names: filters and partial-clone downloads that don't run until trusted and stop when a command changes, submodules hidden behind a shared git directory or a moved working tree, programs in a remote's URL, names Swift's text comparison would misread, every file whose change must be noticed, a borrowed git directory, ordinary partial clones and the person's own configuration never asking, remembering trust, what the dialog lists, links that lead downloads or the index outside the git directory, which Git LFS folder each repository uses, downloads that leave the rest of the repository alone, links planted after a folder was first listed, disk formats without reliable status-change times, a team's sharing setting, and stopping a download or filter that keeps starting itself, and git when the app quits |
| `Tests/ReviewMarksTests.swift` | Reviewed marks: cleared by new content and restored by the old, kept across staging and committing the same change (not a partly staged one), rechecking one row, refused for a file changed since the list loaded, deletions/renames/links/layered rows, only marked files read; Next Unreviewed order; Largest Change and Tests First, files grouped by folder, test-file names, working rows' line counts |
| `Tests/CheckpointTests.swift` | Checkpoints: only what changed after one is listed, staging and committing add no rows, moves, links, ignored files, deletions, size limits and skipped files, un-ignored files, sparse checkouts and submodules, overlapping sets, private copies, pruning, a missing base commit, line counts, patches with file modes; the repository isn't written to |
| `Tests/PathBarControlsTests.swift` | Comparison header controls in a narrow pane: symbols without titles are narrower, wrapping never exceeds the width, one row when there's room |
| `Tests/FilesScopeTests.swift` | The Files list's scope titles fit its narrowest width |
| `Tests/SidebarOrderTests.swift` | Sidebar order of open changesets, file histories, and comparisons, and the neighbor selected when ⌘W closes the selected one |
| `Tests/PersistenceStoreTests.swift` | Open-changeset store round trip, offline-entry merge, corrupt-file quarantine, decoding saved and open comparisons written before `sinceMergeBase` |
| `Tests/FolderAndFilterTests.swift` | Folder rows' reviewed marks and Tests First, Package traversal, scan errors (including unreadable subfolders), stable identities, folder list contents, counts, and empty states, ignore patterns and `.gitignore` pruning, folder sort order, symlink rows (link destinations, `--dir-diff` links followed), composed git filters, file properties |
| `Tests/FolderTreeTests.swift` | Folder tree: counts per folder, joined folders, folder order per sort key, collapsing (kept across refreshes, set aside while searching), the selection, arrow keys (also from a file a collapsed folder hides), a file facing a folder, randomized invariants |
| `Tests/RowTableTests.swift` | (Mac only) The folder list's table: only the rows on screen are made, its place and selection kept across changes, row heights, context menu, typing to select, arrow keys, focus |
| `Tests/FolderListingTests.swift` | Folder list updates off the main actor: stale results never shown, a sort kept when the filter changes meanwhile, one request at a time, entries and filters changed meanwhile, folders collapsed meanwhile, re-sorting |
| `Tests/ComparisonModeTests.swift` | View As: modes each detected mode offers, override resolution, session overrides keyed by sources (SVG to binary and back, binary to text or image, image alternatives), the large-file check and its confirmation |
| `Tests/BinarySummaryTests.swift` | Binary comparison: first differing byte across pieces and prefixes, size change and offset wording, formats by leading bytes, binary property lists as sorted XML (damaged lists, keyed archives, lists that expand enormously or nest deeply) |
| `Tests/ImageDiffTests.swift` | Difference renderer: pixel-space, top-left-aligned canvas, hatched size mismatch, mixed DPI, changed-pixel count and tolerance darkening, the memory limit |
| `Tests/PixelDifferenceTests.swift` | Changed-pixel counting over RGBA16 buffers: identical, one pixel per channel, tolerance suppression and threshold mapping, info-bar summary text |
| `Tests/ImageOrientationTests.swift` | EXIF orientation decoding (upright pixels, swapped size, File Properties dimensions, Difference against an upright copy), SVG routed to text |
| `Tests/ImageAlignmentTests.swift` | Split/One-Up shared canvas: fit scale, top-down uncovered rects, rendered alignment and hatch (also at 1:1); 1:1 rendered pixel for pixel, sharp or smooth drawing per scale and for vector images, Two-Up lined up at 1:1, Split with transparent images, the largest of several sizes in a file |
| `Tests/ImageZoomTests.swift` | Fit and 1:1 scale math per screen scale, recentering, zoom limits, when pixels turn sharp, canvas backgrounds |
| `Tests/ImageGeometryTests.swift` | Which pixel is under a point across Fit, 1:1, zoom, pan, screen scales, image sizes, and uneven DPI; which corner the pixel inspector's panel takes; hex colors and per-channel differences |
| `Tests/ShownImageTests.swift` | Damaged files refused, smaller copies of huge images (decoded whole or streamed, the right version of several, original sizes kept, any color copied, empty copies refused) |
| `Tests/PixelSamplerTests.swift` | Pixel inspector on real images: file values, color spaces and agreement with Difference, grayscale, the size limit, the enlarged part at edges, and points checked against what the views draw |
| `Tests/ThemeImportTests.swift` | `.tmTheme` import (including code-color scopes), theme-file `syntax` and `moved` colors, hex colors, observable settings clamping |
| `Tests/ColorblindThemeTests.swift` | Colorblind presets: change colors stay apart under simulated protanopia, deuteranopia, and tritanopia, WCAG AA contrast on canvas, chips, and badges, export/import round trip |
| `Tests/DisplayLineTests.swift` | Display tab expansion to column-aligned stops, Show Invisibles marks (trailing whitespace separately), source-to-display range mapping, per-line endings aligned with `LineDiff.split` |
| `Tests/MarkdownDiffTests.swift` | Rendered Markdown diff: pairing edited blocks, highlights (words, style, links, checkboxes, table cells/rows/columns, code lines), list renumbering, front matter, byte equality, tracked-changes weaving that reduces to either version, excerpts of enormous blocks, column widths, bounded time |
| `Tests/MarkdownMDXTests.swift` | MDX: components, properties, nesting, code and expressions, what stays Markdown, fences and comments, markers, `{r}` fences, depth and time limits, random text |
| `Tests/MarkdownFootnoteTests.swift` | Footnote numbering and order, code left alone, adding a note, alert markers and kinds, time limits |
| `Tests/MarkdownMathTests.swift` | Which `$` start a formula, code and prices left alone, whole-formula marks, which fences are drawings, time limits |
| `Tests/MarkdownDrawingTests.swift` | (Mac only) The drawing service: formulas, diagrams, a crash that leaves the next drawing working, a new process once it has grown, its sandbox, refused sizes, what shows for formulas scrolled back to |
| `Tests/MarkdownDrawingQueueTests.swift` | Order of waiting formulas and diagrams: a diagram after every few formulas, turns given up |
| `Tests/NotebookTests.swift` | Jupyter notebooks: cells, output (streams, errors, pictures and HTML named), reruns, damaged and hostile files |
| `Tests/MarkdownParserTests.swift` | (Mac only) What Foundation's Markdown parser gives for the constructs the preview shows, links that may open, HTML kept as text, deep nesting, the size limit |
| `Tests/LineNumberGutterTests.swift` | Gutter digit count and column width from the widest line number on either side, room for the copy arrows |
| `Tests/SyntaxHighlighterTests.swift` | Language detection (file names, `#!` lines, borrowing the other side's), per-language tokens, multi-line state (block comments, strings and their interpolations, raw strings, here-documents, YAML block scalars, Markdown fences, HTML/XML tags, scripts, and CDATA), code inside Markdown fences and HTML scripts and styles, diffs (hunk counts, merge hunks, mail patches), Character offsets, size limits |
| `Tests/EditorSyntaxTests.swift` | Tokens kept up with edits: the same colors as the diff's, what an edit recolors below it, a keystroke reading only its line, the budget per edit, edits made during a full read, size limits, randomized edits |
| `Tests/EditorColorsTests.swift` | (Mac only) Colors as the editors draw them: never in the text or its undo, following typing and undo, long texts |
| `Tests/CommandLineWaitTests.swift` | `--wait` request parsing and location checks, launcher acknowledgement/status, waiting count, request-to-comparison routing, merge save result |
| `Tests/UnifiedPatchTests.swift` | Unified patch formatter: hunk ranges and grouping, context, no-newline markers, CRLF, git add/delete/rename headers, path quoting, single-hunk export; round trips through `git apply` in a throwaway repository, including randomized edits |
| `Tests/ComparisonPatchTests.swift` | Choosing git vs plain patch headers from comparison sources, exact-byte loading (BOM, CRLF), suggested export file name |
| `Tests/MenuCommandTests.swift` | Menu command routing: ⌘+/⌘−/⌘0 run a view's own zoom (images) or else the code font size, the ⌘= alias follows the current view, repository ⌘R refresh requests and equality |
| `Tests/CommandLineToolStatusTests.swift` | Launcher version marker parsing; installed-copy status (absent, current, outdated, pre-marker, foreign) |
| `Tests/AvailableUpdateTests.swift` | Update banner summary line from Markdown and HTML release notes; Notes button URL fallback order |
| `Tests/FileWatcherTests.swift` | Auto-refresh: event coalescing (quiet period, longest delay) and the thread-safe buffer, path matching (`/private/var`, case, normalization, links followed or not), watched-file fingerprints, folder-event relevance (`.git`, ignore patterns), repository event classification (refs, index, working paths, git bookkeeping ignored, linked worktrees), and a live FSEvents stream |
| `Tests/HorizontalScrollTests.swift` | Wrap Lines off: sideways range from the most-overflowing column, clamping, revealing a span past the edge, keeping the place across a reset until lines report |
| `Tests/SkippedUpdateTests.swift` | Sparkle's skip keys: skipped build and Settings label, clearing, migrating the legacy key, forgetting a skip the app updated past |
| `Tests/FileDropTests.swift` | Window file drops: URLs kept in drop order, incomplete loads, reading only file URLs from a drag pasteboard |

**Add or update tests when changing the diff or merge engines.** Extend the relevant
suite for other behavioral changes; prefer observable results over private helper
details. Git integration tests should use the existing temporary-repository fixture,
never the developer's checkout. Native UI/lifecycle, persistence recovery, CLI
installation, and Sparkle still need targeted manual validation; these suites do
not exercise them end to end.

## Project layout

```
Differentialis/
├── App/          Lifecycle, AppModel routing, focused menu commands, concurrency, CLI installer
├── Diff/         Pure Swift Myers, line/character diff, two-way edits, three-way merge, unified patch
├── Markdown/     Markdown blocks, their diff, and tracked-changes weaving; parsing uses Foundation
├── Syntax/       Pure Swift, dependency-free syntax tokenizer and per-language grammar data
├── Git/          Process runner, git models/parsers, changeset-to-comparison bridge
├── Models/       Comparison sources, pasted document, merge session, JSON stores, Sparkle bridge
├── Features/     Text (including paste/merge), Image, Folder, Repo, Settings, Welcome
├── DesignSystem/ Theme accessors/manager/import, Liquid Glass components, AppKit popover
└── Resources/    Assets.xcassets, Info.plist, bundled differentialis launcher

Drawing/          XPC service that draws formulas and diagrams, in a sandbox; its packages' licenses
Tests/            Swift Testing suites; git tests create real temporary repositories
docs/             User guides (features, shortcuts, command line), development.md, ROADMAP.md (backlog)
site/             Static marketing site (HTML/CSS/JS), screenshots, llms.txt
scripts/          Changelog extraction, DMG packaging, site/README and CLI launcher checks, Linux tests, CI helpers
tools/            Icon generator, social-card renderer, Linux test package
.agents/          Orb setup/resume scripts
.github/workflows/ci.yml        Build + tests on every push to main and every PR
.github/workflows/retry-ci.yml  Re-runs CI runs that never got a Mac
.github/workflows/release.yml   Release DMG, signing/notarization, Sparkle appcast (called by ci.yml)
project.yml       XcodeGen project definition (source of truth for the project)
```

## App lifecycle, navigation, and state

App source paths below are relative to `Differentialis/` unless otherwise noted.

- `App/DifferentialisApp.swift` owns the `@State AppModel` (and the command line
  tool's menu state), injects it into the
  window environment, creates the Settings scene, and initializes
  `ThemeManager.shared` before windows appear. `AppDelegate` forwards Finder / CLI
  open Apple Events to `AppModel.shared`; this is app-wide state, not a separate
  model per comparison window.
- `App/AppModel.swift` is `@MainActor @Observable`. It owns the route (`welcome`,
  `repository`, `comparison(UUID)`, `changeset(UUID)`, `fileHistory(UUID)`), open comparisons,
  changesets, and file histories (`OpenFileHistory`, session-only, never persisted), the active repository/refs, stores, updater, and app-level errors.
  Repository probes resolve the working-tree root before installing repository
  state. Request UUIDs stop older opens from overriding newer navigation.
- `App/RootView.swift` renders a fixed-width sidebar beside a `NavigationStack`.
  This intentionally avoids `NavigationSplitView` squeezing the sidebar out of
  multi-pane layouts. Detail subtrees use `.id(comparison.id)` / `.id(changeset.id)`
  to reset view-local state when selection changes. Its startup task processes
  launch arguments and restores open changesets.
- `App/FileDrop.swift`: files dropped anywhere on the main window go through `AppModel.open(urls:)`
  (the CLI's 1/2/3-item rules). `RootView` owns the `.onDrop` and the dashed highlight
  (`AppModel.isFileDropTargeted`); `DiffTextView` is an AppKit drop target of its own, so it reads
  the `appFileDrop` environment value and hands file drags to the same router rather than pasting
  their paths (text drags still insert text). Settings has no `appFileDrop`, so its editor is unchanged.
  Not covered: a text field being edited (Find, Go to Line, filters; its field editor is a plain
  `NSTextView` that inserts the path) and the toolbar strip, which is outside the hosting view.
- `Models/Comparison.swift` describes one file/text comparison. Modes are text,
  image, folder, merge, binary, and pasted. `Features/ComparisonDetailView.swift`
  dispatches them to feature views. A repository changeset is a **file list plus
  snapshot endpoints**, not a `Comparison`; selecting a file produces one.
- `App/AppCommands.swift` defines `DiffCommandActions`. Active views publish their
  supported actions via `.focusedSceneValue(\.diffCommands, ...)`, and menus use
  `@FocusedValue` to enable commands for the focused scene. The outermost view's value wins, so a view
  that contains a comparison sets its own only on its placeholders. Wire new shortcuts here
  and in `Features/KeyboardShortcutsView.swift`, rather than global key handlers.
  The Edit ▸ Find submenu is replaced (`CommandGroup(replacing: .textEditing)`) so `⌘F`/`⌘G`
  reach views that publish `find`/`findNext`/`findPrevious`. A view hosting a text editor publishes
  `findInTextView` instead (pasted-text editors, merge Result, Settings' ignore patterns), and the
  items go to the first responder's `NSTextFinder` (`TextFinderCommand`), or to the editor named by
  `textFinder`/`jumpToSelection` (merge Result). With neither, the whole Find menu is disabled.
  File ▸ Save (`⌘S`) runs `save` (merge, or a text diff's edited files). `⌘+`/`⌘−`/`⌘0` run `zoomIn`/`zoomOut`/`resetZoom`
  (images) and otherwise size the code font (`ZoomCommand`); `RootView` carries a hidden `⌘=`
  alias (an AppKit view, since a hidden SwiftUI button's shortcut kept running its first action). Refresh inside a changeset, repository, file history, or folder comparison goes through the `changesetRefresh` environment
  (`ChangesetRefreshAction`), so it re-reads the file list, not just the open file.
  File ▸ Close (`CommandGroup(replacing: .saveItem)`) is replaced: `⌘W` (`CloseCommand`) closes
  the routed comparison or changeset through `AppModel.closeCurrentItem()` and selects its sidebar
  neighbor (`SidebarOrder`), closing the window only on Welcome/Repository or when another window
  (Settings, Sparkle) is key, telling them apart by `AppModel.mainWindow`; Close Window is `⇧⌘W`. Keep `SidebarOrder.openItems` in step with the order
  `SidebarView` lists rows in.

Typical flow:

```text
Menus / Welcome / window drop / CLI / Finder
  -> AppModel -> RootView route
      -> ComparisonDetailView -> feature view -> ComparisonSource -> bytes
      -> RepositoryView / ChangesetDetailView
          -> GitRepository -> changed files + GitSide endpoints
          -> makeComparison -> ComparisonDetailView
```

### Comparison sources and loading

`Models/ComparisonSource.swift` is the byte-loading boundary: `.file`, `.symlink`, `.text`,
`.gitBlob`, `.workingCopy`, or `.empty`. `.file` follows a symbolic link (the person picked it);
`.symlink` (folder rows) and `.workingCopy` never do and read a link as its destination path, the
way git stores it. A working-copy submodule folder, and a gitlink in a tree or the index, read as
`Subproject commit <sha>` (see `GitEntry`). The index is represented by `.gitIndex(...)`
using a private sentinel ref inside `.gitBlob`; use the constructor and
`isIndexReference`, not a duplicate magic value. Conflict stages use `:2` / `:3`.

- `.empty` means an **absent side**, not a zero-byte file. Keep that distinction in
  comparisons, image presentation, and `FilePropertiesView`.
- `Comparison.mode(for:_:)` checks folder, then image, then binary, otherwise text. That is the
  **detected** mode; the header's View As menu can override it. `Comparison.viewAsModes(detected:)`
  lists what each mode offers (text offers binary, and a preview when either name is a Markdown file's or a notebook's; binary and image offer text/image/binary;
  folder, merge, and pasted offer nothing) and `resolvedMode(detected:override:)` applies a choice.
  Choices live in `AppModel.modeOverrides` (`Models/ComparisonModeOverrides.swift`) for the whole
  session, keyed by the two sources rather than the `Comparison`, because repository, changeset,
  and folder views build a new `Comparison` on every selection; closing a tab doesn't clear them.
  `ComparisonDetailView` dispatches on the resolved mode and publishes the menu through the
  `comparisonViewAs` environment value (nil for folder/merge/pasted, so it can't leak into nested
  views), which `PathBar` draws after a view's own controls, so the feature views need no wiring.
  Forcing text on a non-text comparison, or the image view on a binary one, with a file over
  `Comparison.largeForcedViewBytes` (8 MB, from a file-system lookup run only for such a forced view;
  git blobs aren't checked) asks before mounting the view; the answer is kept per source pair in
  `ComparisonModeOverrides` so revisiting doesn't ask again.
  Classification can run in a SwiftUI body: `kind` uses extensions and at most a
  4 KB on-disk prefix. Never load a whole file, decode an image, or run git there.
  Unknown git blob types default to text rather than spawning a classification read.
- `loadData` resolves the actual source. `loadText` handles UTF-8 BOM, UTF-16 and
  then Latin-1 fallback (`TextFileEncoding.decode`, which also reports the encoding). Detection
  is best-effort. A merge is saved in the encoding and BOM its sources share (`TextFileEncoding.shared`),
  else as UTF-8 (over an existing file through
  `FileEditStore.replaceContents`, keeping its permissions and a link's target). A text-diff file is editable only when
  `TextFileEncoding.roundTripping` re-encodes its unchanged text to exactly the bytes read.
- Adding a source or mode requires checking exhaustive presentation switches,
  properties/path labels, mode dispatch, opening flows, and tests.

### Refreshing on disk changes

`Models/FileWatcher.swift` watches folders with FSEvents (`DirectoryWatcher.batches`, file-level
events on a private queue) and hands each burst over as one `FileEventBatch` once it has been quiet
for a moment or a longest delay has passed (`EventCoalescer`), so a checkout or build refreshes now
and then rather than per file. A batch the listener hasn't taken yet merges into the next
(`FileEventBatch.deliver`), so a slow reload is followed by one more pass, never a queue. Watched paths must be real paths (`FilePaths.canonical`: FSEvents
reports `/private/var`, not `/var`) and are matched with `FilePaths.key` (case- and
normalization-insensitive). Settings ▸ General ▸ Refresh Automatically is `AutoRefresh.key`
(default on); every watcher checks it.

- File comparisons (text, image, binary, merge) use `.onSourceFilesChange` (`Features/AutoRefresh.swift`):
  it watches each source's file (`ComparisonSource.watchedPath`; none for git blobs, pasted text, or
  an absent side) through its folder, since an atomic save replaces the file, and acts only when a
  `FileFingerprint` really changed (`WatchedFiles`); events for other files in that folder are
  dropped on the FSEvents queue. The action is what ⌘R does, through `changesetRefresh` inside a
  changeset. Reloading the same sources is in place in every file view: the text diff keeps the
  old diff up and keeps it outright when both sides' bytes hash the same (`loadedContent`), so a
  refresh that changed nothing doesn't flash or scroll; images keep zoom and pan; binary keeps its
  verdict up. Unsaved Copy Change edits are never reloaded over: the load reads a dirty side's
  `FileEditStore` buffer, not the file. Every load checks (off-main) whether a dirty side's file
  changed on disk underneath, finding the buffers by source (`FileEditStore.buffers(for:)`), since an
  option change clears the loaded sides first, and the text diff then shows a banner whose Reload from Disk… is ⌘R's
  save-or-discard prompt (Keep Edits remembers the fingerprint it dismissed on the file's buffer,
  `FileEditStore.keepEdits`, so it outlives the view). A clean buffer whose
  file changed is dropped with its undo steps before the load, so redo can't bring old text back.
- A merge never discards work on its own: `MergeSession.sourcesChangedOnDisk` compares the sources
  with the fingerprints its last load took (a save over a source retakes that one). With unsaved
  work `MergeView` shows a Reload banner (through `confirmDiscardingChanges`); otherwise it reloads,
  also after a failed load. Ignore retakes the fingerprints (`acknowledgeSourceChanges`). It also
  checks when the view comes back, since a merge isn't watched while out of view.
- `FolderComparisonView` watches both roots and rescans in place (`scan(inPlace:)`), skipping events
  the scan would leave out (`FolderWatch`: `.git`, ignore patterns, and what the last scan hid
  because git ignores it on that side, from one `GitIgnoredPaths.load` per side when the watch
  starts), matching off the main actor. The Refresh it publishes rescans in place too, and
  bumps `changesetRevision` right away so the open file reloads even with automatic refresh off and
  without waiting for the scan. The open file's ⌘R comes here through `changesetRefresh`, but a change
  to it on disk only reloads it (`ChangesetRefreshAction.coversDiskChanges`): the folders are watched
  already. A save does ask for the rescan, since the watch is off without automatic refresh and misses
  link targets outside the folders.
- `RepositoryView` watches the working tree and git directory (`RepositoryWatch`, read from `.git`
  without running git, including linked worktrees) and sets `filesWatchedByAncestor` so its diffs
  don't watch too. `RepositoryDiskChange` sorts events: refs/HEAD/config (or lost events) run the
  full ⌘R refresh; the index or working files reload Changed Files (in that mode only), bumping the
  diff's revision only for the index, the shown file, or a change to its row. Events are sorted off
  the main actor, and a working-files-only pass waits a second before the next, so a build writing
  into the tree doesn't run `git status` back to back. Objects, logs, locks, `FETCH_HEAD`, other
  worktrees', and submodules' git directories are ignored. git runs with optional locks off, so the
  app's own `git status` never rewrites the index and retriggers itself.
- Each watcher handles one batch at a time and awaits its reload, so changes arriving meanwhile merge
  into the next pass instead of cancelling a running one.

### Concurrency rules

`App/Concurrency.swift` provides `await offMain { ... }`, backed by
`Task.detached(priority: .userInitiated)`, and `offMainCancellable`, which forwards the caller's
cancellation and lets diffs inside stop early (for work whose result is dropped on cancel). Capture inputs, do blocking work there,
then assign view/model state back on the caller's actor. Merely wrapping synchronous
git or diff work in `Task { ... }` does **not** move it off the main actor.

- Git, large file reads, folder scans, diff computation, and pixel-difference
  rendering must not block UI updates. `Process.waitUntilExit` also pumps the run
  loop: invoking it during SwiftUI layout has caused re-entrant layout crashes.
- Preserve cancellation checks **and** input keys/request tokens after awaits.
  Detached work can finish after its caller is cancelled; discard stale results.
- `Unchecked<Value>` is an explicit `@unchecked Sendable` bridge for values such
  as `NSImage`; only use it when concurrent mutation cannot occur.
- AppKit UI stays on the main actor. The privileged CLI installer intentionally
  runs `NSAppleScript` there; it is not a template for background git execution.

## Diff, editing, and merge contracts

`Diff/` contains the dependency-free computation layer. Keep SwiftUI/AppKit out.

- `MyersDiff.swift`: generic `myersDiff` emits indexed equal/delete/insert edits.
  Common prefix/suffix trimming and a bounded edit-distance search prevent runaway
  memory on unrelated inputs. An over-budget span is split at elements that occur exactly once on
  each side (patience anchors, `uniqueAnchors`), each part searched on its own to a bounded
  depth, from a shared allowance (a rewritten file can have hundreds of hopeless parts); a part with none becomes a valid, non-minimal block replacement. Do not remove
  this safety fallback for prettier diffs. Inside
  `DiffCancellation.$enabled.withValue(true)` (what `offMainCancellable` sets up) a cancelled task
  makes it stop the same way; that result is unreliable and must be discarded. It is opt-in
  because most diffs (a merge load) must finish even when the view that started them goes away.
- `ChangeSlider.swift` is a pass over that edit script, shared by `LineDiff.rows` and `UnifiedPatch`
  so an exact diff and its patch agree: a block of only additions or only removals slides past identical
  lines to join a block it can meet, or else to edges with the least indentation and a blank
  line (or a skipped one), not starting with a closer (`}`, `end`, `#endif`). It compares whole displayed lines by bytes, not match keys, and never puts new lines right in
  front of a replacement (rows pair from the top). The number of unchanged lines never changes.
  `ThreeWayMerge`'s own alignment doesn't use it. The scoring is original: git's is GPL-2.0, so
  don't port it.
- `WordDiff.swift` picks a modified row's highlights: whole changed words (`Token`s), and only the
  changed letters of a word that is mostly the same. Text filter matches are passed in, so they
  split words. Its tokens aren't `ThreeWayMerge.tokens`, which decide what merges.
  `CharDiff.swift` pairs those with a similarity by characters (what decides modified vs. replaced,
  so keep it apart from highlighting), with a long-line guard. `LineDiff.swift` builds aligned `DiffRow`s, stats, and collapsible
  `DiffDocument` sections. Similar delete/insert pairs become modified rows;
  unrelated pairs remain deletions/insertions. `LineMatchOptions` (whitespace policy,
  ignore case, ignore blank lines, text filters) changes comparison keys, not the displayed source text.
  Text filters (`Diff/TextFilter.swift`) are named regexes stored as JSON under
  `TextFilter.storageKey` (built-ins merged in by `TextFilter.decode`, edited in Settings ▸ Text
  Filters and toggled from `LineMatchingMenu`); `TextFilterSet` holds the enabled, compiled ones.
  Their matches are removed from each line before the whitespace/case key, subtracted from a
  modified row's highlights and from the modified-vs-replaced similarity gate, and a non-blank line
  they leave blank is skipped like an ignored blank line (`LineMatchOptions.ignoresLine`, which
  `LineDiff.rows` uses too) even with Ignore Blank Lines off. Matches widen to whole `Character`s;
  lines over `TextFilterSet.maxLineLength` aren't filtered. Keep built-in patterns narrow (they
  must not eat real code) and anchor whitespace runs with `(?<!\s)` so long runs stay linear.
  Settings edits a custom filter's name and pattern as a draft, committed on Return or focus loss,
  because every stored change re-diffs the open comparisons.
  With blank lines ignored, Myers aligns only the non-blank lines and blank lines are woven back
  in as `.equal` rows (one-sided when unmatched). Equal rows whose sides differ, or that have
  only one side, carry `isIgnored`; they never count as changes or hunks, and views draw them
  dimmed rather than hiding them.
- Line and character equality in the engines is **by UTF-8 bytes** (`ExactText`, `ExactCharacter`,
  `String.hasSameBytes(as:)` in `DiffModels.swift`), never `String ==`, which calls NFC and NFD
  text equal although git and patches see a change. Code that decides whether text changed
  (Paste Text's analysis key, Copy Change, editor text adoption) must use the same rule, or a
  change the diff shows can't be copied or redrawn. `DiffDocument` gaps keep three context lines
  only next to a change: none above a gap at the start of the file or below one at the end.
- `MovedLines.swift` is a pass over `LineDiff.rows` output (`LineDiff.document(detectMoves:)`,
  the Highlight Moved Lines setting `MovedLines.storageKey`, default on) that finds runs of changed
  lines reappearing in another change (a run between two unchanged rows; both ends in one run are an
  in-place edit, never a move). Rows keep their order and line numbers, and deleted/inserted rows
  their kind, gaining `DiffRow.move` plus highlights against the paired line (case-folded
  with Ignore Case, filter matches subtracted). A `.modified` row whose side moved is split into the
  deletion and insertion it really is, so stats can shift from ~ to −/+; hunks and patches don't
  change. Lines match by key with edge whitespace ignored; a move needs 3+ non-blank paired lines,
  at least half (and 2+) unchanged, and 20+ letters/digits in its unchanged lines. Changed lines pair
  only when alike (`pairSimilarity`), up to `maximumGap` unpaired lines sit inside a move, and a few
  rounds find blocks that swapped places. Work is bounded (`maximumLines`; `workBudget` for Myers,
  with block pairs cut to the stretch their shared lines span; `pairingWindow`, and only the ends
  of a long rewritten stretch, for edited-line pairing), since the load runs in a detached task that
  isn't cancelled with the view. It depends on `LineDiff`'s anchors: a line both ends share (a
  closing brace) stays an unchanged row. Views tint moved lines `Theme.moved` and label each end's
  first line (`MovedBlockBadge`, which jumps through `revealMovedLines`): in the split layout on
  the row's empty half, in unified on a strip above the line, so it never covers code. Edit's diff
  and Paste Text's editors are made without moves (their editors can't show one).
- `LineDiff.split` recognizes LF/CRLF/CR, drops the phantom segment after a final
  newline, and represents empty input as one empty line. Content equality therefore
  does not imply byte equality: `textFormatDifferences` in `Diff/TextFormat.swift`
  separately reports terminator/final-newline differences.
- Coordinate systems matter: row line numbers are **1-based**; `TextHunk` ranges
  are **0-based, half-open line ranges**; character highlights use Swift `Character`
  offsets; `NSTextView`/`NSRange` use **UTF-16**. Convert through
  `TwoWayMerge.utf16Ranges`; test emoji and combining characters.
- `TwoWayMerge.swift` groups changed rows, maps lines for synchronized scrolling,
  and copies a hunk in either direction. Untouched terminators remain exact;
  inserted lines use the target's dominant ending (source fallback if none), and
  the target's final-newline state is preserved subject to an empty last line.
- `UnifiedPatch.swift` formats `---`/`+++`/`@@` patches from the two texts directly, not from
  `DiffRow`s: it re-diffs exactly (ignoring `LineMatchOptions`), splits on LF only so CRs stay in
  their lines, and keeps a UTF-8 BOM (`UnifiedPatch.text(from:)`), because any normalization would
  make the patch fail to apply. `Models/ComparisonPatch.swift` picks a git header (`a/`/`b/`
  repository-relative paths, `/dev/null` plus `new file`/`deleted file` for an absent side,
  `rename from`/`to`) when both sides come from one repository, else a plain header. It fills in
  each side's file mode (`GitRepository.entry` / `workingCopyMode`), so an executable or link stays
  one; a file that became a link is a deletion plus an addition, as in `git diff`. `isEmpty` runs no git, so it
  ignores modes. `ComparisonDetailView` looks both up (`FileModeStatus`, off-main, again on each refresh) and
  shows `FileModeBanner` above a text, image, or binary view when they differ; the text diff reads the same status to offer a
  patch for a change of mode alone. A view that reloads its own files calls `fileModeStatus?.refresh()`.
  `Tests/UnifiedPatchTests.swift` round-trips patches through `git apply`; keep it passing.
- `ThreeWayMerge.swift` merges base/left/right, deduplicates identical edits, and
  allows compatible adjacent edits without falsely conflicting. Same-length multi-line
  replacements are split into one-line changes so a shared edit can sit next to a one-sided one,
  but each keeps its whole `block`: an insertion from the other side strictly inside that block is
  a conflict, while one at its edge merges. Content hunks and
  `MergeLineStyleDecision` are separate: two conflicting format edits also require
  resolution. `mergedText` emits git-style markers for unresolved content; never
  silently save just the chosen/left side of an unresolved conflict. User source
  choices go through `MergeSession.resolve(hunk:as:)`, which calls `MergeHunk.choose`;
  choosing Base records `.takeBase`, never `.unchanged`, which `MergeView` renders
  as plain context with no source menu. Both comes in two orders: `.takeBoth` (Left then Right, also
  what a shared edit records) and `.takeBothRightFirst`; either takes identical sides once.
  `mergedText`'s conflict markers carry `MergeSession.markerLabels`, made from
  `ComparisonSource.conflictMarkerName` (git stages: Ours/Theirs) by
  `ThreeWayMerge.conflictMarkerLabels`, which keeps each one line and tells equal names apart.
  `ThreeWayMerge.resultLines` numbers Review lines as `mergedText` (markers included) lays them
  out, so they match Result and Go to Line; Review hides them while `resultDirty`.
  `ThreeWayMerge.conflictHighlights` aligns a conflict's Left and Right with `LineDiff.rows` and is
  computed once per load (off-main, by hunk id), since a resolved hunk no longer says it was a
  conflict but undo can bring the card back. With `againstBase` it also carries Left and Right
  against Base and the Base characters either side changed (`leftFromBase`/`rightFromBase`/`base`;
  none for an empty Base, add/add) for Show Base (`MergeNavigation.showBaseKey`, default off; the
  Review header and View ▸ Resolve Conflict): a Base column between Left and Right whose sides then
  highlight against it. Those cost two more diffs per conflict, so `load()` computes them only while
  the setting is on, and `MergeSession.loadBaseHighlights()` adds them off-main when it's turned on
  later (for every hunk in `conflictIDs`, the load's conflicts, resolved or not). Review's Find,
  line positions, and overview ruler take the same `showBase` (`MergeSearchPart.base`), so they
  count the lines the cards actually draw.
  A conflict whose three sides have the same number of lines carries `MergeHunk.autoMerged` when
  `ThreeWayMerge.simpleMerge` can merge every line by words (`tokens`: word runs, whitespace runs,
  single punctuation): each side's unsplit token edits must be separated from the other side's by
  an untouched token, or be identical, and neither side may match a base line at another index
  (a deleted-and-added line keeps the count but would pair the wrong lines). It is only offered: `.autoMerged` is applied by the card's
  Auto-Merge, the ↻ menu, or `MergeSession.resolveSimpleConflicts()` (one undo step, Review only),
  never on load, and isn't in `MergeResolution.choices` (no ⌃⌘ key, not a Resolve All source).
  Left and Right edits that `compatibleHunks` merges with no unchanged line between them (git would
  report a conflict) share a `MergeHunk.nearbyPlace` number, given once per merge: a note on their
  cards and a header count that steps through the places. They are never conflicts (saving and `--wait`'s status
  ignore them), and `MergeSession.resolve` clears a place once the person
  chooses there, also when they pick what was already taken.
- `Models/SyntaxMerge.swift` runs [Mergiraf](https://mergiraf.org) when it is installed (PATH, then the
  usual package folders) and lists the file's language. It is GPLv3: only ever run it as a separate
  process on temporary copies, never bundle or link it. `MergeSession.trySyntaxMerge()` returns a
  `SyntaxMergeProposal` made from the loaded sources (not the Review choices) and changes nothing;
  any choice or reload since outdates it. `accept` makes it the Result as a hand edit, so Reset from
  Review undoes it. It is offered only with
  conflicts open and no hand edits.

- `OverviewRuler.swift` is the change overview ruler's position math, in *units* (about one per
  drawn line: a collapsed gap is one, a unified modified row two, a merge card its lines plus
  header and buttons), not pixels, because wrapped rows in a lazy list have no known height. Every
  list item carries a UUID `.id` (the folded gap bar included) and reports its frame in the scroll
  view through `overviewItem`, so the viewport box covers just the on-screen part of a tall item.
  A grown (minimum-height) box is placed by scroll progress, and `dragTarget` is its exact inverse,
  so a drag reaches both ends of the list. Clicks and drags scroll with `ScrollViewProxy`; in merge
  Review they scroll to a `MergeLineID` inside a long card. Merge Review splits a long unchanged
  stretch or resolved card into rows of `MergeReviewLayout.chunkLines` lines (conflict cards stay
  one row), so the lazy stack lays out only nearby lines; each row reports the units of its hunk's
  ruler item it covers, and Find and the ruler scroll to the line's row
  (`MergeReviewLayout.rowID`) before the line. `OverviewViewport` folds the frame
  reports into `visible` once per main-loop turn, and only the ruler reads it, so scrolling doesn't
  re-render the list. The diff's ruler is rebuilt off-main on each load, gap toggle, and layout switch.

- `DisplayLine.swift` is how a diff line is **drawn**, never what it is: tabs expand to the Tab
  Width setting's column stops and, with Show Invisibles, spaces/tabs become `·`/`→` marks. It maps
  source Character offsets (highlights, tokens, Find) to display offsets; `highlightedLine` applies
  it, so copy actions keep reading `DiffRow` text. `LineEnding.endings(in:)` gives one ending per
  `LineDiff.split` line for the badges. `ThemeManager.tabWidth`/`showInvisibles` hold both settings;
  AppKit editors take tab stops from `NSTextView.applyTabWidth` and `DiffTextView` draws its marks
  over the text rather than changing it.

- **Wrap Lines** (`ThemeManager.wrapLines`, default on, View ▸ Wrap Lines `⌥⌘L`). The SwiftUI line
  lists (diff rows, merge Review) lay each line out through `codeLineLayout`
  (`Features/Text/HorizontalScroll.swift`): wrapping, at the column's width; unwrapped, at full
  length, shifted by the list's one `HorizontalScroll` offset and clipped, so split halves and rows
  stay aligned. `horizontalLineScrolling` gives a list that offset, `HorizontalScrollArea` (a local
  scroll-wheel monitor for sideways swipes and Shift-scroll over the list, which the vertical
  `ScrollView` would drop) and `HorizontalScrollBar`. Widths are learned from laid-out lines per
  column kind (a lazy list measures nothing else); `reset` bumps a generation so on-screen lines
  report again after a font, tab, invisibles, or content change. Find, Next/Previous Change, and
  Go to Line scroll sideways to their target (`HorizontalScroll.reveal`, estimated from the
  monospaced advance). AppKit editors use
  `NSTextView.setWrapsLines` (horizontal scroller, `DiffTextView` kept at least pane-wide), and
  the paste editors sync their sideways scroll too.

### Syntax highlighting

`Syntax/` is a dependency-free tokenizer, kept free of SwiftUI/AppKit like `Diff/`.
`SyntaxHighlighter` runs a per-line state machine (block comments, multi-line strings with their
`\(…)`/`${…}` interpolation depth, shell here-documents, YAML block scalars, Markdown fences, and
a diff's hunks carry across lines) driven by `SyntaxGrammar` data in `SyntaxGrammars.swift`; add a
language there plus an extension in `SyntaxLanguage`. What word lists and string rules can't express
is in `SyntaxLineLexers.swift`: whole-line lexers for HTML/XML and CSS/SCSS, and single-language
constructs (Rust lifetimes, Ruby symbols and `%w[]`, TOML keys, Dockerfile instructions, makefile
rules). `SyntaxEmbedding.swift` has the code inside a document (`EmbeddedSyntax`: Markdown fences by
their info string, HTML `<script>`/`<style>` by `type`/`lang`), which runs its own grammar and state
within the outer one's (a Markdown fence inside a Markdown fence embeds nothing, so nesting is bounded),
and the diff/patch lexer, which counts hunk lines to tell a removed `-- x` from a `--- file` header.
Each side's language comes from its file name, then its `#!` line, then the other side
(`SyntaxLanguage.forSides`). Tokens are **Character** offsets, the same
coordinates as `DiffRow` highlights, and lines are split by `LineDiff.split` so token arrays index
by row line number. `TextComparisonView` tokenizes both sides inside its off-main load (skipped while highlighting is
off; `tokenizeIfNeeded` makes them if it's turned on over a shown diff); texts over
`maxTextLength` and lines over `maxLineLength` stay plain. Colors come from
`ColorTheme.resolvedSyntax` (`DesignSystem/SyntaxPalette.swift`), and the Settings toggle is
`ThemeManager.syntaxHighlighting`. Merge Review takes its tokens from `MergeSyntax`, which tokenizes each
side whole and hands them out by hunk (an unchanged line follows the side whose edits above recolored
it); `MergeSession.loadSyntax()` makes them once per load, off-main after it. Conflict cards, which
aren't lazy, go without colors past `maxColoredCardLines`.
The editors (merge Result, the text diff's Edit) color themselves when given `codeColors`; Paste Text and
Settings' ignore patterns pass none. `DiffTextView` keeps an `EditorSyntax`, which follows each edit by re-reading
the lines it touched and those below whose carried-over state changed, and hands colors to TextKit as it draws
(`layoutManager(_:shouldUseTemporaryAttributes:…)`): never put them in the text storage, where they'd cost layout,
or set them as temporary attributes, which is slow over a whole file. An edit that would recolor more than
`editBudget` leaves the rest to a full read off the main actor, and edits made meanwhile are applied to its result.

### Markdown preview

`MarkdownParser` turns Foundation's `AttributedString(markdown:)` runs into a flat list of
`MarkdownBlock`s, each with the quotes and list items around it; Foundation on Linux has no Markdown
parser, so that file is Mac only and everything after it builds on both. `MarkdownDiff` aligns blocks by
`key` (what a reader sees, by bytes; list numbers left out), pairs edited ones by shared words, and
gives `MarkdownMarks` in **Character** offsets into a block's text. `MarkdownWoven` writes a changed
pair as one block for tracked changes in Unified. Line-matching options don't apply here.

Passes over the source run before Foundation's parser, since it knows only plain GitHub Markdown:
`MarkdownMDX` (by file name) takes out components and code, and `MarkdownFootnotes` takes out footnotes.
Each leaves random markers behind (`MarkdownMarkers`), and its `restore` turns them back into blocks, so
lists and link definitions still work around them; a marker that lands in code or HTML turns back into its
source. `MarkdownFence` tells a pass which lines are code. A preview that says nothing changed when
something did is the worst failure here: whatever isn't shown (`NotebookOutput.fingerprint`, a cut
component) must still count as a change. `MarkdownAlert` is read off a quote's first paragraph. `Notebook` reads
`.ipynb` cells, and its Markdown cells go through the same parser. All but the parser itself build and are
tested on Linux. New passes need a time test on text built to be slow (see `MarkdownMDXTests`).

A document is untrusted: the preview never uses a web view, evaluates MDX or a notebook's code, runs HTML, or downloads anything, and only
`MarkdownLink.openable` links (web and mail) can be clicked. Keep it so. Foundation's parser is slow on
large files and can't be cancelled, hence `MarkdownParser.maximumBytes`, and may recurse, hence
`isTooDeep` and a thread with a large stack; a link whose text shows another site's address can't be
clicked (`isMisleading`). Blocks are laid out whole, hence
`MarkdownExcerpt`.

Pictures come from the document's own version (`MarkdownPicture`): git objects without filters or
downloads, or files through `ContainedFile`, which opens folder by folder, follows no link, and stops at a
nested repository. Paths are bytes there (`PicturePath`), never split as Swift text: a slash beside a joining
mark is another `Character`, but the system still sees a slash. Both sides name a picture by its SHA-256,
part of the block's `key`, so a replaced one is a change; one that wasn't read gets an `id` the other side
can't have. `MarkdownPictureFile` checks the format and pixel count from the header before anything decodes.

Formulas (`MarkdownMath`, a pass like the others; not in MDX, where `$` is JavaScript's) and `mermaid` fences
are drawn by the `Drawing/` service, never in the app: the packages crash on some broken input. The service
has no access to the user's files or the network, refuses to run without its sandbox, and ends itself past
`DrawingLimits`' time or memory (counted per drawing). The app ends it between drawings once it holds
`restartMemory`. `MarkdownDrawings` asks for one at a time, letting a diagram through after every few formulas
(`MarkdownDrawingQueue`), remembers what broke it, and takes back plain pixels, whose size it checks. What
can't be drawn shows its source. A formula is marked whole when any of it changed. When updating either
package, read the changes, pin the new commit in `project.yml`, and update `Drawing/Licenses.txt`. The release
signs the service with `Drawing.entitlements`, and stops if they are missing.

### Feature owners

| Feature | Owning code and responsibilities |
| --- | --- |
| Text diff | `Features/Text/TextComparisonView.swift`: async load (diff and syntax tokens off-main), line-matching options (whitespace, case, blank lines, text filters; `LineMatchingMenu`, with the list in `Features/Settings/TextFiltersSettings.swift`), split/unified layout, gaps, navigation, format diagnostics, Find and Go to Line (`FindBar.swift`, matching in `Diff/TextSearch.swift`); `DiffRowView.swift` renders highlighted rows (syntax foregrounds under change backgrounds; each line is an equatable `DiffLineText`, so pass it whatever changes its look, except theme settings, which it reads itself); `OverviewRulerView.swift` draws the change overview ruler (also in merge Review) |
| Markdown preview | `Features/Markdown/MarkdownPreviewView.swift`: load, split/unified rows, the three `MarkdownPreviewStyle`s (how changes are marked) and `MarkdownPreviewLayout`s (how code, alerts, and components are drawn); `MarkdownBlockView.swift`: one block as styled text; `MarkdownTableLayout.swift`; see Markdown preview below |
| Pasted text | `PastedTextComparisonView.swift`: live analysis with typing debounce, editor/diff/preview presentations, hunk actions; `PastedTextAnalysis.swift` shapes rows into UTF-16 decorations and scroll mappings |
| Native editors | `DiffTextEditor.swift`: TextKit 1 `NSTextView`, line-number ruler, SwiftUI representable, `PastedTextEditorController` for edits/scroll synchronization/shared undo; `FileTextEditPane.swift`: a file diff's Edit presentation |
| Three-way merge | `MergeView.swift`: Review and editable Result (`PlainCodeEditor.swift`), hunk choices, format resolution, conflict navigation (`Diff/MergeNavigation.swift`), syntax-aware proposals (`SyntaxMergeProposalView.swift`), save warnings and atomic save in the sources' shared encoding |
| Images | `Features/Image/ImageComparisonView.swift`: Two-Up, One-Up/blink, Split, Difference; `ImageSupport.swift`: `ImageDecoder` (orientation-aware upright decoding), shared zoom/pan gestures, canvas background, difference renderer (16-bit per-channel deltas in the pair's shared RGB space, sRGB for grays, or else Display P3, top-left-aligned canvas, hatched size mismatch) and `AlignedCanvasLayout`/`AlignedImageLayer`, the same canvas for Split and One-Up; `ImageZoom.swift`: `ZoomPanState` (scale relative to Fit or to actual pixels), the sharp-pixel threshold, and canvas background choices; `ImageGeometry.swift`: `AlignedCanvasLayout` and `ImagePlacement`, which maps a point in a pane to an image pixel; `PixelInspectorView.swift`, `PixelSampler.swift`, `PixelColor.swift`: the pixel inspector; `ShownImage.swift`: the smaller copies of huge images; `MemoryNeed.swift`: the message and memory bar for a pair over the limit; `PixelDifference.swift`: the per-pixel change test, tolerance threshold, and changed-pixel stats the renderer and Difference's info bar share |
| Folders | `Features/Folder/FolderScanner.swift`: inventory and byte comparison; `FolderList.swift`: filtering (works out the visible rows, counts, and empty state once per change) and which folders are collapsed; `FolderListing.swift`: runs that off the main actor and drops stale results; `FolderTree.swift`: the tree's rows; `FolderFileRow.swift`: the list's rows, a file's reviewed mark and context menu; `FolderComparisonView.swift`: issues, selection, embedded file comparison |
| Git | `Features/Repo/RepositoryView.swift`: history/working changes, scope switch, conflict banner, commit context menu; `CommitPatchActions.swift`: a commit's Copy / Export as Patch; `GitFileRow.swift`: shared file row and file context menu; `GitChangesetView.swift` and `ChangesetDetailView.swift`: file lists/detail; `CustomComparisonPopover.swift`: endpoint selection; `GitFileFilterBar.swift`: shared path/type/status filtering; `FileHistoryView.swift`: one file's revisions (Show File History), previous-version and two-revision diffs |
| Metadata/binary | `Features/FilePropertiesView.swift`: async metadata comparison for sources; `BinaryComparisonView.swift`: non-text fallback, with its reading and wording in `Models/BinarySummary.swift` (both sides read in step, once) and `Models/BinaryFormat.swift` (magic bytes); Contents shows two binary property lists through `PropertyListText` in `TextComparisonView`, whose `TextRendition` names the real files (new text from the same files reloads in place), keeps ⌘R with the binary view, and turns patches off |
| View As | `Features/ComparisonViewAsMenu.swift`: header menu and its `comparisonViewAs` environment value; `Models/ComparisonModeOverrides.swift`: session choices by source pair; `ComparisonDetailView.swift`: dispatch on the resolved mode, large-file prompt |

Important feature invariants:

- `PastedTextDocument` is a reference type retained by `Comparison`, so its text
  survives detail-view teardown when navigating away. It is not persisted across
  launches. Programmatic edits should go through `PastedTextEditorController` while
  editors are mounted to preserve undo, caret, and scroll; its shared undo manager
  must not outlive its text views.
- `MergeSession` is a reference type retained by `Comparison` for `.merge`, holding
  the hunk and line-style choices, Result text, and Review/Result tab, so a merge
  survives detail-view teardown; `MergeView` loads only when `needsLoad`. It is not
  persisted across launches. `hasUnsavedChanges` is set by any choice, Result edit,
  or Reset from Review, and cleared by a load or successful save. Refresh and Close
  ask before discarding it (`confirmDiscardingChanges`); Quit asks in
  `AppDelegate.applicationShouldTerminate`.
- In `MergeSession`, manually edited `resultText` is authoritative (`resultDirty`).
  Hunk/format changes do not regenerate dirty output; “Reset from Review” explicitly
  does. Refresh reloads the sources and resets edits. Saving warns about remaining
  conflict marker fragments; an unresolved line-style choice blocks saving, edited
  or not, until reviewed. Save rewrites every terminator to the chosen line ending
  (`ThreeWayMerge.normalizingLineEndings`), so typed or pasted lines can't mix styles.
- Review choices (`resolve`, `resolveLineStyle`) register undo on `MergeSession.undoManager`,
  which `MergeView` sets to the window's undo manager and clears (with its actions) on disappear,
  because that manager is shared by every sidebar item and holds the session unowned. `load()`
  drops the history before reading, so a failed reload can't be changed behind its error. Undoing
  restores only Review state, never a hand-edited Result; Reset from Review is not on this stack.
  A choice that changes nothing registers no step, and context (`.unchanged`) takes no choice.
  Each state carries an id, so undoing to the loaded or saved state clears `hasUnsavedChanges`
  (unless the Result has hand edits).
  `resolveAllRemaining(as:)` (the header's Resolve All, shown in Review only) is one step for every
  open conflict; Left, Right, and Base also settle the line-ending conflict (`lineStyle(for:)`),
  either Both doesn't. View ▸ Resolve Conflict (`⌃⌘1`…`⌃⌘5`, `DiffCommandActions.chooseMergeSource`)
  acts in Review on the stop `⌘]`/`⌘[` last moved to (before any, the first unresolved conflict)
  and scrolls to it; with Advance to Next Conflict After Choosing (`MergeNavigation.autoAdvanceKey`),
  resolving a conflict moves on (`nextConflict(afterChoiceAt:)`). The header's line-ending menu
  changes the output style at any time via `resolveLineStyle`; while it conflicts, it offers only
  whole source styles.
- File text diffs edit files through `Models/FileEditStore.swift`, owned by `AppModel` (`fileEdits`)
  and keyed by the resolved file a save writes, so unsaved edits survive view teardown and show
  wherever that file is compared. Only `.file` and regular-file `.workingCopy` sides are editable
  (`FileEditStore.load` returns `SideEditing`); git blobs, the index, `.empty`, links, unwritable
  files, and encodings that don't round-trip are read-only with a reason, and `.text` (Paste Text's
  Diff) has no editing at all. `TextComparisonView` copies a hunk with `TwoWayMerge.apply` into the
  store (undo on the window's undo manager, cleared on disappear or when the sources change), and
  `LoadKey.edits` reloads the diff in place. A load that differs only in options or presentation
  reuses the sides last read (`ReadSides`) while both are still current (`FileEditStore.isCurrent`,
  by `SideStamp`), without reading files or running git; otherwise it reads both, so a new file is
  never diffed against an old git side. Refresh and disk changes pass `load(rereading: true)`. Save (`FileEditStore.save`) re-encodes in the file's
  `TextFileEncoding` and swaps the file in with `replaceItemAt` (permissions kept; it's a new
  inode, so hard links aren't), and asks first if its fingerprint changed (`saveInteractively` in
  `FileEditPrompts.swift`). A side whose decode was a guess (`TextFileEncoding.isUncertain`: the
  Latin-1 fallback, a decode that doesn't re-encode to its bytes, NULs in the text) is neither
  copied into nor from. Undo steps belong to the buffer they were made on and do nothing once it's discarded or
  replaced. Closing a comparison or a working-copy changeset asks about (and Don't Save drops)
  only unsaved files no other open tab or the open repository still shows (`unsavedFilesOnlyIn`);
  the diff's Refresh asks too, and Quit offers Save and Quit.
- A file text diff's **Edit** presentation (toolbar Diff / Edit switch, offered when both sides
  exist and one is an editable file) swaps the rows for `FileTextEditPane`: two `DiffTextEditor`s
  sharing a `PastedTextEditorController`, a read-only side (`isEditable = false`) for a snapshot.
  Editors show `FileEditStore.buffer(showing:)`'s text, else the side as loaded, and typing goes to
  `FileEditStore.type(_:into:)`, which registers no window undo step (the editors' own undo manager
  holds typing and Copy Change, which goes through `replaceText`). Entering Edit clears the
  window's Copy Change steps (they'd restore a whole file over typing); leaving it drops the
  editors' steps with their views. `LoadKey.editing` makes each load also build the editors'
  `PastedTextAnalysis` from the diff's own rows (skipping syntax tokens). A load after typing
  (`FileEditStore.typingRevision`) waits 150 ms for keystrokes to settle and keeps the read-only
  sides it already has instead of re-running git; a changeset refresh reloads in place so the
  editors stay up. A side that showed edits since discarded refuses typing until its reload lands,
  and a file compared with itself is typed into on A only. `DiffTextView.typedLineEnding`
  gives Return and pasted or dropped text the file's dominant ending; `canInsert` refuses text the
  file's encoding can't hold.
- `PlainCodeEditor` is a TextKit 1 `DiffTextView` (also for Settings' ignore patterns);
  `showsLineNumbers` adds the paste editors' `LineNumberRulerView`.
- Editable code views (`DiffTextEditor`, the merge Result's `PlainCodeEditor`) use
  `NSTextView.configureForPlainCode()`; never use SwiftUI `TextEditor` for code,
  since it follows the system's smart-quote, dash, and autocorrect settings.
- Images load and decode off-main through `ImageDecoder`: an image with a non-default
  EXIF/TIFF orientation is redrawn upright once (exact flip/quarter turn at the source's depth and RGB color space), so every mode, pixel size, and
  Difference sees the same upright pixels; anything else stays a lazy-decoding `NSImage`, reduced to its largest bitmap when the file holds several (icons).
  File Properties swaps width/height for quarter-turn orientations to match. SVG is routed
  to text in `ComparisonSource.kind` (AppKit can't rasterize it). Expensive Difference
  rendering runs off-main only when that mode needs it, is guarded by image revision, and
  ends in `DiffRenderState.ready`, `.failed`, or `.tooLarge` (an error view, never an endless spinner; "Compare Anyway" lifts the limit for that load only). macOS shows nothing for an image of 1 GB, and Core Graphics draws nothing into a bitmap of over 2 GB, neither with an error: a huge result is halved (`outputHalvings`), the panes draw a huge original from a smaller copy (`ShownImage`; the two sides share 1 GB, because an Intel Mac left the second of two 610 MB images empty. It carries the original's size; never lay out by `drawn`'s), and pixels are read in checked bands (`topLeftRGBA16`).
  Images can come from anyone and a small file can hold an enormous one: work out the
  memory (`DecodedSize`) and check a limit before anything decodes, rasterizes, or allocates a canvas
  (`ImageDiffRenderer.maximumBytes`, `ImageDecoder.maximumUprightBytes`, `ImageReducer.maximumBytes`, `PixelSampler.maximumBytes`), and run
  work that can take gigabytes through `LargeWork`, since a limit per call doesn't bound overlapping calls.
  A ready render carries its `PixelDifferenceStats` and the tolerance it used; moving the
  Tolerance slider re-renders after a short debounce while the previous render stays visible (unless keeping it would pass the memory limit),
  and the count covers only the overlap (the hatched strip isn't compared).
  Images are drawn by `PlacedImage` at the `ImagePlacement` the inspector reads (`PixelSamplerTests` compares
  the two). SwiftUI rounds frames to whole screen pixels, so never enlarge a rounded frame. The inspector decodes the pair again
  (`PixelSampler`, off-main, up to a size limit) only while it is open; panes reach it through the
  `pixelInspector` environment value.
  One-Up blinking is a `.task` loop that only runs while blinking. Preserve shared
  zoom/pan and one-sided image handling.
- Folder scans include hidden files and package contents, compare symlink destinations rather than targets, and stream regular-file
  equality in 1 MB chunks. Surface read/enumeration issues instead of claiming
  unreadable content is identical. A file present on one side under a path the other side failed
  to enumerate is `.unknown`, never added/removed; its row error points at that path's single
  scan issue (one issue per unreadable folder, not per file). Entry identity is the relative path.
- What a scan leaves out is `FolderScanOptions` (`Features/Folder/FolderScanOptions.swift`), read
  from the Settings ▸ Folders `@AppStorage` keys. `.git` directories are always pruned (and not
  counted as ignored); ignore
  patterns (defaults include `node_modules`) apply to both sides and prune **during**
  enumeration, never walk-then-filter. With Honor .gitignore, each side in a work tree (found by a
  `.git` entry before any git runs, and not itself ignored, which compares it in full) gets one
  `git ls-files --others --ignored --directory`, which
  describes **that side only**: a path is hidden only when every side that has it ignores it, and
  a git-ignored directory is pruned only when the other side has no such directory or ignores it
  too. Tracked files are never ignored. `FolderScanResult.ignored` feeds the "N items ignored"
  footer. Scans check `Task.isCancelled`; the view cancels a superseded scan.
  `FolderEntry.sorted(_:by:ascending:)` owns list order (path order is code-point order; ties fall
  back to path) and runs off the main actor.
- `FolderList.rows` is what the list draws, in Flat (one row per file) and Tree alike; `visible` is the
  same files top to bottom, including those in collapsed folders, so Next Unreviewed and the selection
  don't depend on what's collapsed. A folder's row ID ends in `/`, which tells it from a file at the
  same path on the other side. `FolderSelection` keeps a highlighted folder apart from the open
  file, which stays open. A query or status filter has its own collapsed folders and starts with none.
  Folder counts follow the rows' badges, so a file that couldn't be compared, or is Unknown, counts
  as `!`; the header counts the first as modified and leaves the second out.
- `FolderListing` is how the view asks for a filter, layout, order, or new entries. `FolderList.Contents`
  works those out off the main actor, one request at a time and always the newest next; a result that
  something newer was asked after is dropped, so the list on screen (`shown`) trails the filter field, until
  a pause if typing outpaces it. Collapsing folders acts on `shown` at once, on the main actor, and new
  contents are shown with the folders collapsed by then. Set what must match new entries (review items, issues, the selection) in
  `replace`'s `whenShown`, not after awaiting it.
- The folder list is a `RowTable` (`DesignSystem/RowTable.swift`), an `NSTableView` whose rows are drawn by SwiftUI.
  `List` makes every row above the one it scrolls to, and goes through them again on each click, which froze the
  app for seconds near the end of 50,000 files. `RowTable` makes the rows on screen only, so keep whatever runs for
  every row to `kind`, which tells rows of different heights apart: rows of one kind are all as tall as one
  `sample`. It runs when `rows` or `kindVersion` change. Rows don't inherit the SwiftUI environment, except `backgroundProminence`, and their context menu is
  `RowMenuItem`s on the table, not `.contextMenu`. The Git lists still use `List`. Keep `RowTableView.mouseDown`:
  overriding it turns off the gesture recognizers that `NSTableView` has on macOS 27, whose clicks leave the keyboard
  elsewhere. CI runs macOS 26 and can't show that. A gesture recognizer added to the table may not work with it.
  Keep `hitTest` too: AppKit opens a control-click's menu only from the view that was hit, and a row's has none.
- A row in a `List` that can hold tens of thousands must be one view with no `if`, `switch`, or `Group` around it,
  and needs no `.tag`: otherwise SwiftUI makes every row to count or find them, on each change. Its closure only
  passes values, and the row's body does the work.
- The working copy's file list has a `Section` per folder up to `ChangedFolder.sectionLimit`, for headers that
  stay in view. SwiftUI goes through every section on each change: with 10,000 folders a click took 20 seconds.
  Past the limit it draws `ChangedFileRow`s, folder headers included, by the rule above. A refresh keeps the
  style on screen, since changing it loses the place in the list, unless sections pass twice the limit. The flat Git lists pause for a few seconds
  with 50,000 files, with or without that rule. What these views work out for every file runs on each redraw,
  so keep it in `LastResult`.

## Git snapshot semantics

`Git/GitRepository.swift` owns synchronous git execution and parsing;
`Git/GitModels.swift` defines data; `Git/GitChangeset.swift` maps changed files to
sources and resolves custom comparisons. UI-created repositories must be rooted
at the working-tree root: `makeComparison` is called from view bodies and uses
`repo.url` directly, never `git rev-parse` during rendering. Output is decoded as UTF-8, so every
`git log` passes `--encoding=UTF-8`. Opening a path reports `repositoryStatus(_:)`: git's own reason
when it refused (`.failed`), "not a git repository" when there is no working tree there.

- `GitSide` distinguishes reference, stage-0 index, conflict index stage, and
  working copy. **Staged** compares selected reference → index; **Unstaged** compares
  index → worktree (the selected reference is irrelevant).
- **All Changes is not just reference → worktree.** It combines staged, unstaged,
  and untracked paths into one row per path. A staged-only row uses ref → index;
  an unstaged-only row uses index → worktree. If both layers changed, index →
  worktree preserves staged bytes even when the worktree has reverted to HEAD.
  Per-file `GitFileComparison` overrides changeset-wide endpoints.
- **Snapshots read as checked out.** `blobData`/`indexData` go through
  `checkoutData` (`git cat-file --filters`), so the working tree's current
  `.gitattributes` eol/`autocrlf`, `ident`, `working-tree-encoding`, and smudge
  filters such as Git LFS apply, matching the working copy read from disk. Note that
  this runs the repository's configured filter commands. The stored blob
  (`rawBlobData`) is shown instead when a filter fails or runs past 30 seconds, and for
  LFS pointers declaring more than 256 MB; a missing object still errors. Every git
  call appends Homebrew and MacPorts bin directories to `PATH` so `git-lfs` is found
  from a Finder-launched app.
- Unmerged porcelain state is authoritative. Coalesce duplicate conflict entries,
  compare stage 2 (Ours) with stage 3 (Theirs), and represent missing stages as
  absent sources. Do not try to read stage 0 for an unresolved conflict.
  `GitFileComparison.base` records stage 1 when present; `conflictMerge(for:)` turns a
  text conflict into a `.merge` comparison (Base `:1`, `.empty` for add/add; Left `:2`,
  Right `:3`) whose `output` is the working-copy file. It returns nil when Ours or Theirs is
  missing (a merge can't save "deleted", and an empty file is not that) and for image/binary
  sides (the working file's 4 KB sniff included). `AppModel.openMerge` reuses an open merge
  for the same output (never a `--wait` one). `MergeSession` fingerprints `output` at its
  first load and after each save there (not on reload, which reads only the sources), and a
  save to it asks first if the file changed meanwhile. Symlink/submodule conflicts aren't
  offered. Only a
  merge with a `waitToken` closes itself after a clean save; one from the Repository view
  stays open. The Unstaged scope (`unstagedChanges()`, also used by Custom Comparison) lists untracked
  files too, carrying absent → Working Copy endpoints.
- Working rows carry `layer` (`GitWorkingLayer`: staged, unstaged, both, conflict) so the
  Repository view's All / Staged / Unstaged switch can label rows; Staged and tracked Unstaged rows
  carry no per-file endpoints, so the view supplies the scope's (HEAD → Index, Index →
  Working Copy). The Repository view attaches `lineStat` to a commit's rows from
  `lineStats(forCommit:)`, a `--numstat -z` run of the same diff loaded after the file list
  (best-effort: a failure leaves rows without counts).
- **Reviewed marks** (`Models/ReviewMarks.swift`) live in `AppModel.reviewed` for the session. A mark
  is a `ReviewedChange`: scope, path, and the `GitEntry` (mode and object) on each side, so nothing
  clears one; a row just stops matching it, and the same change matches in every list. Rows get
  entries from `diff --raw --no-abbrev` (`GitChangedFile.entries`); a working-copy side is unread there, and
  `workingEntries(paths:)` hashes it as `git add` would, for marked paths only. Each load takes a
  `ReviewSnapshot` off-main; `ReviewList.setReviewed` refuses a file whose fingerprint differs from the
  snapshot (content the person hasn't seen) and the view refreshes instead. `ReviewList.recheck` looks again at
  a row being opened and, in an open changeset (whose list isn't watched), at marked files on disk changes. Folder rows go through
  the same types with SHA-256 (`Features/Folder/FolderReview.swift`). The view owning a list publishes
  `reviewCommands`, separate from the diff's `diffCommands`.
- **Checkpoints** (`Git/Checkpoint.swift`): one per repository, in `Caches/Differentialis/Checkpoints`, never in
  the repository. `CheckpointStore.set` records HEAD's commit and copies every file that differs from it;
  `changes(since:in:)` lists what the working copy holds differently now, whatever was staged or committed
  meanwhile. Its rows carry their own endpoints: `.checkpoint(url)` for a copy, `.ref(base)` for a file that
  matched the commit. A copy is a `.gitBlob` whose ref is a sentinel, so check `ComparisonSource.checkpointFile`
  before handing a blob's ref to git. `changedPaths` compares with the commit, so what git leaves out of `git diff`
  (outside a sparse checkout, uninitialized submodules) has to be kept from reading as deleted (`pathsNotCheckedOut`). The Files list's scope is `FilesScope`; `WorkingScope` is saved with
  custom comparisons and stays git's layers only.
- **File order** (`GitFileSort`, `Models/ChangedFileOrder.swift`) is one app-wide setting. Largest Change needs
  counts, so a first load in that order waits for them instead of reordering on screen; working rows read them
  (`lineStats(for:a:b:)`) only for that order.
- **History** (`historyPage(from:skip:limit:)`) reads `git log --decorate=full` with `GitRepository.logFormat`
  (US-separated fields, RS-terminated records, subject last). `%D` becomes `GitCommit.labels` via
  `parseDecorations` (branches, remote branches, tags, detached HEAD; remote `<remote>/HEAD` and
  other refs dropped). The message body is not in the list's log: the Repository view reads it with
  `messageBody(of:)` when a commit is selected, under `changesetLoadToken`.
- **File history** (`fileHistoryPage(path:from:skip:limit:)`) is `git log --follow --root --date-order --raw -z`
  from a fixed start SHA (`historyStart`). Merges aren't listed: `--diff-merges=first-parent` would
  list them, but then a rename made on a merged branch shows at the merge and `--follow` loses the
  branch's commits. `--skip` miscounts with `--follow`, so a page reads
  the first `skip + limit + 1` revisions and drops `skip`. Each `GitFileRevision` carries the file's
  name in that commit and, for a rename, in the first parent; `makeComparison(previousVersionOf:)`
  compares those (absent side for an add or delete), `makeComparison(from:to:)` two revisions.
  `fileHistoryTarget(for:a:aLabel:b:bLabel:)` (no git; view bodies) picks the start: a commit row's
  commit (a deletion included, so it opens with the deleting commit), else HEAD for working rows,
  whose `workingPath` feeds Compare with Working Copy and whose newest name the view maps to HEAD's
  (`headPath(forIndexPath:)`, for a staged rename) off-main; nil for a new or untracked file. Histories are listed in the sidebar like changesets and
  ordered by `SidebarOrder` after each project's changesets.
- `CustomSide` is the persisted UI definition; `ResolvedChangeset` has concrete
  `GitSide`s and files. The custom comparison's A side is reference/commit, while B
  may be working copy. Commit changesets compare the first parent (including merge
  commits); root commits use `diff-tree --root`.
- **Since common ancestor** (`sinceMergeBase`, persisted on `SavedComparison` and
  `PersistedChangeset`, absent key = `false`) replaces A with `git merge-base A B`
  (B is HEAD for a working-copy side), like `git diff A...B`. No common ancestor is
  `GitError.noCommonAncestor` (`shallowHistory` in a shallow clone), never a raw git
  error. HEAD against a working copy skips the lookup, so an unborn HEAD still works. **Unstaged** ignores both A and
  the toggle; the popover locks A to "Index (staged)" and stores A as `HEAD`.
- The ref picker stores **full** ref names (`refs/heads/x`, `refs/tags/x`) so a branch
  and a tag sharing a name stay distinct. `CustomSide.label(among:)` and
  `CustomSide.title(a:b:sinceMergeBase:refs:)` show git's short names (`tags/x` vs
  `heads/x` on a collision); without refs, `displayName(forReference:)` strips the prefix.
- Unborn HEAD is valid: empty history, usable staged/worktree comparisons. Derive
  the empty tree through git, not a hard-coded SHA-1 hash (SHA-256 repos are tested).
- Keep `-z` NUL-delimited filename parsing. Changed-file listings use `diff --raw -z`: a
  `:<old mode> <new mode> <old obj> <new obj> <STATUS>` token, then the path(s); modes 120000/160000
  set `GitChangedFile.isLinkOrSubmodule`. Rename order is **old/new** in `diff --raw -z`
  but **new/old** in `status --porcelain -z`.
  `GitChangedFile.id` derives from status and paths so refresh preserves selection.
- `runData` uses `Process` argument arrays, null stdin, disabled terminal prompts
  and optional locks, `core.fsmonitor` and hooks off (`safeConfiguration`: git would run a repository's
  own), and stable locale. Before each run it asks `RepositoryTrust` (`Git/RepositoryPrograms.swift`)
  about the programs the repository's own configuration, or a submodule's, names: filters, and whatever
  downloads objects missing from a partial clone or from Git LFS. Until the person trusts those exact
  commands in that folder (`RepositoryTrustView`), every filter and download is off, and what can't be
  checked fails instead of running. Programs from the person's own global or system configuration never
  ask. A program a remote's URL names (`ext::`, `git-remote-x`) never runs, trusted or not. Only
  `RepositoryTrust` calls `launch`, which skips all this. Compare names and commands as bytes: Swift calls
  differently composed text equal, and git doesn't. `RepositoryWrites` finds links that would have a
  download write outside the git directory, and they are asked about like programs. It looks before every
  run; `FolderListings` keeps only what's in folders that hold nothing but folders, until their status-change time moves.
  Only APFS and HFS+ disks, and servers, are taken to keep that time (`FileState`); on any other local disk nothing is kept.
  When the repository's settings pick Git LFS's folder, `LFSStorageSettings` tells Git LFS to use the one that was looked at, by git
  directory, so it doesn't hold in submodules or a remote on the same Mac. Everything stays off unless git then gives each repository the folder expected.
  `core.sharedRepository` stays off for git, which would hand it to Git LFS and submodules and change permissions through links;
  `SharedIndex` gives an index that `git diff` replaced the old one's permissions instead. A new place that git
  or Git LFS writes to goes there; housekeeping a viewer doesn't need is off in `safeConfiguration`. A new setting that makes git run a program goes in
  `RepositoryConfiguration`, and a new file it reads settings from in `inspect`'s evidence, each with a
  test. Run git only through it. While git runs, `ProcessBox` watches its process group. A download inside a download,
  very deep nesting, or hundreds of programs (`ProcessGroup.isRunningAway`; a server can stay under a
  count alone) stops them all, and `runData` tries again with that repository's downloads and filters off until
  the app is next started. A program that is slow to start is still a copy of git, with git's arguments, so
  `members` never counts one as a download before it has started. A timeout or quitting (`GitRuns`) stops the whole group too, never only git,
  because what git started goes on without it. That is safe only while the app just reads with git. Drain stdout/stderr concurrently before
  waiting to avoid pipe deadlocks. Use `runData` for bytes; `run` is lossy UTF-8 for
  metadata, so invalid bytes do not blank an entire result.

## Persistence and appearance

Stores are observable JSON-backed objects under
`~/Library/Application Support/Differentialis/`:

| File | Owner / saved data |
| --- | --- |
| `saved-comparisons.json` | `ComparisonStore`: named custom endpoint definitions (`SavedComparison`) |
| `recent-projects.json` | `RecentProjectsStore`: up to 16 repositories, deduplicated by standardized root path, most recent first |
| `open-changesets.json` | `OpenChangesetStore`: titles, repository paths, and endpoint definitions for restoration |
| `trusted-repositories.json` | `RepositoryTrust`: folders, their git directories, and the exact commands each may run |
| `Themes/*.json` | `ThemeManager` / `ThemeFile`: imported and edited custom color themes |

The three comparison/project stores write atomically, use `LenientDecodable` to
skip malformed entries, and move wholly corrupt files to `.corrupt`. Preserve
compatibility when changing Codable models. Do not purge projects merely because
a volume is offline. Restoring changesets re-runs git against current repository
state; it is not a saved byte snapshot. Failed restores are skipped without an
alert or immediate rewrite. Ordinary file-comparison tabs and pasted texts are
session-only.

- `DesignSystem/Theme.swift` exposes semantic colors, fonts, fills, and canvas
  through `ThemeManager.shared`; views observe these reads. Reuse it instead of
  hard-coding dark-only colors or code font sizes.
- `ThemeManager` persists appearance, separate light/dark theme IDs, font, and
  gradient settings in `UserDefaults`. It sets `NSApp.appearance` so AppKit menus
  and popovers match SwiftUI and tracks system appearance for Auto.
- `ThemeFile.swift` defines/validates the JSON schema and custom identity;
  `TmThemeImport.swift` converts plist color schemes. Both import paths store the
  app's JSON format. Settings/editor UI lives in `Features/Settings/`.
- Settings is a `TabView` of grouped `Form`s (`SettingsTab`). Put a new setting in the pane it belongs to,
  with standard controls, and link to a pane with `EditInSettingsButton`, not `SettingsLink`.
- Moved lines use one violet unless a theme sets `ColorTheme.moved` (the Colorblind presets do, since
  violet reads as blue with red-green color blindness). Converting a theme's appearance drops it,
  like `syntax`.
- Corrective assignments inside `@Observable` `didSet` must be conditional:
  assigning the same property unconditionally re-enters the generated accessor
  and can overflow the stack. Preserve the clamp-and-return pattern.
- Reuse `GlassModifiers`, `GlassSegmentedControl`, and `PathBar` for chrome. Glass is for controls
  that float over content (toolbars, segmented controls, `floatingBottomBar`), never for content
  itself or under other glass, so `PathBar` is plain (Welcome's cards are buttons). In a narrow pane
  `PathBar` hides segment titles (`showsSegmentTitles`) and then wraps its controls onto more rows.
- The window toolbar doesn't know about the fixed sidebar pane: put a detail view's items after a
  `ToolbarSpacer(.flexible)` so they stay at the trailing edge. `RootView` shows the centered title.
  `SemitransientPopoverPresenter` keeps work-in-progress popovers open across app
  switches. Its synchronous programmatic close and callback invalidation during
  teardown prevent callbacks into dismantled SwiftUI bindings.

## CLI, Finder, and updates

- `Resources/differentialis` resolves paths and invokes
  `open -b app.differentialis.Differentialis`, not app-name lookup (which can pick
  a stale Debug install). `AppModel.open(urls:)` handles one repository, two files
  or two folders, or three files ordered **base, left, right**; invalid combinations
  produce an in-app error. Launch arguments and Apple Events share that routing.
  `DifferentialisApp.init` turns off AppKit's own handling of path arguments
  (`NSTreatUnknownArgumentsAsOpen`), which would start the app without its window.
- `--wait` (for `git difftool` / `git mergetool`) is a file handshake, owned by
  `App/CommandLineWait.swift`: the launcher writes a NUL-delimited request into
  `<getconf DARWIN_USER_TEMP_DIR>/differentialis-wait/<token>.differentialis-wait` and opens it;
  `AppModel.open(urls:)` honors only request files in that owner-only directory, writes
  `<token>.ack`, and tags the comparison with `waitToken`. Closing it (or quitting) writes
  `<token>.status`: 0, or for a merge 0 only if its last save had no conflict markers. A merge
  with `--output` saves there without a panel (while its launcher is still waiting) and closes
  itself after a save with no conflict markers. Keep the request
  format in step on both sides; `scripts/check-cli-wait.sh` (run in CI) tests the launcher half.
- `Resources/Info.plist` declares folder/item document types as Viewer/Alternate
  so Finder and already-running-app opens reach `AppDelegate` without making the
  app the default handler. Preserve this when changing launching behavior.
- `CommandLineToolInstaller` installs a **copy** of the bundled script at
  `/usr/local/bin/differentialis` through an administrator prompt; this is
  privileged user-driven work. `CommandLineToolStatus` compares the copy's
  `# differentialis-launcher-version: N` marker with the bundled script's: the app
  menu offers Install (nothing there, or a file that isn't ours; replacing one asks
  first), Update + Uninstall (older copy, including pre-marker copies), or
  Uninstall (current copy). Uninstall never removes a file that isn't ours.
  **Bump the marker whenever `Resources/differentialis` changes**, or installed
  copies are never offered the update.
- `Models/SparkleUpdater.swift` isolates Sparkle from views via `AvailableUpdate`
  (`Models/AvailableUpdate.swift`, Sparkle-free): the banner's one-line summary of the
  notes, parsed per Sparkle's description format (Markdown, HTML, plain text), and the
  Notes URL order `<link>` → full notes → notes file → releases index. Scheduled checks
  use `Features/UpdateBanner.swift`; manual checks and actual installation use Sparkle's
  UI. The updater isn't started while the app hosts unit tests. It is built from
  `SPUUpdater` plus a `SPUStandardUserDriver` subclass that holds the offered update's
  reply, so the banner's Skip and Later answer Sparkle's session with `.skip`/`.dismiss` and
  Sparkle records a skip itself (a user-initiated check clears it). The same subclass asks
  before the two replies that relaunch (Install at the `.installing` stage, and the Ready to
  Install window) when `AppModel.activeCommandLineWaitCount` > 0; Not Now becomes `.dismiss`,
  so the prepared update installs on quit. `Models/SkippedUpdate.swift` reads/clears Sparkle's
  skip keys for Settings ▸ General (whose toggles write through to `SPUUpdater`), forgets a
  skip the app has updated past, and migrates the pre-0.7 `skippedUpdateBuild` key. Delegate/KVO callbacks re-enter
  MainActor under Sparkle's main-thread callback contract.
- `Info.plist` contains the automatic-check setting, latest-release appcast URL,
  and public EdDSA key. Keep these aligned with release signing; private signing
  keys belong in CI secrets, never source or logs.

## Conventions

- **Swift 6**, SwiftUI-first. Match the existing style of the file you are
  editing (naming, comment density, idioms).
- **No additional third-party dependencies.** Sparkle is the existing exception
  for updates. Keep diff/merge/git dependency-free; do not add packages for these
  engines or vendor libgit2.
- **Git is the system binary.** Drive git through `Process` (see `Git/`); do not
  vendor libgit2 or similar.
- **Keep git and heavy work off the main thread.** Git, diffing, and image work
  must not block the UI — recent fixes moved this work off the main thread, so
  preserve that when touching view bodies or the git layer.
- **Project changes go in `project.yml`**, not the generated `.xcodeproj`.
  After editing `project.yml`, run `xcodegen generate`.
- **Liquid Glass for controls, not content** — reuse the components in `DesignSystem/` for
  toolbars, mode switchers, popovers, and panels rather than rolling new chrome.

## Autonomous roadmap work

The backlog lives in [`docs/ROADMAP.md`](docs/ROADMAP.md). Use this procedure when asked to pick up
roadmap work without a specific item. **You open a PR; you never merge it.**

1. **Sync and survey claims.** `git fetch origin`, then find claimed items:
   ```bash
   git branch -r --list 'origin/roadmap/*'
   gh pr list --state open --search 'R-0 in:title,body,head' --json number,title,headRefName
   gh pr list --state open --label roadmap --json number,title,headRefName
   ```
   An item is **claimed** if a remote branch `roadmap/R-XXX-*` or an open PR mentions its ID.
   Also check `gh issue list` for open issues (a maintainer-filed bug outranks the backlog, but
   only take it if it is small).
2. **Pick one item.** Choose the lowest-numbered `Open`, unclaimed, size **S** item. Don't take
   `M` unless no `S` remains, never take `Epic`/`Blocked` items, and never more than one item
   per PR. If nothing qualifies, stop and report that instead of inventing work.
3. **Claim it first.** Create branch `roadmap/R-XXX-short-slug` from latest `main`, push it
   immediately (an empty commit is fine), and open a **draft** PR titled `R-XXX: <feature>`.
   Re-check step 1 afterwards; if someone else claimed the same ID earlier, delete your branch,
   close your PR, and pick another item.
4. **Implement within scope.** Touch only what the item needs. Follow the Conventions below
   (no new dependencies, git/heavy work off the main thread, project changes in `project.yml`).
   Don't refactor unrelated code or edit other roadmap items.
5. **Test.** Put logic in pure Swift where possible and add Swift Testing tests in `Tests/` (required for
   `Diff/` and `Git/` changes). Run the checks for your platform (see *Amp orbs*): on Linux the
   typecheck command and, if you touched docs/site, `python3 scripts/check-site.py`; on macOS the
   full `xcodebuild test`. UI code can't be compiled or run on Linux — say so in the PR, keep UI
   changes minimal and mirror existing view patterns, and let CI (`macos-26`) be the judge.
6. **Update docs.** Set the item's status to `Shipped (next version)` in `docs/ROADMAP.md`, add a
   `CHANGELOG.md` entry under `[Unreleased]` for user-facing changes, and update
   `docs/features.md` (plus the README's short list for a headline feature),
   `docs/keyboard-shortcuts.md`, `KeyboardShortcutsView`, and `site/` copy (FAQ twice, `llms.txt`,
   sitemap `lastmod`) when behavior they describe changes.
7. **Open for review.** Fill in the PR template (item ID, what was and wasn't tested), mark the PR
   ready for review, add the `roadmap` label if it exists, and wait for CI. Fix CI failures you
   caused. Then **stop**: do not merge, enable auto-merge, approve your own PR, push to `main`,
   tag, release, or bump `MARKETING_VERSION`.

Safety rules:
- Never force-push over someone else's branch, close others' PRs, or delete branches you didn't
  create.
- Don't change CI, release workflows, signing, Sparkle keys/appcast, or `.agents/` scripts as part
  of a feature PR.
- If a task is ambiguous, larger than expected (> ~400 changed lines), or needs a product decision,
  stop, keep the draft PR, and write what you learned in its description rather than guessing.
- Don't add roadmap items you're not going to build in the same PR; add them in a separate
  docs-only PR.

## Website

`site/` is the static marketing site at differentialis.app (deployed by Vercel with
`site/` as its root). When features change, keep its copy, the FAQ, and the plain-text
summaries in step:

- The FAQ appears twice in `site/index.html`: the visible `#faq` section and the
  `FAQPage` JSON-LD in `<head>`. Edit both; `scripts/check-site.py` fails if the
  questions drift apart.
- Keep the page short and plain: one sentence per tab, no slogans, no cards that repeat the tabs. Details go in
  `docs/features.md` and `llms.txt`.
- `site/llms.txt` is a plain-text product summary for AI assistants; update it with
  feature or requirement changes.
- Bump a page's `<lastmod>` in `site/sitemap.xml` and its `WebPage` node's `dateModified` together when
  its content changes; the check fails if they differ.
- When `MARKETING_VERSION` changes, update the site's version too: the `data-version` span,
  `softwareVersion` in the JSON-LD, and the "Current version" line in `llms.txt`. The check
  compares all three with `project.yml`, so a release bump fails CI until the site follows.
- The FAQ check compares answer text as well as questions. Each visible answer is a single `<p>`
  right after its `<summary>`; in the JSON-LD write `⌘N` as `Command-N` and drop HTML tags.
- `site/install/index.html` (`/install`) has the install steps. Download links there from the home page as
  `/install#download`, which starts the newest DMG once (`app.js`); without JavaScript or GitHub's answer, links open the release page.
- `site/404.html` is served for unknown paths, so its references are root-relative.
  `site/vercel.json` redirects `/index.html` to `/`. `favicon.ico` and
  `assets/icon-192.png` are `assets/icon.png` cropped to its squircle; `apple-touch-icon.png`
  is the same crop over the icon's own vertical gradient, filled to the corners, because iOS
  applies its own mask.
- Screenshots live in `site/assets/screens/` (WebP); the README and `docs/features.md` reuse them.
  The six on the home page also have a `-1200.webp` copy for phones: make it again when you replace one.
- `site/vercel.json` sets a Content-Security-Policy: no third-party scripts, styles, or fonts, and an inline script
  needs its hash there (the check prints it). Assets are cached for a day, so give a changed one a new name if it can't wait.
- The social card (`site/assets/og.jpg`) is generated from `tools/og-card/`: edit
  `card.html` and run `node tools/og-card/render.mjs` (needs Google Chrome).

## Releases

`scripts/changelog.sh <version>` extracts release notes from `CHANGELOG.md`; it
does not publish a release. Bump `MARKETING_VERSION` in `project.yml` and update
the changelog when cutting one, and in the same commit bump the site's version
(the `data-version` span and `softwareVersion` in `site/index.html`, and the
"Current version" line in `site/llms.txt`); `scripts/check-site.py` fails CI
until they match. The changelog section needs a date (`## [X.Y.Z] — YYYY-MM-DD`).

**Merging that commit publishes the release.** When a push to `main` changes
`MARKETING_VERSION` and CI passes, CI builds, signs, and notarizes the DMG
(`release.yml`), then creates the GitHub release at that commit with the files and
the changelog section as its notes (`scripts/release.sh`). Nothing is public until
that last step, and it fails rather than ship unsigned. Never change the version for
any other reason. If it fails, fix the cause on `main` and run CI by hand there (or
re-run the failed jobs if nothing needs fixing and no workflow file has changed on
`main` since, which GitHub refuses); the version can stay the same.
`scripts/check-release.sh` tests the rules.

`release.yml` starts only from CI. Never publish a release by hand: it would have
no DMG or appcast, and in-app updates would fail until it's deleted. The workflow
builds on macOS 26/Xcode 26, overrides the marketing version from the tag, and
derives Sparkle's `CURRENT_PROJECT_VERSION` from the full-history commit count.
Preserve monotonic build numbers.

`scripts/make-dmg.sh` packages the app. The workflow signs Sparkle's nested
helpers/framework and the app deepest-first with Developer ID/hardened runtime,
notarizes and staples the DMG, and signs the Sparkle appcast generated over it. It
stops if a signing key is missing. The version's `CHANGELOG.md` section is embedded in the appcast
as Markdown release notes (the update banner's summary), so keep a `## [X.Y.Z]`
section for every release. `<link>` points at the release's GitHub page and
`fullReleaseNotesLink` at that tag's `CHANGELOG.md`. When updating Sparkle, change the
commit in `project.yml` and the version and checksum in `release.yml` together.

The signing keys belong in the `release` environment, limited to `main`, which only
the release job uses. Keep them out of every other job, sign only commits on `main`,
never put `${{ }}` inside a script there, and pin what that job downloads: actions by commit, tools by SHA-256.

## Before you finish

- Run the relevant checks above. App changes require the macOS suite; Linux
  type-checks cannot establish app build/test success. Report unavailable checks.
- For native UI changes, render and inspect the affected states on macOS, including
  light/dark appearance and relevant empty/error/one-sided states. Linux browser
  previews cannot verify SwiftUI/AppKit rendering.
- If you touched the README, `docs/`, or `site/`, run `python3 scripts/check-site.py`.
- If you changed `project.yml`, confirm `xcodegen generate` succeeds.
- Keep `CHANGELOG.md` updated for user-facing changes.
- For roadmap work, follow [Autonomous roadmap work](#autonomous-roadmap-work) and never merge.
