# Differentialis

[![CI](https://github.com/yennster/differentialis/actions/workflows/ci.yml/badge.svg)](https://github.com/yennster/differentialis/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/platform-macOS%2026-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![License](https://img.shields.io/badge/license-MIT-blue)

A free, open-source macOS app for comparing and merging text, pasted snippets, images, and folders —
with three-way merge and git built in.

**[differentialis.app](https://www.differentialis.app)** ·
[Download](https://github.com/yennster/differentialis/releases/latest) ·
[Changelog](CHANGELOG.md) ·
[Sponsor](https://github.com/sponsors/yennster)

Written in SwiftUI with Apple's Liquid Glass. The diff, merge, and git engines have no
third-party dependencies; [Sparkle](https://sparkle-project.org) is the lone dependency, used
only for in-app updates.

![Differentialis comparing two versions of a Swift file side by side, with changed lines and characters highlighted](site/assets/screens/text.webp)

## Download

Grab the latest **`.dmg`** from the [Releases](https://github.com/yennster/differentialis/releases)
page, open it, and drag **Differentialis** onto **Applications**.

The build is **signed with Developer ID and notarized by Apple**, so it opens without Gatekeeper
warnings. Each published release automatically gets a signed, notarized `.dmg` attached by the
[Release DMG workflow](.github/workflows/release.yml) (`macos-26` runner + Xcode 26).
Release history lives in the [changelog](CHANGELOG.md).

After that first install, you won't need the DMG again — Differentialis **updates itself**:
**Check for Updates…** (or the update banner) downloads, verifies, installs, and relaunches the
new version in place.

## Features

- **Text diff** — a from-scratch Myers diff engine with **character-level** intra-line highlights, **syntax highlighting** (Swift, JavaScript/TypeScript, Python, Ruby, Go, Rust, Java, Kotlin, C-family, HTML, XML, CSS/SCSS, SQL, JSON, YAML, TOML, Markdown, shell, Dockerfile, and Makefile, by file name or a script's `#!` line, colored by your theme), **side-by-side and unified** layouts (unified shows both old and new line numbers), exact matching or ignoring whitespace, case, or blank lines, **text filters** that ignore whatever a regular expression matches (timestamps, UUIDs, addresses, comments, or your own), **moved-code highlighting** (a moved block is tinted at both ends, labeled with where it went, and still shows edits made inside it), line-ending/final-newline diagnostics, **Show Invisibles** (`⇧⌘I`: spaces, tabs, and `LF`/`CRLF` badges), **Wrap Lines** on or off (`⌥⌘L`; unwrapped, split halves scroll sideways together), a Tab Width setting (2, 4, or 8), change bars, a **change overview ruler** beside the diff (click or drag to jump), collapsible unchanged regions (Expand / Collapse All), next/previous-change navigation, **Find** (`⌘F`) and **Go to Line** (`⌘L`), live insertion/deletion stats, and **Copy as Patch** / **Export ▸ Unified Diff…** for a `git apply`-ready unified diff of the whole comparison or the current change. When a side is a file on disk, **copy a change across** with the arrows beside the column divider (split layout), the row's context menu, or `⌥⌘→` / `⌥⌘←` (with undo), or switch to **Edit** to type in either file with a live re-diff, then **Save** (`⌘S`) in the file's own encoding and line endings; git snapshots stay read-only.
- **Paste Text** — compare snippets without saving files: paste or type into two side-by-side editors (`⌘T`) and the diff updates live as you edit, with synced scrolling and line numbers. Copy any change from one side to the other (`⌥⌘→` / `⌥⌘←`), with full undo, or flip to the split/unified Diff view.

- **Image diff** — four comparison modes with `⌘1`–`⌘4`:
  - **Two-Up** (side-by-side, horizontal or vertical)
  - **One-Up** (A/B with auto-blink)
  - **Split** (draggable slider reveal)
  - **Difference** (false-color — only the changed pixels glow), with a changed-pixel count
    ("1,284 px differ (0.42%)" or "Pixel-identical") and a tolerance slider that hides
    compression noise
  - …with synced zoom/pan, explicit Fit/zoom controls, an accessible split divider, and a pixel-dimension readout.
- **View As** — a file comparison's header can override the detected mode: show the files as **Text** or **Binary** (size and SHA-256), or try **Image** on a file detected as an image or as binary.
- **Folder diff** — recursive scan classifying every file as **Added / Removed / Modified / Identical** (or **Unknown** when the other side's subfolder can't be read), with changes-only, name, and status filters, sorting by name, status, size, or date, ignore patterns (and optionally `.gitignore`) for noise like `node_modules`, plus click-through to the right diff for each file.
- **3-way merge** — base / left / right with an editable result, per-hunk **take left / right / both (either order) / base** from the card or the keyboard (`⌃⌘1`–`⌃⌘5`, with optional auto-advance), **Resolve All** for the remaining conflicts, **Resolve Simple Conflicts** to combine both sides' edits when they change different words of the same lines, content and line-ending conflict resolution with a line-ending menu that changes the output style at any time, changed characters highlighted inside each conflict, **Show Base** to put the common ancestor between Left and Right with each side's own edit highlighted, line numbers matching the result, `⌘Z` / `⇧⌘Z` to undo and redo choices, `⌘]` / `⌘[` to step between unresolved conflicts, an overview ruler marking where they are, and save-merged output.
- **Git integration** — open any repository to browse its **commit history** or flip to a **changed-files** view with correct reference/index/working-tree snapshots — **All / Staged / Unstaged**, grouped by folder and filterable by name, extension, or status. Open an unresolved conflict in a **3-way merge** of git's base, ours, and theirs that saves to the file, and right-click files and commits to copy paths and SHAs, open them in their own tab, or show a file's **history** (following renames) and compare any revision with its previous version or another revision. A persistent **Projects** sidebar keeps your opened repositories one click away. Uses the system `git`, no libgit2.
- **Custom Comparison** — a Liquid Glass popover to compare **any** _Reference_ or _Commit_ (pick from history or **paste a commit hash**) against the **Working Copy**, another _Reference_, or _Commit_ — with swap, a **Since common ancestor (A…B)** option for pull-request-style diffs, and **Save** to revisit named comparisons later.
- **Appearance & themes** — Light, Dark, or Auto (follows the system), with a theme per appearance: Differentialis, Mariana, Monokai, One Dark, Solarized, GitHub, and a **Colorblind** pair that doesn't rely on red vs. green. Build your own in the theme editor, import JSON or `.tmTheme` color schemes, and pick the code font family and size (`⌘+` / `⌘−` / `⌘0`, or pinch). All in **Settings** (`⌘,`).
- **Live refresh** — open comparisons, folder comparisons, and repositories follow the files on disk: save in your editor or run `git add`, commit, or checkout, and the diff, file list, and history update on their own. A 3-way merge with unsaved work offers a Reload button instead of discarding it. Turn it off in **Settings ▸ Files**.
- **Liquid Glass throughout** — glass toolbars, mode switchers, popovers, and panels native to macOS 26 Tahoe.
- **In-app updates** — a quiet banner (Skip / Later / **Update**) offers new versions and installs them in place — download, EdDSA-verify, swap, and relaunch — without leaving the app, plus **Check for Updates…** in the app menu. **Settings ▸ Updates** turns automatic checks and downloads on or off and clears a skipped version. Powered by [Sparkle](https://sparkle-project.org) reading an appcast attached to the latest GitHub release.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="site/assets/screens/welcome.webp" alt="The welcome screen with text, pasted text, image, folder, merge, and repository comparisons"><br>
      <sub><b>Welcome</b> — pick a comparison, or drop files anywhere</sub></td>
    <td width="50%"><img src="site/assets/screens/paste.webp" alt="Two pasted snippets compared in side-by-side editors"><br>
      <sub><b>Paste Text</b> — live diff of pasted snippets, with per-change copy</sub></td>
  </tr>
  <tr>
    <td><img src="site/assets/screens/image-twoup.webp" alt="Two versions of an image in the Two-Up mode"><br>
      <sub><b>Image diff</b> — Two-Up, One-Up, Split, and Difference</sub></td>
    <td><img src="site/assets/screens/image-difference.webp" alt="The Difference image mode showing only changed pixels"><br>
      <sub><b>Difference mode</b> — only the changed pixels show</sub></td>
  </tr>
  <tr>
    <td><img src="site/assets/screens/folder.webp" alt="A folder comparison with a file's diff beside the list"><br>
      <sub><b>Folder diff</b> — added, removed, and modified files, filterable</sub></td>
    <td><img src="site/assets/screens/merge.webp" alt="A three-way merge with one conflict to resolve"><br>
      <sub><b>3-way merge</b> — clean changes merge themselves; conflicts wait for you</sub></td>
  </tr>
  <tr>
    <td><img src="site/assets/screens/repo.webp" alt="A repository's history with a commit's files and diff"><br>
      <sub><b>Git</b> — history, changed files, and diffs for any commit</sub></td>
    <td><img src="site/assets/screens/text-light.webp" alt="A unified text diff in the light appearance"><br>
      <sub><b>Light mode &amp; themes</b> — light, dark, or auto, with built-in and custom themes</sub></td>
  </tr>
</table>

## Keyboard shortcuts

Every command is in the menu bar, and **Help ▸ Keyboard Shortcuts** (`⌘/`) shows the full cheat sheet.

| Action | Shortcut |
| --- | --- |
| New Text / Image / Folder comparison | `⌘N` / `⇧⌘N` / `⌥⌘N` |
| New Pasted Text comparison | `⌘T` |
| Open Repository | `⌘O` |
| Close the selected comparison / close the window | `⌘W` / `⇧⌘W` |
| Next / previous change | `⌘]` / `⌘[` |
| Find in diff or merge / next / previous match | `⌘F` / `⌘G` / `⇧⌘G` |
| Go to line | `⌘L` |
| Save a 3-way merge, or files edited in a text diff | `⌘S` |
| 3-way merge: take Left / Right / Both / Both, Right first / Base | `⌃⌘1` – `⌃⌘5` |
| Refresh (a repository: history and working files) | `⌘R` |
| Toggle Split / Unified | `⌘U` |
| Show / hide invisibles | `⇧⌘I` |
| Wrap lines on / off | `⌥⌘L` |
| Copy change to B / A (pasted text, or an editable file in a text diff) | `⌥⌘→` / `⌥⌘←` |
| Image: Two-Up / One-Up / Split / Difference | `⌘1` / `⌘2` / `⌘3` / `⌘4` |
| Code font size: bigger / smaller / reset (images: zoom in / out / fit) | `⌘+` / `⌘−` / `⌘0` |
| Settings | `⌘,` |
| Go to Welcome | `⇧⌘0` |
| Keyboard Shortcuts | `⌘/` |

## Requirements

- **macOS 26 (Tahoe)** or later — the app uses the Liquid Glass APIs.
- **Xcode 26** / Swift 6.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate the project: `brew install xcodegen`.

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

### Command-line launcher

A thin `differentialis` shell script is bundled inside the app and opens a diff from any
directory. Install it from the app menu: **Differentialis ▸ Install Command Line Tool…** — one
password prompt, then it's on your `$PATH` forever. (The menu item toggles to **Uninstall…**
once installed, and shows **Update Command Line Tool…** when a newer app ships a newer launcher.)

Then:

```bash
differentialis <path>                       # open a git repository (error if not one)
differentialis fileA.txt fileB.txt           # compare two files (auto-detects text/image/folder)
differentialis folderA folderB               # folder diff
differentialis base.txt mine.txt theirs.txt  # 3-way merge
differentialis --wait fileA.txt fileB.txt    # …and wait until that comparison is closed
differentialis --version                     # print the installed launcher's version (not the app's)
```

Paths are resolved against the current directory. The launcher talks to Differentialis by bundle id
(`app.differentialis.Differentialis`), so it resolves to the registered release install — not a
stale Debug build — and works whether the app is already running or not.

#### git difftool and git mergetool

Add `--wait` and the launcher blocks until you're done in the app, which is what git's tools need.
Put this in `~/.gitconfig`:

```ini
[diff]
    tool = differentialis
[difftool "differentialis"]
    cmd = differentialis --wait -- \"$LOCAL\" \"$REMOTE\"
[merge]
    tool = differentialis
[mergetool "differentialis"]
    cmd = differentialis --wait --output \"$MERGED\" -- \"$BASE\" \"$LOCAL\" \"$REMOTE\"
    trustExitCode = true
```

- `git difftool` opens each file and moves to the next one when you click **Done** (or close the
  comparison). `git difftool --dir-diff` opens one folder comparison. Added and deleted files show
  their missing side as absent.
- `git mergetool` opens a 3-way merge whose **Save** writes the result straight to the conflicted
  file (as UTF-8). Once no conflict markers are left, saving also closes the merge and git marks the
  file resolved; a save that still has markers keeps the merge open. **Cancel Merge** (or closing
  without a resolved save) leaves the file unresolved.
- git waits until you finish, even if you close the window; reopen it from the Dock to carry on.
- If the app menu offers **Update Command Line Tool…**, choose it to get `--wait` and `--output`.

You can also launch straight into a comparison with `open` directly:

```bash
open Differentialis.app --args fileA.txt fileB.txt      # text or image diff
open Differentialis.app --args folderA folderB          # folder diff
open Differentialis.app --args base.txt mine.txt theirs.txt   # 3-way merge
open Differentialis.app --args /path/to/git/repo        # repository browser
```

## Architecture

```
Differentialis/
├── Diff/        Myers diff (generic), line diff, char highlights, diff3 merge — pure Swift, unit-tested
├── Git/         system-`git` wrapper (Process): log, diff, blobs, refs, changesets
├── Models/      Comparison + ComparisonSource (file / git blob / working copy), saved-comparison store
├── Features/    Text · Image · Folder · Merge · Repo views
└── DesignSystem/ Liquid Glass components, theme, the app mark
```

The diff and merge engines have **no dependencies** — `MyersDiff` powers both line- and character-level diffs, and a diff3 algorithm drives the 3-way merge. Git is driven through the system `git` binary, so there is nothing to vendor.

## Tests

```bash
xcodebuild -project Differentialis.xcodeproj -scheme Differentialis test
```

Covers Myers and line diff behavior, intra-line highlights, three-way merge, copying changes between
pasted texts, folder scanning and filtering, git status parsing, and real temporary-repository checks
for reference/index/working-tree comparisons.

[CI](.github/workflows/ci.yml) runs the same suite on a macOS 26 runner for pushes to `main` and pull
requests that change the app, runs the part that needs no Mac on Linux (`scripts/test-linux.sh`), and checks the README and website: every local link and image resolves, and the
site's structured data, FAQ, and sitemap are valid (`python3 scripts/check-site.py` runs that check
locally).

## Roadmap

The full, prioritized backlog is in [docs/ROADMAP.md](docs/ROADMAP.md). Highlights:

- ~~A `diff`-style command-line companion~~ — shipped; see the [command-line launcher](#command-line-launcher) above. A URL scheme is still planned.
- ~~Git mergetool / difftool support~~ — shipped; see [git difftool and git mergetool](#git-difftool-and-git-mergetool) above. Writing the `~/.gitconfig` entries for you is still planned.
- PDF export of comparisons

## License

[MIT](LICENSE) © Jenny Speelman
