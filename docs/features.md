# Feature guide

[← README](../README.md) · [Keyboard shortcuts](keyboard-shortcuts.md) · [Command line](command-line.md)

- [Text diff](#text-diff)
- [Paste Text](#paste-text)
- [Image diff](#image-diff)
- [Folder diff](#folder-diff)
- [3-way merge](#3-way-merge)
- [Git](#git)
- [Across the app](#across-the-app)

Drop files anywhere on the window, or pick a comparison on the Welcome screen. The app is native
SwiftUI, with Liquid Glass toolbars, popovers, and panels.

This guide follows the latest code. Features listed under [Unreleased](../CHANGELOG.md#unreleased) in the
changelog aren't in the download yet.

![The welcome screen with text, pasted text, image, folder, merge, and repository comparisons](../site/assets/screens/welcome.webp)

## Text diff

![Two versions of a Swift file side by side, with changed lines and characters highlighted](../site/assets/screens/text.webp)

**Reading a diff**
- **Split or unified** layout (`⌘U`). Unified shows both old and new line numbers.
- **Word-level highlights** inside changed lines. A small edit inside a word marks only its letters.
- **Whole blocks** line up with the code's structure, so an added function is shown from its first line to
  its closing brace.
- **Change bars** beside changed lines, and live counts of inserted, deleted, and modified lines.
- **Syntax highlighting**, colored by your theme: Swift, JavaScript/TypeScript, Python, Ruby, Go, Rust,
  Java, Kotlin, C-family, HTML, XML, CSS/SCSS/Less, SQL, JSON, YAML, TOML, Markdown, shell, Dockerfile,
  Makefile, and diffs and patches. Code blocks in Markdown and scripts and styles in HTML are colored in
  their own language. The language comes from the file name or a script's `#!` line. Code stays colored
  while you type, in **Edit** and in a merge's Result.
- **Moved code** is tinted at both ends and labeled with where it went. Edits made inside a moved block
  are still highlighted. Turn it off with **Highlight Moved Lines**.
- **Show Invisibles** (`⇧⌘I`) marks spaces, tabs, and `LF`/`CRLF` line endings. Line-ending and
  final-newline differences are reported too.
- **Wrap Lines** (`⌥⌘L`) on or off. Unwrapped, both halves of a split diff scroll sideways together.
- **Tab Width** of 2, 4, or 8, in Settings.

**Ignoring noise**
- Match lines exactly, or ignore whitespace, case, or blank lines.
- **Text filters** ignore whatever a regular expression matches. Timestamps, UUIDs, memory addresses, and
  `//` or `#` comments are built in, and you can add your own in **Settings ▸ Text Filters**.

**Getting around**
- Next and previous change (`⌘]` / `⌘[`), **Find** (`⌘F`), and **Go to Line** (`⌘L`).
- A **change overview ruler** beside the diff. Click or drag it to jump.
- Unchanged regions collapse, with Expand All and Collapse All.

**Changing files**
- When a side is a file on disk, **copy a change across** with the arrows beside the column divider
  (split layout), the row's context menu, or `⌥⌘→` / `⌥⌘←`, with undo.
- Switch to **Edit** to type in either file with a live re-diff.
- **Save** (`⌘S`) keeps the file's own encoding and line endings. Git snapshots are read-only.

**Sharing**
- **Copy as Patch** and **Export ▸ Unified Diff…** produce a patch that `git apply` accepts, for the
  whole comparison or just the current change. For files in a repository, the whole patch keeps symbolic
  links and any change of file mode (such as `chmod +x`), with or without edits.

## Paste Text

![Two pasted snippets compared in side-by-side editors](../site/assets/screens/paste.webp)

- Press `⌘T` and paste or type into two side-by-side editors. The diff updates as you edit.
- Synced scrolling and line numbers.
- Copy any change to the other side (`⌥⌘→` / `⌥⌘←`), with undo.
- Flip to the split or unified **Diff** view at any time.

## Image diff

| Mode | Shortcut | What it shows |
| --- | --- | --- |
| **Two-Up** | `⌘1` | Both images side by side, horizontally or vertically |
| **One-Up** | `⌘2` | One at a time, switching between A and B, with auto-blink |
| **Split** | `⌘3` | A draggable divider that reveals one image over the other |
| **Difference** | `⌘4` | Only the pixels that changed |

- Zoom and pan stay in sync, and pixel dimensions are always shown. **Fit** fills the pane; **1:1** shows
  one image pixel per screen pixel, on both sides even when their sizes differ.
- At twice actual size or more, including small images enlarged by Fit, pixels are drawn as crisp
  squares instead of being smoothed.
- The canvas menu in the bottom bar puts a checkerboard, black, white, or gray behind the images, for
  judging transparent, light, or dark artwork.
- The eyedropper button opens the **pixel inspector**: the position under the pointer, both sides' colors as
  hex and RGBA, the change in each channel, and the surrounding pixels enlarged. Values are the ones in the
  files when both use the same RGB color space; otherwise they are converted to one, and the panel names it.
  A pair that would take more than 1 GB of memory to read shows no colors.
- An image of over 200 million pixels (100 million at 16 bits per channel) is drawn from a smaller copy, so it
  looks coarser when zoomed in. So is a side of over 125 million pixels (62 million at 16 bits) when the pair
  would take more than 1 GB of memory, and a side of the same size as one that is. Sizes and positions are still
  the original's. GIF, TIFF, BMP, PSD, WebP, and interlaced PNG files that take over about 1.8 GB aren't shown.
- **Difference** counts the changed pixels, for example "1,284 px differ (0.42%)" or "Pixel-identical".
  Its tolerance slider hides compression noise. A result of over 200 million pixels is drawn smaller, but every
  pixel is still compared and counted. A pair that would take more than 4 GB of memory to compare
  shows how much it needs and what your Mac has; **Compare Anyway** goes ahead with that pair until it reloads,
  and isn't offered above four times your Mac's memory. A rotated photo that would take more than 2 GB to
  turn upright isn't opened.

![The Difference image mode showing only changed pixels](../site/assets/screens/image-difference.webp)

## Folder diff

![A folder comparison with a file's diff beside the list](../site/assets/screens/folder.webp)

- A recursive scan marks every file **Added**, **Removed**, **Modified**, or **Identical**, or **Unknown**
  when the other side's subfolder can't be read.
- List the files flat, or as a **tree** with change counts on every folder and Expand All / Collapse All.
- Filter by name or status, or show only changes.
- Sort by name, status, size, or date, or put tests first.
- Mark files as reviewed as you go, as in a [git file list](#git).
- Skip noise like `node_modules` with ignore patterns, and optionally follow `.gitignore`.
- Select a file to open the right diff for it.

## 3-way merge

![A three-way merge with one conflict to resolve](../site/assets/screens/merge.webp)

- Pick base, left, and right. One-sided changes merge themselves and conflicts wait for you.
- Take **left, right, both (in either order), or base** for each conflict, from its card or the keyboard
  (`⌃⌘1` to `⌃⌘5`), with an option to advance to the next conflict.
- **Resolve All** settles every remaining conflict at once.
- **Resolve Simple Conflicts** combines both sides when they change different words of the same lines.
- When both sides edited neighboring lines, both edits are kept and marked **Both sides edited nearby
  lines**. A count in the header steps through them.
- **Try Syntax-Aware Merge**, in the Resolve All menu, merges by syntax with
  [Mergiraf](https://mergiraf.org) when it's installed (`brew install mergiraf`) and knows the file's
  language. It shows what it would change before you use it. Swift isn't supported.
- **Show Base** puts the common ancestor between Left and Right, with each side's own edit highlighted.
- Code is colored by syntax in Review, as in text diffs.
- Changed words are highlighted inside each conflict, and line numbers match the result.
- Step between unresolved conflicts with `⌘]` / `⌘[`. An overview ruler marks where they are.
- Undo and redo choices with `⌘Z` / `⇧⌘Z`.
- Line-ending conflicts are resolved too, and you can change the output's line endings at any time.
- Saving keeps the encoding the three files share, or uses UTF-8 when they differ.
- Edit the result by hand before you save it. **Find** and **Go to Line** work here too.

## Git

![A repository's history with a commit's files and diff](../site/assets/screens/repo.webp)

- **History:** browse commits on any branch or tag, with branch and tag labels and full commit messages.
- **Changed files:** All, Staged, or Unstaged, grouped by folder and filterable by name, extension, or
  status.
- **Reviewed files:** tick a file once you've read it (`⌥⌘R`), see "5 of 12 reviewed", and go to the next
  unreviewed one (`⌥⌘]`). The mark clears if the file changes again, but not when you stage or commit
  that same change. Marks last until you quit. On a conflict, the mark is for its two sides, not for
  how you resolve it.
- **Sort files** by name, largest change, or tests first.
- **Checkpoints:** choose **Set Checkpoint** (the flag in the toolbar) once you've reviewed the working
  copy, and the Checkpoint list shows only what has been saved since. The checkpoint stays until you set a
  new one or remove it, or the cache gets too large. It is kept in the app's cache, never in the repository,
  and the list says so when a file was too large to keep. A submodule is listed when
  it moves to another commit, not for edits inside it.
- **Trust:** a repository whose own settings, or a submodule's, name a program (a filter, or one that
  downloads files) opens with it off, and the app lists the exact commands. **Trust** lets them run;
  **Keep Off** compares filtered files as git stores them. A changed command asks again. Trust covers the
  command, not what a script it names contains. Downloads are also off, and the app asks, when links in
  the git folder would have them write somewhere outside it.
- **Conflicts:** open an unresolved file in a 3-way merge of git's base, ours, and theirs. Saving writes
  to the file.
- **File history:** follow one file across renames, and compare any revision with the previous one or
  another.
- **Custom Comparison:** compare any branch, tag, or commit (or a pasted hash) with the working copy or
  another one. **Since common ancestor (A…B)** gives a pull-request-style diff. Save comparisons to
  reopen them later.
- Right-click files and commits to copy paths and SHAs or open them in their own tab, or compare a
  commit with `HEAD` or the working copy.
- Right-click a commit to **Copy as Patch** or **Export as Patch…**: every file it changed, binary files
  included, in a patch that `git apply` accepts. A merge is compared with its first parent.
- Submodules and symbolic links are compared the way git stores them.
- The **Projects** sidebar keeps your repositories one click away.

Differentialis uses the system `git`. To launch it from git, see
[git difftool and git mergetool](command-line.md#git-difftool-and-git-mergetool).

## Across the app

**Appearance and themes**
- Light, Dark, or Auto, with a separate theme for each: Differentialis, Mariana, Monokai, One Dark,
  Solarized, GitHub, and a **Colorblind** pair that doesn't rely on red vs. green.
- Build your own in the theme editor, import JSON and `.tmTheme` color schemes, or export a theme.
- Choose the code font and its size (`⌘+` / `⌘−` / `⌘0`, or pinch).

![A unified text diff in the light appearance](../site/assets/screens/text-light.webp)

**Live refresh**
- Open comparisons, folders, and repositories update when files change on disk, such as after an editor
  save or a commit.
- A merge with unsaved work offers a Reload button instead of discarding it.
- Turn it off in **Settings ▸ General**.

**View As**
- Override the detected type from a file comparison's header: **Text**, **Binary** (format, size, and SHA-256), or
  **Image** for a file detected as an image or binary. Markdown files and Jupyter notebooks
  also have **Preview**.

**Markdown preview**
- Choose **Preview** from View As on a Markdown file, or in Paste Text, to compare two versions as they
  read when rendered, split or unified. A paragraph that was only rewrapped isn't a change.
- Pick how changes are marked from the highlighter menu or in **Settings ▸ Text**: **Tinted
  Blocks**, **Tracked Changes**, or **Labeled Cards**.
- `.mdx`, `.qmd`, and `.Rmd` files have it too. An MDX component shows by name with its properties, and
  imports and `{expressions}` show as code.
- Jupyter notebooks (`.ipynb`) compare cell by cell, with their saved output as text. Pictures and HTML in
  the output are named, not shown. A cell's run number isn't a change.
- GitHub alerts (`> [!NOTE]`) and footnotes show as they do on GitHub.
- **Layout**, in the highlighter menu and **Settings ▸ Text**: **Finished Page**, **Title Cards**, or
  **Margin Icons**.
- Links open only if they go to a web or mail address, and never if their text shows an `http` or `www`
  address on another site. Hover a block to see where its links go. HTML shows as text, so opening a
  document never runs or downloads anything.
- Each side shows the pictures its own version has: from the same commit, the index, or the working copy, or
  from beside the document outside a repository. A replaced picture is a change. PNG, JPEG, GIF, WebP, and
  HEIC up to 20 MB show; pictures from the web, Git LFS pictures in a commit, and ones reached through a link
  keep their descriptions, as do all pictures in tables and in checkpoint comparisons.
- Formulas (`$x$`, `$$x$$`, and `math` fences) and `mermaid` diagrams are drawn, and outlined or tinted if they
  changed. One that can't be drawn shows its source. MDX files show `$` as it is written.
- Files over 500 KB, and ones with extreme nesting or tables, aren't previewed. The text diff still shows
  them.

**Binary files**
- See each file's size, format (recognized from its contents), and SHA-256, plus how much the size
  changed and where the first different byte is.
- Compare two binary property lists as XML with **Contents**. If they open as
  text (compiled `.strings` files, or any property list compared between two commits), choose
  **Binary** from View As first.

**File details**
- The ⓘ button shows the properties of the files being compared.
- Hover a name in the comparison header for its full path, or right-click it to copy the path or reveal
  the file in Finder.

**Updates**
- A banner offers new versions (**Skip**, **Later**, or **Update**) and installs them in place, or choose
  **Check for Updates…** in the app menu. Each download's signature is verified first.
- **Settings ▸ General** controls automatic checks and downloads, and clears a skipped version. Powered
  by [Sparkle](https://sparkle-project.org).
