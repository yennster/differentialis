# Differentialis roadmap

Where the product is going, and a backlog of small features that agents (or people) can pick up
one at a time. Read [AGENTS.md](../AGENTS.md#autonomous-roadmap-work) before claiming anything; its architecture sections say which code owns what.

_Last reviewed: 2026-10-10, at v0.3.1; every Open item was checked against the code and confirmed not yet implemented._

## Where we are (v0.12.0)

Shipped: Myers text diff with word-level highlights and syntax highlighting (split/unified), moved-block detection,
Wrap Lines, Find and Go to Line, ignore whitespace/case/blank lines, regex text filters, Show Invisibles, a change
overview ruler, copying changes into files on disk or typing in either file with a live re-diff, Paste Text comparisons
with per-change copy and unified patch export (with file modes), image diff (Two-Up / One-Up / Split / Difference, with a
changed-pixel count and tolerance, sharp pixels, 1:1, and canvas backgrounds), rendered Markdown preview (also MDX, Quarto, R Markdown, and Jupyter notebooks), binary summaries and property lists as
text, View As overrides, recursive folder diff with ignore patterns, `.gitignore` support, and sorting,
three-way merge with conflict navigation, Show Base, syntax colors, keyboard choices, undo/redo, Resolve All, word-level
Resolve Simple Conflicts, and optional Mergiraf merges, git history (paged, any branch or tag, with ref labels, whole-commit patches) and
changed-files views (All / Staged / Unstaged, checkpoints, reviewed marks, conflicts open in 3-way merge),
file history across renames, Custom Comparison (ref/commit/working copy, since common ancestor,
saved), asking before a repository runs its own programs, automatic refresh when files change on disk, themes (including colorblind ones) and fonts, a bundled
`differentialis` CLI launcher that also works as git difftool/mergetool (`--wait`, `--output`), and Sparkle self-update.
See the [changelog](../CHANGELOG.md). Bugs and committed work are tracked as GitHub issues; this file is the feature backlog.

## Product direction

1. **Be the best "what changed?" viewer on the Mac.** Fast, correct, and good-looking diffs for
   text, images, and folders, including large and awkward inputs.
2. **Be a first-class git companion.** Drop-in difftool/mergetool, plus read-only views that git
   users reach for daily (blame, file history). Staging and committing are *out of scope* for now.
3. **Stay small and dependency-free.** Engines are pure Swift; Sparkle is the only dependency.
4. **Be scriptable.** CLI and URL scheme so other tools can open Differentialis.

## Themes (in rough priority order)

| Theme | Why |
| --- | --- |
| Git tool integration | Biggest adoption lever: `git difftool`/`mergetool` should just work. |
| Diff quality & scale | Moves, large files, encodings: trust in the result. |
| Navigation & review | Faster reading of big diffs and folder comparisons. |
| Git depth | Blame/file history/stash: read-only views of data we already can fetch. |
| Export & sharing | Get a diff out of the app (patch, HTML, PDF). |
| Platform polish | Accessibility, localization, Shortcuts. |

## Backlog

Each item is meant to fit **one small PR** (roughly under 400 changed lines, one feature area).
Larger items are listed as *epics* and must be split into new `S` items before being started.

Size: **S** ≈ a few hours, **M** ≈ a day (only take M if no S is available). Item IDs are stable;
never renumber. When an item ships, change its status to `Shipped (vX.Y.Z)` in the same PR.

Status values: `Open`, `Shipped (vX.Y.Z)`, `Blocked: <reason>`, `Epic`. **Whether an item is
claimed is not recorded here** — it is determined by branches and PRs (see AGENTS.md).

### Diff quality & scale

| ID | Size | Status | Feature | Where / Tests |
| --- | --- | --- | --- | --- |
| R-001 | S | Shipped (v0.5.0) | **Ignore case** option for text diff (alongside whitespace-insensitive matching). | `Diff/LineDiff.swift`, `TextComparisonView`; unit tests in `Tests/DiffTests.swift` (Swift Testing). |
| R-002 | S | Shipped (v0.5.0) | **Ignore blank lines** option for text diff. | `Diff/LineDiff.swift`; engine tests. |
| R-003 | M | Shipped (v0.8.0) | **Moved-line detection**: mark deleted/added lines that moved rather than changed. | `Diff/` (new pure-Swift pass over `LineDiff` output); engine tests. |
| R-004 | S | Open | **Large-file notice and cancel**: the text diff already loads and diffs off-main (`offMain`) with a bounded Myers fallback; add a size/line threshold notice, a Cancel button, and a clear "approximate diff" indicator when the fallback triggers. | `Features/Text/TextComparisonView.swift`, `Diff/MyersDiff.swift`; test the threshold/fallback-flag helper. |
| R-005 | S | Open | **Show detected text encoding** (UTF-8/BOM, UTF-16, Latin-1 fallback already decoded by `loadText`) in File Properties, and warn when a merge save will convert to UTF-8 (its sources' encodings differ). | `Models/ComparisonSource.swift`, `FilePropertiesView`; tests in `Tests/FolderAndFilterTests.swift`. |
| R-006 | S | Shipped (v0.8.0) | **Word-level diff granularity** for intra-line highlights, as the default. | `Diff/WordDiff.swift`; engine tests. |

### Navigation & review

| ID | Size | Status | Feature | Where / Tests |
| --- | --- | --- | --- | --- |
| R-010 | S | Shipped (v0.7.0) | **Change minimap / overview ruler** beside the diff showing where changes are. | `Features/Text/`; unit-test the pure position math. |
| R-011 | S | Shipped (v0.5.0) | **Go to line** (`⌘L`) in text and diff views. | `App/AppCommands.swift`, `Features/Text/`; add to `KeyboardShortcutsView` and `docs/keyboard-shortcuts.md`. |
| R-012 | S | Shipped (v0.5.0) | **Find in diff** (`⌘F`) with next/previous match. | `Features/Text/`; test the matching helper. |
| R-013 | S | Shipped (v0.6.0) | **Folder diff: sort** by name/status/size/modified date. | `Features/Folder/`; test sort comparator. |
| R-014 | S | Shipped (v0.6.0) | **Folder diff: ignore patterns** (e.g. `.git`, `.DS_Store`, `node_modules`) editable in Settings. | `Features/Folder/FolderScanner.swift`; `Tests/FolderAndFilterTests.swift`. |
| R-015 | S | Open | **Folder diff: compare by content hash vs. size+mtime** toggle. | `FolderScanner.swift`; scanner tests. |
| R-016 | S | Shipped (v0.8.0) | **Mark file as reviewed** in folder and git changeset lists (session-only checkmark and progress count). | `Features/Folder/`, `Features/Repo/`. |

### Git tool integration & depth

| ID | Size | Status | Feature | Where / Tests |
| --- | --- | --- | --- | --- |
| R-020 | S | Shipped (v0.8.0) | **`differentialis --help` / `--version`** for the bundled CLI launcher. | `Differentialis/Resources/differentialis` launcher script, `CommandLineToolInstaller.swift`. |
| R-021 | M | Open | **Git difftool/mergetool setup**: a Settings button (and documented snippet) that writes `difftool.differentialis` / `mergetool.differentialis` into global git config; show current status. | `Git/`, `Features/Settings/`; test config-argument builder with a temp `GIT_CONFIG_GLOBAL`. |
| R-022 | M | Open | **`differentialis://` URL scheme** to open a path or comparison. Update `docs/command-line.md` and site copy. | `App/`, `project.yml` (then `xcodegen generate`); test URL parsing. |
| R-023 | S | Shipped (v0.7.0) | **Compare with previous version of a file** (file history list for one path via `git log --follow`). | `Git/GitRepository.swift`, `Features/Repo/`; temp-repo tests in `Tests/GitComparisonTests.swift`. |
| R-024 | M | Open | **Read-only blame** view for a file at a ref (`git blame --porcelain` parser). | `Git/`, `Features/Repo/`; parser unit tests with fixture output. |
| R-025 | S | Open | **Stash browser**: list stashes and open one as a changeset. | `Git/`; temp-repo tests. |
| R-026 | S | Open | **Commit search** in history by message/author. | `Features/Repo/RepositoryView.swift`, `Git/`; test the filter/args. |

### Export & sharing

| ID | Size | Status | Feature | Where / Tests |
| --- | --- | --- | --- | --- |
| R-030 | S | Shipped (v0.6.0) | **Copy / save as unified patch** for a text comparison. | `Diff/` (patch formatter, pure Swift), Edit and File menu items; formatter tests. |
| R-031 | S | Open | **Export diff as standalone HTML**. | New pure formatter plus save panel; formatter tests. |
| R-032 | M | Open | **PDF export** of a comparison (a long-standing request). Depends on R-031's renderer being reusable, otherwise split. | `Features/`; render helper tests where practical. |

### Platform polish

| ID | Size | Status | Feature | Where / Tests |
| --- | --- | --- | --- | --- |
| R-040 | S | Open | **VoiceOver audit** of diff rows, change bars, and the image mode switcher (some labels exist; fill the gaps and check reading order). | `Features/Text/DiffRowView.swift`, `Features/Image/`. |
| R-041 | S | Open | **Reduce Motion / Increase Contrast** support (stop One-Up auto-blink, stronger change tints). | `Features/Image/`, `DesignSystem/Theme*.swift`. |
| R-042 | S | Open | **Recent comparisons** list on the welcome screen (files/folders, not just repos). | `Models/` (new store modelled on `RecentProjectsStore`), `Features/Welcome/`; store tests. |

### Epics (split before starting)

| ID | Status | Epic |
| --- | --- | --- |
| R-100 | Epic | Syntax highlighting inside diffs. Text diff shipped (v0.5.0) with a no-dependency tokenizer (`Syntax/`); more languages, `#!` detection, merge Review colors, and languages embedded in Markdown and HTML shipped (v0.8.0); the merge Result editor and the text diff's Edit mode are colored too; still open: Paste Text editors, a language picker. |
| R-101 | Epic | Directory/package (`.app`, `.xcassets`) aware folder diff. |
| R-102 | Epic | Editable text diff (edit either side with live re-diff, save). Copy Change between files, Save, and typing in either file (Edit presentation, live re-diff) shipped (v0.7.0 for Copy Change and Save; v0.8.0 for typing). |
| R-103 | Epic | Shortcuts/App Intents actions ("Compare two files"). |
| R-104 | Epic | Localization. |
| R-105 | Epic | Audio/video and PDF-content comparison. |

## Adding to the roadmap

Open a PR that appends a row with the next free `R-` ID in the right section. Keep entries to one
sentence, name the files/tests, and prefer `S`. Remove nothing; mark dropped items
`Blocked: <reason>` or `Dropped: <reason>`.
