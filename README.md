# Differentialis

[![CI](https://github.com/yennster/differentialis/actions/workflows/ci.yml/badge.svg)](https://github.com/yennster/differentialis/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/platform-macOS%2026-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![License](https://img.shields.io/badge/license-MIT-blue)

A free, open-source diff and merge app for Mac. Compare text files, images, and folders, resolve
three-way merges, and browse git history. Native SwiftUI, for macOS 26 or later.

**[differentialis.app](https://www.differentialis.app)** ·
[Download](https://github.com/yennster/differentialis/releases/latest) ·
[Docs](#documentation) ·
[Changelog](CHANGELOG.md) ·
[Sponsor](https://github.com/sponsors/yennster)

![Differentialis comparing two versions of a Swift file side by side, with changed lines and characters highlighted](site/assets/screens/text.webp)

## Download

Download the latest **`.dmg`** from [Releases](https://github.com/yennster/differentialis/releases/latest),
open it, and drag **Differentialis** onto **Applications** ([steps with pictures](https://www.differentialis.app/install)). It needs **macOS 26 (Tahoe)** or later, on
Apple silicon or Intel. The app is notarized by Apple and updates itself after that.

## Features

Each heading links to the details in the [feature guide](docs/features.md). Features listed under
[Unreleased](CHANGELOG.md#unreleased) in the changelog aren't in the download yet.

**[Text diff](docs/features.md#text-diff)**
- Side-by-side or unified, with word-level highlights and syntax highlighting for 20+ languages
- Ignore whitespace, case, blank lines, or anything a regular expression matches
- Moved-code highlighting, change overview ruler, Find, Go to Line, Show Invisibles, Wrap Lines
- Copy changes between files or type in either one, then save
- Copy or export a `git apply`-ready patch

**[Paste Text](docs/features.md#paste-text)**
- Compare snippets without saving files, with a live diff as you type

**[Image diff](docs/features.md#image-diff)**
- Two-Up, One-Up (blink), Split, and Difference modes with synced zoom and pan
- Changed-pixel count with an adjustable tolerance

**[Folder diff](docs/features.md#folder-diff)**
- Added, removed, modified, and identical files, with filters, sorting, ignore patterns, and `.gitignore` support
- Mark files as reviewed as you go

**[3-way merge](docs/features.md#3-way-merge)**
- Take left, right, both, or base for each conflict, by mouse or keyboard, with undo
- Resolve All, Resolve Simple Conflicts, Show Base, and an editable result
- Syntax-aware merging when [Mergiraf](https://mergiraf.org) is installed

**[Git](docs/features.md#git)**
- Commit history, file history across renames, and staged and unstaged changes
- Mark files as reviewed, and set a checkpoint to see only what changed since
- Compare any branch, tag, commit, or your working copy, and save comparisons for later
- Resolve conflicts in the app, or use it as your [`git difftool` and `git mergetool`](docs/command-line.md#git-difftool-and-git-mergetool)

**[And the rest](docs/features.md#across-the-app)**
- Light and dark themes, including a colorblind pair, plus a theme editor and `.tmTheme` import
- Comparisons refresh when files change on disk
- **Preview** Markdown, MDX, and Jupyter notebooks side by side as they read when rendered
- **View As** to override the detected file type
- In-app updates, and a [command-line launcher](docs/command-line.md)

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="site/assets/screens/paste.webp" alt="Two pasted snippets compared in side-by-side editors"><br>
      <sub><b>Paste Text</b> — live diff of pasted snippets, with per-change copy</sub></td>
    <td width="50%"><img src="site/assets/screens/image-twoup.webp" alt="Two versions of an image in the Two-Up mode"><br>
      <sub><b>Image diff</b> — Two-Up, One-Up, Split, and Difference</sub></td>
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

## Documentation

- [Feature guide](docs/features.md)
- [Keyboard shortcuts](docs/keyboard-shortcuts.md), also in the app under **Help ▸ Keyboard Shortcuts** (`⌘/`)
- [Command line, git difftool, and git mergetool](docs/command-line.md)
- [Building, testing, and architecture](docs/development.md)
- [Roadmap](docs/ROADMAP.md) and [changelog](CHANGELOG.md)

## Build from source

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`):

```bash
xcodegen generate
open Differentialis.xcodeproj
```

The app is written in Swift 6 and SwiftUI. The diff, merge, and git code has no third-party
dependencies; [Sparkle](https://sparkle-project.org) handles in-app updates.

## License

[MIT](LICENSE) © Jenny Speelman. [Packages it uses to draw formulas and diagrams](Drawing/Licenses.txt)
