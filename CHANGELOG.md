# Changelog

All notable changes to Differentialis are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and the project uses
[Semantic Versioning](https://semver.org/).

When cutting a release, add a dated section here. It becomes the release notes when the new version
reaches `main` and CI publishes it.


## [Unreleased]

## [0.12.0] — 2027-01-01

This release colors code while you edit it, and fixes long freezes in large folder comparisons.

### Added
- **Syntax colors while you edit.** A merge's Result and a text comparison's Edit mode now color code as you type, in
  your theme's colors ([#107](https://github.com/yennster/differentialis/issues/107)).

### Changed
- **Typing a name in a folder comparison's list selects that file or folder.** It used to match the letter of the
  file's status.

### Fixed
- **Large folder comparisons no longer freeze for seconds near the end of the list.** With 50,000
  changed files, a click or arrow key far down the list took 4 to 5 seconds, and clearing a search there up to
  about 20 ([#256](https://github.com/yennster/differentialis/issues/256)).
- **On macOS 27, the arrow keys work again after a click in a folder comparison's list.** The click selected the file,
  but the keys went to whatever had the keyboard before.

## [0.11.3] — 2026-12-31

This release fixes a security problem for anyone who uses Git LFS. Please update.

### Security
- **A crafted repository can no longer replace files outside its folder.** With Git LFS set up, opening such a
  repository, or a file in it, could do that without the question that the app asks first.

### Fixed
- **Git LFS files download again from a remote on the same Mac.** In a repository with its own `lfs.storage`
  setting, a file from a `file://` remote showed as a pointer
  ([#224](https://github.com/yennster/differentialis/issues/224)).
- **A repository's `lfs.storage` setting no longer applies to its submodules.** Looking for changes could leave
  copies of a submodule's changed files in the main repository's Git LFS folder.
- **Diagrams no longer wait for every formula in another window.** In the Markdown preview, a document full of slow
  formulas held back all diagrams until it was done
  ([#249](https://github.com/yennster/differentialis/issues/249)).
- **A formula or diagram is no longer given up on because of memory that earlier ones used.** The process that draws
  them starts afresh when it has grown large.
- **A formula that can't be drawn again no longer leaves a gap when you scroll back to it.** Its source shows
  without waiting for the rest of its paragraph.

## [0.11.2] — 2026-12-31

This release fixes a repository's history pushing the sidebar and the diff's controls out of view, and long
hangs with changed files in thousands of folders.

### Fixed
- **A commit's message no longer pushes a repository's history out of view.** With a short message, the
  sidebar looked empty, the list headers were missing, and the diff's controls sat under the toolbar
  ([#259](https://github.com/yennster/differentialis/issues/259)).
- **Changed files spread over thousands of folders no longer hang the app.** With 50,000 changed files in 10,000
  folders, each click, arrow key, or search in Changed Files froze it for about 20 seconds or more. A click now
  takes about half a second, an arrow key a little over a second, and opening or refreshing the list several. When it opens with more than 500 folders,
  a folder's name scrolls with its files instead of staying at the top. Filtering and marking files as reviewed
  are faster in commits and other Git file lists too.
- **A very large image is no longer refused because of one color.** An image that is drawn from a smaller copy,
  such as a TIFF or GIF of over 200 million pixels, was reported as too large when that copy's top-left pixel was
  exactly `#5A5A5A`.

### Security
- **Repositories on FAT and exFAT disks are checked in full every time.** Before git runs, the app checks a
  repository's settings and Git LFS folders, and skips those that haven't changed. These disks, such as most
  USB sticks, may not show every change, so nothing is skipped there now, nor on any other local disk
  that isn't APFS or HFS+. That takes longer, most of all with many submodules or Git LFS files.

## [0.11.1] — 2026-12-29

This release fixes long hangs in folders with tens of thousands of files, and very large images that showed
up empty.

### Fixed
- **Folders with tens of thousands of files no longer hang the app for minutes.** Opening one, or typing a single
  letter in its filter, could hang for a minute or more. The list is now filtered, sorted, and arranged in the
  background, and only the rows on screen are made. Very large folders can still pause it for a few seconds, or
  about ten when the open file is near the end of the list.
- **← and → work after Collapse All.** When a closed folder hides the open file, → opens that folder and ←
  selects it. Before, they did nothing until you picked a row.
- **Two-Up, One-Up, and Split show very large images.** The panes stayed empty for an image of about 1 GB or
  more once decoded, and Two-Up could leave one side empty for a smaller pair. An image that takes over 800 MB
  decoded (200 million pixels, or 100 million at 16 bits per channel), or a pair that takes over 1 GB, is now
  drawn from smaller copies, while the size, zoom, and pixel positions are still the original's. Some formats,
  such as TIFF and GIF, still can't be shown above about 1.8 GB.
- **A damaged image says so.** A file that only starts like an image showed as "0 × 0 px" in an empty pane. The
  other side now fills the view, with a note that this one couldn't be decoded.
- **The pixel inspector says when images are too large to read,** instead of only that colors can't be read.
- **The index of a shared repository stays readable for the team.** With `core.sharedRepository` set, comparing
  could leave an index that teammates couldn't read, depending on your umask. It now keeps the permissions it
  had. If teammates can't read one now, run `git add` on a changed file in Terminal once. New Git LFS files
  and downloaded objects still follow your umask.

### Changed
- **Less waiting with Git LFS on a network folder.** Before git runs, the app looks for links that would have a
  download write outside the repository. With Git LFS that meant listing up to 256 folders for every git
  command. It now skips those that only hold folders and haven't changed. A link added later is still found.

## [0.11.0] — 2026-12-29

The Markdown preview reads more kinds of files, and now draws pictures, formulas, and diagrams.

### Security
- **Difference asks before it compares huge images.** A small file from someone else can hold an
  enormous image, and Difference decoded all of it. A pair that would take more than 4 GB now shows how much
  it needs and what your Mac has, and is only compared if you choose **Compare Anyway**. A rotated photo that
  would take more than 2 GB to turn upright isn't opened. A PDF named like an image is measured by its page
  size, not by the images inside it.

### Added
- **Preview for MDX, Quarto, R Markdown, and Jupyter notebooks.** View As ▸ Preview now reads `.mdx`,
  `.qmd`, `.Rmd`, and `.ipynb` files. MDX components show by name with their properties, and notebooks
  compare cell by cell with their saved output, so running one again isn't a change. No code in a file
  ever runs.
- **GitHub alerts and footnotes in the Markdown preview.** `> [!NOTE]` and its siblings show as alerts, and
  footnotes are numbered and listed at the end.
- **Pictures in the Markdown preview.** Each side shows the picture its own version has, and a replaced picture
  is a change even when the text is the same. Pictures come only from the repository, or for other files from
  beside the document; nothing is downloaded.
- **Formulas and Mermaid diagrams in the Markdown preview.** `$x$`, `$$x$$`, and fences of `math` and `mermaid`
  are drawn, old and new. That happens in a separate process with no access to your files or the network, so a
  broken one can't harm the app; its source shows instead.
- **Three layouts for the Markdown preview:** Finished Page, Title Cards, and Margin Icons, in
  **Settings ▸ Text** and the preview's highlighter menu.

### Fixed
- **The message for images that can't be opened fills the pane.** It left empty bands above the file names and
  below the zoom controls.
- **Difference shows very large results.** The picture could stay empty. One of over 200 million pixels is now
  drawn smaller, with every change kept and counted.

## [0.10.0] — 2026-12-28

This release adds a pixel inspector to image comparisons and a tree view to folder comparisons.

### Added
- **Pixel inspector for images.** The eyedropper button above an image comparison opens a panel for the pixel
  under the pointer: its position, its color on both sides as hex and RGBA, how much each channel changed, and
  the pixels around it enlarged. In Two-Up a ring marks the same pixel in the other image. The panel moves
  aside when the pointer comes near.
- **Tree view for folder comparisons.** A switch above the file list groups the files under their folders,
  with each folder's added, removed, and modified counts. Collapse the folders you're done with one at a
  time, all at once, or with `←` and `→`. A folder that holds only another folder shares its row.

### Changed
- **Difference reads the colors of grayscale and palette images more exactly.** It now uses the color space
  stored in the image, so the changed-pixel count of such a pair can differ a little from before.

### Fixed
- **Zoomed-in images line up.** Zooming far into an image from Fit could draw it a few screen pixels off,
  so the two sides didn't match exactly.
- **A slow start no longer makes a normal download look endless.** In a partial clone, when git's helper
  programs were slow to start, Differentialis could stop an ordinary download and keep that repository's
  downloads and filters off until you reopened the app.

## [0.9.2] — 2026-12-28

A security release: opening a repository from someone else could start programs without end, even after you
quit the app, so everyone should update.

### Security
- **A repository can't keep git starting itself forever.** A partial clone from someone else could make git
  start hundreds of copies of itself every second as soon as you opened the repository, and they went on
  after you quit the app. Differentialis now stops them, and keeps that repository's downloads and filters
  off until you next open the app. Whatever needs a file the repository doesn't have says so instead.
  Quitting, or a filter that takes too long, now also stops what git started.

## [0.9.1] — 2026-12-28

A security release: opening a repository from someone else could replace files of yours outside it, so
everyone should update.

### Security
- **Downloads can't write outside a repository without asking.** A repository from someone else could hold
  links that lead out of its git folder. When Git LFS or git downloaded a file for it, the download could
  replace one of your own files as soon as you opened the repository. Such a repository now opens with its
  downloads off, and the app lists the places outside it that they would write to. Choose **Trust** if you
  put a link there yourself, such as to a shared Git LFS folder. Links that stay inside the git folder never
  ask. If the places can't all be listed, downloads and filters stay off without asking.
- **Asks before a repository's own settings save passwords in a plain file.** Downloads for a repository
  whose settings choose git's `store` password helper stay off until you choose **Trust**.
- **Viewing doesn't tidy a repository up.** After it downloaded a missing file, git could also repack the
  repository, or fetch more from addresses its settings name. The app now leaves that to your own git.

## [0.9.0] — 2026-12-26

This release closes several ways a repository from someone else could run programs on your Mac when you
opened it, so everyone should update. It also copies or exports a whole commit as a patch, and sorts
Settings into tabs.

### Security
- **Opening a repository no longer runs its file system monitor or hooks.** Git starts the program a
  repository's `core.fsmonitor` setting names, and its `post-index-change` hook, while it looks for changed
  files, so a repository from an untrusted archive could run code as soon as it was opened. Differentialis
  now turns both off for every git command it runs. In a very large repository that relies on a monitor,
  listing changes can take longer.
- **Viewing a disguised entry no longer runs a program.** An entry in a repository that looks like a file
  but names a commit could run a text conversion or signature program from the repository's settings when
  you opened it ([#218](https://github.com/yennster/differentialis/issues/218)).
- **Asks before a repository runs its own programs.** When a repository's own settings, or a submodule's,
  name a filter or a program that downloads files, it opens with them off and the app lists the exact
  commands. Choose **Trust** to let them run, or **Keep Off**. The app remembers what you trust and asks
  again if a command changes. Until you
  choose, and after **Keep Off** until you quit, every filter in that repository is off, so its Git LFS
  files show as pointers. A program named in a remote's URL never runs, and downloads never save
  cookies to a file the repository picks. Git LFS as you normally install it, and ordinary partial clones, never ask
  ([#218](https://github.com/yennster/differentialis/issues/218)).

### Added
- **A whole commit as a patch.** Right-click a commit in a repository's history and choose **Copy as
  Patch** or **Export as Patch…**. The patch has every file the commit changed, including images and
  other binary files, renames, and file modes, and `git apply` accepts it. A merge is compared with its
  first parent, as the app shows it
  ([#110](https://github.com/yennster/differentialis/issues/110)).

### Changed
- **Settings has tabs.** General, Appearance, Text, Text Filters, and Folders replace one long page,
  and links such as **Edit Text Filters…** open the right one.
- **Tidier pop-ups and summaries.** Keyboard Shortcuts, File Properties, the theme editor, and the "No
  differences" and binary file summaries follow macOS 26's standard styles, and a merge conflict's
  buttons say **Use Left** and **Use Right**.

### Fixed
- **Copy arrows no longer cover line numbers.** In a split text diff, the **→** / **←** arrows at the
  start of each change have their own space beside B's line numbers
  ([#208](https://github.com/yennster/differentialis/issues/208)).
- **`⌘=` zooms images.** Over an image comparison it enlarged the code font instead; now it zooms,
  as `⌘+` does ([#204](https://github.com/yennster/differentialis/issues/204)).

## [0.8.0] — 2026-12-24

### Added
- **Markdown preview.** Choose **Preview** from View As on a Markdown file (`.md`, `.markdown`), or
  in Paste Text, to compare how two versions read once rendered: headings, lists, task lists, tables,
  quotes, and code in the current theme. It works in Split and Unified, on files and git snapshots,
  and steps through changes with `⌘]` / `⌘[`. Changes show as **Tinted Blocks** (the default),
  **Tracked Changes**, or **Labeled Cards**; pick one from the highlighter menu in the preview or in
  **Settings ▸ Markdown Preview**. Nothing in a document is run or downloaded: HTML shows as text and
  images as their descriptions
  ([#159](https://github.com/yennster/differentialis/issues/159)).
- **File mode changes.** A file in a repository whose permissions changed (`chmod +x`), or that
  became a link, now shows a banner such as "File mode changed: 100644 → 100755" above its diff.
  Before, a change of permissions alone opened as "No differences". **Copy as Patch** and
  **Export ▸ Unified Diff…** work for such a text file, and make a patch `git apply` accepts
  ([#110](https://github.com/yennster/differentialis/issues/110)).
- **Mark files as reviewed.** Every row in a repository's, a commit's, or an open changeset's file
  list, and every difference in a folder comparison, has a check to tick once you've read it
  (**View ▸ Mark as Reviewed**, `⌥⌘R`). The list shows how far along you are, such as "5 of 12
  reviewed", and **View ▸ Next Unreviewed File** (`⌥⌘]`) opens the next one. A mark belongs to the
  exact change you read: it clears when the file changes again, and stays when you stage or commit
  that same change (a partly staged file, compared with something else once staged, needs another
  look). Marks last until you quit
  ([#169](https://github.com/yennster/differentialis/issues/169)).
- **Sort changed files.** The sort menu beside the file filters in git lists orders them by
  **Name** (the default), **Largest Change**, or **Tests First**; folder comparisons gain Tests
  First ([#169](https://github.com/yennster/differentialis/issues/169)).
- **Checkpoints.** Review a working copy, choose **Set Checkpoint** (the flag in a repository's
  toolbar), and the new **Checkpoint** list beside All, Staged, and Unstaged shows only what has
  changed since: useful while a coding agent or a long edit keeps going. Committing or staging
  doesn't add rows; only new content does. Each repository has one checkpoint, kept in the app's
  cache until you replace or remove it or the cache gets too large; nothing is written to the
  repository. Changed files over 50 MB, or past 250 MB in all, aren't kept, and the list says so
  ([#170](https://github.com/yennster/differentialis/issues/170)).
- **Syntax highlighting for more languages.** Text diffs now color Rust, Go, Java, Kotlin, Ruby
  (including `Gemfile`, `Podfile`, and `Rakefile`), SQL, HTML, XML (including SVG and property
  lists), CSS, SCSS and Less, TOML, Dockerfiles, and makefiles. Files whose name says nothing about
  their language, such as extensionless scripts, are recognized by their `#!` line. Code blocks in
  Markdown that name a language, and scripts and styles in HTML, are colored in that language, and
  `.diff` and `.patch` files have their headers, added lines, and removed lines colored
  ([#107](https://github.com/yennster/differentialis/issues/107)).
- **Syntax highlighting in merges.** Review colors code the way text diffs do, in conflict cards,
  merged changes, and unchanged lines (faded there)
  ([#107](https://github.com/yennster/differentialis/issues/107)).
- **Colorblind themes.** Settings ▸ Theme has a new **Colorblind** theme for Dark and one for
  Light that don't rely on red vs. green: added lines are blue, removed ones orange (rust in
  Light), modified ones pink (purple in Light), and conflicts yellow (olive in Light). Moved
  lines are near-white (navy in Light) instead of violet, which can look the same as blue. Change
  badges and counts meet the WCAG AA contrast ratio (4.5:1). The other themes are unchanged.
  Theme files accept an optional `moved` color
  ([#103](https://github.com/yennster/differentialis/issues/103)).
- **Show Base in merge conflicts.** The **Show Base** button in merge Review's header (also
  **View ▸ Resolve Conflict ▸ Show Base**) adds the common ancestor as a column between Left and
  Right in every conflict card. With it on, Left and Right each highlight what they changed from
  Base rather than from each other, and Base marks the characters either side replaced or deleted,
  so you can see each side's own edit. An add/add conflict, which has no Base, keeps the Left
  against Right highlights. The Base column's **Use** button takes the place of Use Base, and Find
  searches Base while it's shown. Off by default; the choice is remembered
  ([#58](https://github.com/yennster/differentialis/issues/58)).
- **Moved code is highlighted.** When a block of lines moves (a function moved further down, a
  paragraph moved up), the text diff no longer shows it only as an unrelated deletion and
  insertion: both ends are tinted violet, the first line of each carries a **Moved to B** /
  **Moved from A** label that jumps to the other end, and edits made inside the moved code are
  still highlighted. Re-indented moves count, and a line added inside a
  moved block stays a plain insertion. Turn it off with **Highlight Moved Lines** in the
  line-matching menu or Settings
  ([#60](https://github.com/yennster/differentialis/issues/60)).
- **Wrap Lines on or off.** Text diffs, merge Review and Result, and pasted-text editors have
  always wrapped long lines; **View ▸ Wrap Lines** (`⌥⌘L`, also in Settings) now turns that off
  for one row per line. Unwrapped, the split diff's two halves and every row scroll sideways
  together, so rows stay aligned: swipe sideways, Shift-scroll, or drag the bar under the list.
  Find and Next/Previous Change scroll sideways to what they find. Wrapped rows now show their
  line number beside the first line instead of halfway down, with the shorter half of a split row
  starting at the top and change bars running unbroken down a unified change
  ([#56](https://github.com/yennster/differentialis/issues/56)).
- **Text filters: ignore differences matching a regular expression.** Settings ▸ Text Filters
  lists named regular expressions whose matches don't count as differences, so timestamps, UUIDs,
  memory addresses, or comments that change on every run stop burying the real changes. Built-ins
  cover ISO 8601 timestamps, UUIDs, memory addresses (`0x` and nine or more hex digits), `//`
  comments (and `/* */` comments that close on the same line), and `#` comments (a `#` followed
  by a space or the line's end, so not shebangs, `#define`, Swift macros, or Rust attributes),
  all off until you turn them on, and you can add your own. Patterns match within one line. Turn
  filters on and off from the line-matching menu in a text comparison's toolbar; like the
  whitespace and case options, they apply to every comparison. Lines that differ only in
  filtered text match and are drawn dimmed rather than hidden, filtered text is never highlighted
  inside a changed line, and a line a filter leaves blank (a comment-only line) is treated like a
  blank line ([#55](https://github.com/yennster/differentialis/issues/55)).
- **Branch and tag labels and full commit messages in History.** Commit rows show small capsules for
  the branches, remote branches, and tags pointing at each commit (two, then "+N" with the rest in
  its tooltip), with the checked-out branch outlined (a detached HEAD gets its own capsule). The
  selected commit's header shows every label and the whole message under the subject, read only when
  the commit is selected; a long message starts collapsed behind **Show More**, and the text is
  selectable. When a rebase or amend moved the commit date, the header shows it beside the author
  date ([#29](https://github.com/yennster/differentialis/issues/29)).
- **Type directly in a file diff.** A text diff where a side is a file on disk now has a
  **Diff / Edit** switch in its toolbar. **Edit** shows both files in editors you can type in,
  re-diffed as you pause, with changed lines and characters highlighted and the two panes
  scrolling together. Smart quotes, dashes, and autocorrect stay off; Return and pasted text take
  the file's own line endings, and characters its encoding can't hold are refused. **Copy to A /
  B** (and `⌥⌘←` / `⌥⌘→`) copy the current change from editor to editor, `⌘]` / `⌘[` step between
  changes, `⌘F` searches the focused editor, and `⌘Z` undoes typing. Edits stay unsaved like copied
  changes until **Save** (`⌘S`). A git snapshot or another side that can't be edited shows its
  text read-only, with a lock saying why
  ([#52](https://github.com/yennster/differentialis/issues/52)).
- **Comparisons and repositories refresh when files change on disk.** Save a file in your editor and
  its open text, image, or binary comparison reloads within about a second; a folder comparison
  rescans in place, keeping its list on screen. In a repository, `git add`, a commit, a checkout, or
  a saved file updates Changed Files, History, and the open diff without pressing ⌘R (git's own
  bookkeeping, such as object writes and `FETCH_HEAD`, is ignored). A 3-way merge with nothing to
  lose reloads too, but one with unsaved choices or edits shows a **Reload…** banner instead of
  discarding them, and saving the merge over one of its own files doesn't count as a change. A text
  diff with unsaved copied changes keeps showing them and says when that file changed on disk, with
  **Reload from Disk…** to save or discard them first, or **Keep Edits** to dismiss the notice until
  the file changes again. Turn it off with **Settings ▸ Files ▸ Refresh automatically when files
  change** ([#25](https://github.com/yennster/differentialis/issues/25)).
- **Full paths in the comparison header.** Hover a side's name to see its full path, or right-click
  it for **Copy Path**, **Copy File Name**, and **Reveal in Finder**. A git snapshot isn't a file on
  disk, so it offers its path in the repository (**Copy Relative Path**) and no Reveal. Long file
  names now shorten in the middle and no longer push out "Working Copy" or "Index"; a long
  branch or revision label can still be shortened, and the tooltip shows it in full
  ([#108](https://github.com/yennster/differentialis/issues/108)).
- **Merges point out edits on neighboring lines.** When Left changes a line and Right changes the
  one next to it, the merge keeps both edits without a conflict, although git would report one.
  Those changes now say **Both sides edited nearby lines**, and a count in the header steps through
  them. They don't block saving, and making a choice there, even keeping what was taken, clears the
  note ([#168](https://github.com/yennster/differentialis/issues/168)).
- **Syntax-aware merges with Mergiraf.** If [Mergiraf](https://mergiraf.org) is installed
  (`brew install mergiraf`), a merge with conflicts in a language it knows offers **Resolve All ▸
  Try Syntax-Aware Merge…**. It can combine edits that only look like conflicts, such as two added
  imports or JSON keys. You see what it would change first and choose whether to use it, and
  **Reset from Review** undoes it. Mergiraf doesn't support Swift
  ([#171](https://github.com/yennster/differentialis/issues/171)).
- **More about binary files.** A binary comparison now names each file's format from its contents
  (a ZIP archive, a SQLite database, a Mach-O binary with its architectures, and so on), and shows
  exact byte counts, how much the size changed, and the offset of the first byte that differs.
  A button copies each SHA-256
  ([#104](https://github.com/yennster/differentialis/issues/104)).
- **Compare binary property lists as text.** When both files are binary property lists, switch from
  **Summary** to **Contents** to compare them as XML in the text diff. Keys are sorted, so only
  real changes show ([#104](https://github.com/yennster/differentialis/issues/104)).
- **`differentialis --version`** prints the installed command-line launcher's version. If
  the tool is already installed, choose **Update Command Line Tool…** in the app menu to get it
  ([#108](https://github.com/yennster/differentialis/issues/108)).
- **Sharp pixels when you zoom into an image.** Once an image pixel covers two or more screen
  pixels, it's drawn as a crisp square instead of a blur, in every image mode. That includes small
  images such as icons, which Fit already enlarges. A new **1:1** button beside **Fit** shows actual
  pixels on both sides, lined up with each other, and a canvas menu puts a checkerboard (the
  default), black, white, or gray behind the images. Split no longer shows B through the transparent
  parts of A, and files with several sizes, such as `.icns`, show the largest
  ([#105](https://github.com/yennster/differentialis/issues/105)).

### Changed
- **A calmer window that follows macOS 26's design.** The toolbar shows what's open. File lists
  float their filter bar on glass above the rows, and comparison headers are
  plain content instead of glass on glass. The sidebar no longer repeats the app's name, and file
  and commit lists open narrower, leaving more room for the diff.
- **Whole changed words are highlighted.** Inside a changed line, text diffs, merge conflicts, and
  pasted-text editors now highlight whole words instead of every letter that differs, so a rewritten
  word is no longer broken into scattered letters. A small edit inside a word, such as `color` to
  `colour`, still highlights only the letters that changed
  ([#167](https://github.com/yennster/differentialis/issues/167)).
- **Added and removed code lines up with its structure.** When a function or block is added or
  removed, text diffs and exported patches now show it whole instead of starting at the previous
  one's closing brace
  ([#166](https://github.com/yennster/differentialis/issues/166)).

### Fixed
- The text diff's previous and next change buttons have tooltips and VoiceOver labels, like the
  other toolbar buttons.
- **Large merges open without freezing.** Merge Review used to lay out every line of a long
  unchanged stretch or resolved change at once, so a 10,000-line file with one conflict froze the
  window on open. Long stretches are now drawn a few dozen lines at a time as you scroll. When a
  text diff is superseded (a toggled option, another file picked), its line-matching step now stops
  early instead of running to the end in the background, and the diff engine no longer sizes a
  working buffer by the whole file's length
  ([#102](https://github.com/yennster/differentialis/issues/102)).
- **Diff options apply faster.** Changing Ignore Whitespace, Ignore Case, or another line-matching
  option no longer reads both files (or runs git) again when they haven't changed, and syntax
  colors aren't worked out while syntax highlighting is off
  ([#102](https://github.com/yennster/differentialis/issues/102)).
- **Large folders and repositories respond faster.** A folder comparison filters and counts its
  files once per change instead of many times per redraw, so typing a filter or picking a file in a
  folder with thousands of files keeps up. When a refresh rescans the folders, the list, the open
  file, and the divider now stay in place. A repository's All changes list scans the working tree
  with `git status` once instead of twice
  ([#102](https://github.com/yennster/differentialis/issues/102)).
- **Smoother scrolling and resizing in long diffs.** The side-by-side editors look up only the
  changes on screen as they scroll, instead of checking every change in the file, and dragging a
  diff's column divider no longer restyles each visible line
  ([#102](https://github.com/yennster/differentialis/issues/102)).
- **Drop files on any screen, not just Welcome.** Dragging files or folders onto the sidebar, a
  comparison, a repository, or a text editor now opens them like the command line does
  (one repository, two items to compare, three files to merge), with the dashed drop highlight
  around the window. Before, drops only worked on the Welcome screen
  ([#30](https://github.com/yennster/differentialis/issues/30)).
- **Files with thousands of scattered edits diff and merge correctly.** Past about 2,000 changed
  lines, a text diff showed nearly the whole file as modified, and a merge could turn changes that
  don't touch each other into one huge conflict. Unchanged lines between the edits are now matched
  ([#165](https://github.com/yennster/differentialis/issues/165)).
- **Repositories show their own changes after a `git difftool` launch.** When `git difftool` started
  the app, repositories opened later could show the history and changes of the one it ran in
  ([#172](https://github.com/yennster/differentialis/issues/172)).
- **Unsaved edits are no longer skipped.** **Close All** now asks about edits that several of the
  closing items show, or that only a closing changeset shows, and closing any item asks about edits
  made with **View As ▸ Text** to a file detected as an image or binary; before, they stayed out of
  sight. Refresh and Save also work while a diff option is still loading
  ([#173](https://github.com/yennster/differentialis/issues/173)).
- **⌘R in a folder comparison rescans the folders with a file open.** It reloaded only the open
  file, so with automatic refresh off, added and removed files didn't show up
  ([#174](https://github.com/yennster/differentialis/issues/174)).
- **Saving a merge over a script keeps it executable**, and saving over a symbolic link writes the
  file it points to instead of replacing the link
  ([#175](https://github.com/yennster/differentialis/issues/175)).
- **Saving a merge keeps the files' encoding.** When Base, Left, and Right share an encoding and
  byte-order mark, such as UTF-16 or UTF-8 with a mark, the merge is saved the same way instead of
  always as plain UTF-8. Files that differ are still merged into UTF-8, and Save asks first when the
  result has a character their encoding can't store
  ([#177](https://github.com/yennster/differentialis/issues/177)).
- **No more "Formatting differs" for files with the same line endings.** With Ignore Blank Lines or
  a text filter on, matching files could be reported as "A uses LF; B uses LF". Lines that start
  with a combining character, or have one right after a tab, are also split and highlighted
  correctly ([#176](https://github.com/yennster/differentialis/issues/176)).
- **Exported patches keep file permissions and links.** **Copy as Patch** and **Export ▸ Unified
  Diff…** wrote every new or deleted file as an ordinary one, so applying the patch lost a script's
  executable bit or turned a symbolic link into a text file. A permission change made along with
  edits is now included too ([#178](https://github.com/yennster/differentialis/issues/178)).
- **Repositories that won't open say why.** When git refuses to read a repository, for example one
  on an external drive that belongs to another user, the message now includes git's reason and its
  suggested fix instead of "is not a git repository". Repositories in a folder whose name ends in a
  space open too
  ([#185](https://github.com/yennster/differentialis/issues/185)).
- **Accented names and commit messages show correctly** when git is set to write its log in an
  encoding other than UTF-8
  ([#186](https://github.com/yennster/differentialis/issues/186)).
- **No more crash on conflicts in files with look-alike names**, such as two that differ only in how
  an accent is stored; the list shows one entry for the two. A branch or tag typed in Custom
  Comparison's commit field is shown whole in titles instead of cut to seven characters, and linked
  worktrees of repositories that use git's reftable format refresh when a branch changes
  ([#187](https://github.com/yennster/differentialis/issues/187)).
- **Menu commands and shortcuts work on a file opened in a folder comparison.** Save, Next Change,
  Copy Change, Find, and the others were disabled there; only Refresh worked.
- **Saving an edit updates a folder comparison's list with automatic refresh off.** The file kept
  its old status until ⌘R.
- **`open Differentialis.app --args …` opens a window.** Launched that way with paths, the app
  started without one.
- **Toolbar buttons stay clear of the sidebar.** A repository's Refresh and Compare… buttons sat
  across the sidebar's edge; they are at the right of the window again.
- **Comparison controls are no longer cut off in narrow panes.** Beside a file list, the header's
  first controls could slide out of view. They now shorten to symbols, then wrap onto another row
  ([#197](https://github.com/yennster/differentialis/issues/197)).
- **The merge toolbar fits smaller windows.** Its controls ran past the edge, hiding Save and
  pushing the sidebar out of view; they now take two rows there, without the Base,
  Left, and Right color key.

## [0.7.0] — 2026-12-18

### Added
- **File history.** Right-click a file in a commit, the working changes, or an open changeset and
  choose **Show File History** to list the commits that changed it, newest first, followed back
  through renames, including renames made on a branch that was merged. Select a revision to compare
  it with its previous version, or ⌘-click two to compare them with each other; right-click a
  revision to open it in its own tab or compare it with the working copy. Histories open in the
  sidebar under their project, page in 300 at a time, and refresh with `⌘R`
  ([#64](https://github.com/yennster/differentialis/issues/64)).
- **Changed-pixel count and tolerance in image Difference mode.** The info bar now says how much
  changed, such as "1,284 px differ (0.42%)" or "Pixel-identical", counted over the region both
  images cover when their sizes differ. A **Tolerance** slider (0–25%) ignores per-channel changes
  up to that much, so a JPEG re-encode's noise renders dark and isn't counted while real edits still
  glow ("Identical within tolerance" when nothing is left). The tolerance starts at 0 for every
  comparison ([#28](https://github.com/yennster/differentialis/issues/28)).
- **Copy changes between files and save them.** In a text diff where a side is a file on disk
  (including a repository's working copy), the first line of each change in the split layout has
  **→** / **←** arrows beside the column divider that copy it to B or to A; the row's context menu
  (split or unified) has **Copy Change to B / A**, and `⌥⌘→` / `⌥⌘←` copy the current change. Copies
  are undoable and stay unsaved, surviving a switch to another file, until **Save** (`⌘S`, or the
  toolbar button) writes them in the file's own encoding, byte-order mark, and line endings, keeping
  its permissions. Git snapshots (commits and the index), absent sides, links in folder comparisons
  and working copies, and files whose encoding is only a guess (such as Latin-1) stay read-only; a
  lock in the toolbar says why. Closing the comparison or changeset, the diff's Refresh, and Quit
  (which offers Save and Quit) ask before discarding unsaved edits, and Save asks before replacing a
  file that changed on disk ([#52](https://github.com/yennster/differentialis/issues/52)).
- **Change overview ruler.** A thin strip beside a text diff marks where every added, removed, and
  changed line is in the whole file, with a box showing the part on screen. Click it to jump there,
  or drag the box to scroll. In a 3-way merge's Review, the strip marks unresolved conflicts in the
  conflict color and the merge's other changes more faintly
  ([#59](https://github.com/yennster/differentialis/issues/59)).
- **Older history and other branches in the Repository view.** History no longer stops at 300
  commits: scrolling to the end loads the next 300 (or click **Load More Commits**), and the count
  reads "300+ commits" while older ones remain. A picker above the list shows the history of HEAD or
  any local branch, remote branch, or tag without checking it out. Refresh keeps the pages already
  loaded ([#24](https://github.com/yennster/differentialis/issues/24)).
- **Close buttons and Close All in the sidebar.** Open sidebar rows show a ✕ button on hover, and
  the Open section's context menu has **Close All**. An unsaved 3-way merge still asks before it
  closes, and so does a Paste Text comparison with text in it
  ([#27](https://github.com/yennster/differentialis/issues/27)).
- **Resolve conflicts in a 3-way merge from the Repository view.** An unresolved conflict in Changed
  Files now has an **Open in 3-Way Merge** button (and context-menu item) that merges git's Base,
  Ours, and Theirs stages (an add/add conflict merges with an empty Base). **Save** writes the
  working-copy file, asking first if the file changed after the merge opened; staging it is still up
  to you. Opening the same conflict again returns to its merge. Conflicts where one side deleted the
  file, and image or binary conflicts, aren't offered
  ([#99](https://github.com/yennster/differentialis/issues/99)).
- **All / Staged / Unstaged in Changed Files.** A switch above the list shows every working change,
  only the index (HEAD → Index), or only the working tree (Index → Working Copy). In All, each row
  is marked Staged, Unstaged, or Staged + Unstaged, and its tooltip names the two snapshots it
  compares ([#99](https://github.com/yennster/differentialis/issues/99)).
- **Richer file and commit rows.** A commit's files show their folder, a renamed file's `old → new`
  path, and added/deleted line counts. Right-click a file to open it in a new tab, copy its name or
  path, or reveal it in Finder; right-click a commit to copy its SHA or full message, compare it
  with HEAD or the working copy, or open it in its own tab
  ([#99](https://github.com/yennster/differentialis/issues/99)).
- **3-Way Merge line numbers.** The Result editor has a line-number gutter, and Review numbers every
  line by where it lands in the Result, conflict markers included, so the numbers match Go to Line
  (`⌘L`). Review hides them while the Result has hand edits, since they no longer match
  ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Changed characters in merge conflicts.** A conflict card highlights what differs between its
  Left and Right lines: only the changed characters of similar lines, and the whole line where the
  other side has no counterpart ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Undo and redo in merge Review.** Edit ▸ Undo (`⌘Z`) and Redo (`⇧⌘Z`) step back and forward
  through conflict and hunk choices and the line-ending choice. Undoing back to what was last saved
  clears the unsaved-changes prompt. Undoing a choice leaves hand edits in the Result alone; typing
  in the Result keeps its own undo. The history is cleared when the merge is reloaded or you switch
  to another item ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Resolve merge conflicts from the keyboard.** View ▸ Resolve Conflict takes Left (`⌃⌘1`), Right
  (`⌃⌘2`), Both (`⌃⌘3`), Both with Right first (`⌃⌘4`), or Base (`⌃⌘5`) for the conflict or change
  `⌘]` / `⌘[` moved to (or the first open conflict, before you've moved), so a whole merge can be
  stepped through and saved without the mouse. Turn on **Advance to Next Conflict After Choosing**
  in the same menu to move on automatically. Both with Right first, which puts Right's lines before
  Left's, is new, and is also on the conflict card (**Use Both, Right First**) and a resolved hunk's
  menu ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Resolve All.** In Review, the merge header's **Resolve All** menu takes Left, Right, either
  Both, or Base for every conflict still open, in one step that `⌘Z` undoes. Conflicts you already
  chose keep their choice; Left, Right, and Base also settle a line-ending conflict
  ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Resolve Simple Conflicts in 3-way merge.** When Left and Right change different words of the
  same lines, such as one renaming a variable and the other changing an argument, the conflict card
  offers **Auto-Merge**, which keeps both edits, and the header's **Resolve Simple Conflicts** does
  it for every such conflict at once. Nothing is merged until you ask, the word-level merge only
  applies when every line of the conflict merges without the edits touching, and an auto-merged hunk
  keeps its ↻ menu so you can take Left, Right, Both, or Base instead
  ([#57](https://github.com/yennster/differentialis/issues/57)).
- **Line-ending menu in the merge header.** It shows the output's line ending and final newline
  (`LF · final newline`) and changes them at any time, not only while they conflict: pick LF, CRLF,
  or CR, toggle the final newline, or use Base's, Left's, or Right's style (while Left and Right
  disagree, it offers just those three)
  ([#101](https://github.com/yennster/differentialis/issues/101)).
- **Since common ancestor (A…B).** Custom Comparison has a checkbox that compares from the point
  where the right side branched off, like a pull request or `git diff A...B`, so commits added to
  the base branch afterwards no longer show up. Saved comparisons remember it, and branches with no
  shared history say so plainly ([#98](https://github.com/yennster/differentialis/issues/98)).
- **Grouped reference picker.** Custom Comparison's reference menu groups Local Branches, Remote
  Branches, and Tags, and keeps a branch and a tag with the same name apart
  ([#98](https://github.com/yennster/differentialis/issues/98)).
- **Settings ▸ Updates.** Turn automatic update checks and automatic downloads on or off, check now,
  see when the app last checked, and clear a skipped version so the next check offers it again
  ([#93](https://github.com/yennster/differentialis/issues/93)).
- **Updating asks before ending a `--wait` comparison.** If a comparison opened by
  `differentialis --wait` (for example from `git difftool` or `git mergetool`) is still open when an
  update is about to relaunch the app, it asks first. **Not Now** leaves the update to install the
  next time you quit ([#93](https://github.com/yennster/differentialis/issues/93)).
- **Show Invisibles.** View ▸ Show Invisibles (`⇧⌘I`), or the ¶ button in a text diff's toolbar,
  draws spaces as `·`, tabs as `→`, and each line's ending as an `LF`, `CRLF`, or `CR` badge, with
  trailing whitespace marked in red. It works in split and unified diffs and in the Paste Text
  editors. A unified line whose only change is its ending shows both, such as `CRLF → LF`. The marks
  are only drawn: the row menu's Copy Left / Right and the editors copy the original text, while a
  mouse selection in a diff row copies what's shown, including spaces for an expanded tab
  ([#100](https://github.com/yennster/differentialis/issues/100)).
- **Both line numbers in Unified.** Unified diffs show A's (old) and B's (new) line numbers in two
  columns, so B's numbers stay visible on unchanged lines after an insertion or deletion. Line
  number gutters in both layouts widen to fit the file's largest number, so files of 10,000+ lines
  are no longer clipped ([#100](https://github.com/yennster/differentialis/issues/100)).
- **Copy Hunk as Patch.** Changed rows in either layout (and rows that match only under the
  line-matching options) get **Copy Hunk as Patch** in their menu, which copies that change's hunk
  ([#100](https://github.com/yennster/differentialis/issues/100)).
- **View File and Expand / Collapse All.** The "No differences" and "Text matches, formatting
  differs" summaries have a **View File** button that shows the lines (with Show Invisibles, each
  line's ending). A toolbar button and View ▸ Expand All Unchanged Lines / Collapse All Unchanged
  Lines unfold or fold every run of unchanged lines at once
  ([#100](https://github.com/yennster/differentialis/issues/100)).
- **Tab width.** Settings ▸ Code Font ▸ Tab width (2, 4, or 8 spaces, default 4) sets where tabs
  stop in text diffs, the merge Review and Result, and the Paste Text editors, so tab-indented code
  now lines up the same way in diffs and editors
  ([#100](https://github.com/yennster/differentialis/issues/100)).
- **View as Text, Image, or Binary.** A file comparison's header has a View As menu that overrides
  the detected mode: open a file misdetected as binary as a text diff or try it as an image, see a
  git file with an unknown extension as a binary summary instead of garbled text, or read an image's
  bytes as text or its size and SHA-256. The choice sticks to those two files for the rest of the
  session, the detected mode is marked in the menu, and forcing text (or an image view on a binary
  file) on a file over 8 MB asks first
  ([#26](https://github.com/yennster/differentialis/issues/26)).

### Changed
- **`⌘W` closes the selected comparison instead of the window.** **File ▸ Close Comparison** (`⌘W`)
  closes the selected comparison or changeset, like closing a tab, and selects the next one in the
  sidebar (or the one above it, or Welcome when nothing is left). **Close Window** is now `⇧⌘W`; on
  Welcome or a repository, `⌘W` still closes the window
  ([#27](https://github.com/yennster/differentialis/issues/27)).
- **Conflict markers name their sources.** A merge saved with unresolved conflicts writes
  `<<<<<<< Ours` / `>>>>>>> Theirs` for a git conflict, and the file or pasted-text names otherwise,
  instead of always `left` and `right`
  ([#101](https://github.com/yennster/differentialis/issues/101)).

### Fixed
- **Symbolic links compare their link paths, and submodules open.** In a folder comparison, a
  changed link to a folder used to open a nested folder comparison, links to files with the same
  contents said "Files are identical", and a broken link was left out of the list. Links now compare
  the path they point to, as the folder list's status already did, and show a link icon; a link to a
  file facing a regular file (as `git difftool --dir-diff` creates) still compares the file. In
  repositories, the working copy reads a link's path instead of its target, and a submodule update
  shows `Subproject commit <sha>` (with `-dirty` for uncommitted work inside it) instead of failing.
  File Properties shows a link's own details and what it points to
  ([#89](https://github.com/yennster/differentialis/issues/89)).
- **Custom Comparison with Working Copy · Unstaged** now shows Side A as "Index (staged)" and titles
  the comparison `Index ↔ Working Copy · Unstaged`, since that is what it compares. Swap is disabled
  while the right side is the working copy, and an empty commit field can no longer be compared or
  saved ([#98](https://github.com/yennster/differentialis/issues/98)).
- **Skip and Later in the update banner now stick.** Skip now records the version so scheduled
  checks stop offering it (Check for Updates… still finds it, and clears the skip), and a skip from
  an earlier version carries over. Later now ends the offer, so the next scheduled check
  brings it back instead of waiting for a relaunch
  ([#93](https://github.com/yennster/differentialis/issues/93)).
- **Unchanged lines at the top and bottom of a diff collapse fully.** A file with one change in the
  middle used to show its first and last three lines beside the collapsed gaps; now a long unchanged
  start or end of the file (more than seven lines) folds into a single gap, with three lines of
  context kept only next to the change
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Text that differs only in Unicode normalization is a difference.** `café` typed as one character
  (NFC) and as `e` plus a combining accent (NFD) used to compare as identical in text diffs and
  three-way merges, even though the bytes differ and `git diff` and Copy as Patch show a change.
  They are now a modified line with the accent highlighted, Paste Text's Copy Change writes the
  other side's exact bytes, and a merge keeps the edit
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Merge: an insertion inside a block the other side rewrote is a conflict.** When one side rewrote
  several adjacent lines and the other inserted a line between two of them, the merge used to splice
  the insertion into the rewritten block silently. It is now flagged as a conflict to resolve
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Find Previous works with the Find bar closed.** `⌘G` / `⇧⌘G` reopened Find and then ignored the
  direction, so `⇧⌘G` went forward to the next match. Both now reopen Find and step to the next or
  previous match from the current change (or the line Go to Line moved to), in text comparisons and
  merge Review ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Find's count at the 10,000-match limit.** Stepping to the end of a capped search used to show
  "10000 of 10,000+" for two different matches; the search now keeps exactly 10,000 and numbers them
  once each ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Paste Text: undo after switching to Diff and back.** Undo no longer tries to reverse edits made
  before you switched to Diff and back
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Paste Text: the current insertion point stays marked.** With Ignore Blank Lines, several
  insertion points can sit at the same spot; the current insertion marker is now always drawn on
  top, so another marker at the same spot can't hide it
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Text and image comparisons reload when only the repository changes.** The same file at the same
  ref in two repositories used to keep showing the first repository's comparison
  ([#95](https://github.com/yennster/differentialis/issues/95)).
- **Syntax highlighting handles more real-world code.** Swift raw strings (`#"""…"""#`), nested
  JavaScript/TypeScript template literals, YAML `|` and `>` block scalars (such as `run: |` scripts
  in workflow files), and shell comments right after `;`, `&`, `|`, `<`, or `>` (`echo foo;# don't`)
  no longer mis-color the rest of the file. Within a line, Swift string interpolation with quotes
  inside (`"\(a.joined(separator: ", "))"`), raw strings like `#"C:\"#`, YAML keys with escaped
  quotes, Markdown inline code with backticks inside, Markdown links with parentheses in their URL,
  and JSX text like `<div>/path/</div>` are colored correctly
  ([#96](https://github.com/yennster/differentialis/issues/96)).
- **Folder comparisons no longer call files Added or Removed when the other side's folder couldn't
  be read.** If a subfolder exists on both sides but one copy can't be opened (for example,
  permission denied), the files under it are now marked **Unknown** (`?`), with a note on the row
  that points to the scan issue, instead of looking like real differences. Filter by **Unknown** to
  see them all ([#82](https://github.com/yennster/differentialis/issues/82)).

## [0.6.0] — 2026-12-05

### Added
- **Copy or export a comparison as a unified patch.** In a text comparison, **Edit ▸ Copy as
  Patch** copies the whole diff, **Edit ▸ Copy Current Change as Patch** copies just the hunk you
  stepped to with `⌘]` / `⌘[`, and **File ▸ Export ▸ Unified Diff…** saves it as a `.patch`
  file. The patch is the standard `---` / `+++` / `@@` format with three lines of context and
  `\ No newline at end of file` markers. Files from a repository get git's `a/` and `b/` paths
  (including added, deleted, and renamed files), so `git apply` takes the patch as it is. The
  patch is always exact: whitespace, case, and blank-line differences the view is set to ignore
  are still in it, since a patch without them wouldn't apply. Files that aren't UTF-8 (Latin-1,
  UTF-16) can't be exported as a patch; the app says so instead of writing one that won't apply
  ([#65](https://github.com/yennster/differentialis/issues/65)).
- **Folder comparisons skip noise.** `.DS_Store`, `node_modules`, `.build`, and `DerivedData` are
  left out by default and never walked into (`.git` folders always are); edit the patterns in
  **Settings ▸ Folders** (`*` and `?` wildcards, a `/` to match a path, a trailing `/` for folders
  only). **Honor .gitignore** (on by default) also leaves out what git ignores in a folder that is
  in a repository, unless the other folder has that file and doesn't ignore it. A footer under the
  file list shows how many items were ignored
  ([#62](https://github.com/yennster/differentialis/issues/62)).
- **Sort folder comparisons** by path, name, status, size, or date modified, ascending or
  descending; sorting by size or date shows the value on each row
  ([#62](https://github.com/yennster/differentialis/issues/62)).

### Fixed
- Photos with an EXIF orientation (such as portrait iPhone photos) now show upright in every image
  mode: **Difference**, **Split**, and **One-Up** no longer show them turned 90° or squashed into a
  landscape frame, and the info bar and **File Properties** report the size they're shown at.
  **SVG** files open as a text diff instead of failing to decode, and if the Difference image
  can't be computed the view says so instead of spinning forever
  ([#85](https://github.com/yennster/differentialis/issues/85)).
- **Command Line Tool and window reopening.** Closing the main window during `git difftool` or
  `git mergetool` no longer leaves git waiting forever: `--wait` now follows the app instance that
  took the request. A comparison opened from the command line reopens the main window if it was
  closed or hidden, and clicking the Dock icon reopens it even while Settings is open. The
  `differentialis` command also ignores `CDPATH`, accepts `.`, `/`, and broken symlinks, and treats
  `/dev/null` as a missing side. Choose **Differentialis ▸ Update Command Line Tool…** to get the
  updated command
  ([#90](https://github.com/yennster/differentialis/issues/90)).
- Added or deleted text files no longer show a phantom line 1 on the absent side (or align a
  leading blank line as unchanged) or report a spurious final-newline difference; choosing a
  0-byte empty side in a 3-way merge now writes 0 bytes instead of a stray newline. An empty
  file that was added or deleted says so instead of showing a blank line or "No differences"
  ([#83](https://github.com/yennster/differentialis/issues/83)).
- Image **Difference** mode no longer hides subtle pixel changes as pure black, and handles
  semi-transparent images correctly: identical translucent pixels show black, and changes only in
  transparency stay visible on dark pixels. Images are compared at 16 bits per channel in their own
  color space, so Display P3 colors outside sRGB and small 16-bit differences no longer read as
  identical. Since even the smallest change now glows faintly, a re-saved JPEG shows its
  compression noise across the image
  ([#84](https://github.com/yennster/differentialis/issues/84)).
- Binary comparisons now report added/removed files as **Not present** instead of 0-byte files
  (and include **File Properties**); git binary blobs such as `.zip`, `.pdf`, `.woff2`, and
  `.dylib` classify as binary instead of opening as text, `.ts`, `.mts`, and `.key` files are told apart
  by their contents (TypeScript or video, PEM key or Keynote), and UTF-32 files with a BOM and
  UTF-16 files without one decode correctly
  ([#94](https://github.com/yennster/differentialis/issues/94)).
- **Settings** now scrolls on smaller displays, edits folder ignore patterns in a plain-code editor
  (preventing smart quotes and smart dashes from corrupting glob patterns), keeps **Auto**
  appearance when picking a theme for the inactive appearance, and handles uninstalled code fonts;
  saving a theme can no longer lose it partway through, and importing a theme never deletes or
  overwrites another theme file (one whose name is taken is numbered, like "Nord 2"). `.tmTheme`
  files with an empty global `scope` import cleanly, and themes with unusual color values no
  longer crash the app
  ([#92](https://github.com/yennster/differentialis/issues/92)).
- Switching repositories now resets the repository view cleanly instead of showing the previous
  repository's files or filters, empty commits keep their commit header visible, refreshing working
  changes keeps the selected file when its status changes, offline/unmounted open changesets stay
  persisted when opening or closing other changesets (even while the last session's changesets
  are still being reopened), while ones whose repository is present but whose branch or ref is
  gone are dropped instead of lingering unseen, and the window title follows what you're viewing.
  Differentialis now has a single main window instead of duplicate windows that mirrored each
  other (closing it keeps the app running; the window-tab "+" button is gone)
  ([#91](https://github.com/yennster/differentialis/issues/91)).
- The update banner now summarizes the new version's release notes instead of
  always saying "A new version is ready to install.", and its **Notes** button opens that
  version's release page instead of the list of all releases
  ([#93](https://github.com/yennster/differentialis/issues/93)).
- Folder comparisons through symlinked directories (such as `/tmp/...` on macOS) no longer scan as
  empty, and a file whose name has accented characters is matched with its counterpart even when
  the two sides store the name in different Unicode forms
  ([#88](https://github.com/yennster/differentialis/issues/88)).
- Saving a 3-way merge now warns and keeps a `git mergetool` session unresolved when a lone
  `<<<<<<<` or `>>>>>>>` conflict marker is left behind after manual editing, while still allowing
  standalone `=======` headings in Markdown/reStructuredText
  ([#87](https://github.com/yennster/differentialis/issues/87)).
- Git commit history no longer breaks when `log.showSignature = true` is set in `~/.gitconfig`
  ([#86](https://github.com/yennster/differentialis/issues/86)).
- In a repository window, the refresh, Reveal in Finder, Open in Terminal, and **Compare…**
  toolbar buttons now sit at the toolbar's trailing edge over the diff, instead of running across
  the sidebar with **Compare…** straddling the sidebar divider; a saved comparison's refresh
  button moves to the trailing edge too. The **Compare…** button's icon and
  title are also spaced and centered together
  ([#77](https://github.com/yennster/differentialis/issues/77)).
- Comparing two identical folders now says **Folders Are Identical** (with a **Show All Files**
  button) instead of a "No Results" search placeholder; the search placeholder appears only while a
  filter is active. If anything couldn't be read, the list says **No Differences Found** rather than
  claiming a match, and the toolbar's issues chip now opens a copyable list of every file and folder
  that couldn't be scanned, such as an unreadable subfolder
  ([#19](https://github.com/yennster/differentialis/issues/19)).
- Menu shortcuts now match the view you're in
  ([#97](https://github.com/yennster/differentialis/issues/97)):
  - **File ▸ Save** (`⌘S`) saves a 3-way merge, including one opened by `git mergetool`, instead
    of beeping.
  - In an image comparison, `⌘+`, `⌘−`, and `⌘0` zoom the images (the menu items read **Zoom In**,
    **Zoom Out**, and **Zoom to Fit**) instead of changing the code font size behind them. In the
    main window, `⌘=` now works as well as `⌘+`, for images and for the font size.
  - **Find**, **Find Next**, **Find Previous**, and the text-editor Find items are disabled on
    Welcome, image, folder, and binary views, where they did nothing. In a merge's Result,
    **Find and Replace** (`⌥⌘F`), **Use Selection for Find** (`⌘E`), and **Jump to Selection**
    (`⌘J`) work even when the editor doesn't have focus.
  - `⌘R` in a repository window refreshes the history and working files (like its toolbar button),
    not just the open file. Both now refresh in place: the commit and file lists stay on screen
    instead of flashing loading spinners, and the open file reloads where it is.
  - **Next / Previous Change** are disabled when there are no changes, and **Copy as Patch** and
    **Export ▸ Unified Diff…** when there's nothing to patch (byte-for-byte identical sides that
    aren't an added, deleted, or renamed file). The Keyboard
    Shortcuts sheet lists the merge, Find, image zoom, and `[` / `]` shortcuts it was missing.

## [0.5.0] — 2026-11-23

This release follows 0.3.1 (there was no public 0.4.0), so it includes everything below.

### Added
- **`git difftool` and `git mergetool` support.** The `differentialis` command-line tool takes
  `--wait`, which blocks until you finish in the app, and `--output <file>` for merges: **Save**
  writes the merged result straight to git's file and returns to git, which marks it resolved only
  when no conflict markers remain. The README has the `~/.gitconfig` snippet
  ([#22](https://github.com/yennster/differentialis/issues/22)). If the app menu offers
  **Update Command Line Tool…**, choose it to get the new options.
- **Syntax highlighting in text diffs.** Split and unified text comparisons now color code for
  Swift, JavaScript/TypeScript, Python, JSON, YAML, Markdown, shell scripts, and C/C++/Objective-C,
  picked by file extension. Change tints and character-level highlights still sit on top, so
  edits stay easy to spot. Each built-in theme has its own code colors; imported `.tmTheme`
  schemes bring theirs, and JSON themes accept an optional `syntax` object. Turn it off under
  **Settings › Code Font › Syntax highlighting**
  ([#51](https://github.com/yennster/differentialis/issues/51)).
- **Ignore case and ignore blank lines** in text comparisons. The matching menu (next to the
  layout switch) now has **Ignore Case** and **Ignore Blank Lines** alongside the whitespace
  options, for file and pasted-text comparisons alike. Ignored differences stay visible, dimmed:
  lines that match only because case or whitespace is ignored show both spellings, and a blank line
  on one side gets a dimmed row instead of counting as an insertion or deletion. Ignored blank lines
  never affect how the rest of the text lines up. The existing whitespace options now dim lines
  they match the same way ([#54](https://github.com/yennster/differentialis/issues/54)).
- **Find and Go to Line in diffs and merges** ([#53](https://github.com/yennster/differentialis/issues/53)).
  **Find** (`⌘F`) opens a find bar in the text diff (split and unified) and in merge Review. It
  searches both sides, shows a match count, and highlights matches above the change tints; `⌘G` /
  `⇧⌘G` (or Return / ⇧Return) step through them, opening collapsed unchanged lines as needed.
  Options: **Match Case** and **Changed Lines Only**. The query is shared with the system find
  pasteboard, so text searched for in another app is ready in the bar. **Go to Line** (`⌘L`) jumps to
  a line on the A or B side; in a merge it opens that line of the Result. In merge Result and the
  pasted-text editors, `⌘F`, `⌘G`, and `⌘E` use the editor's standard find bar.
- **Conflict navigation in 3-way merges.** **Next Change** / **Previous Change** (`⌘]` / `⌘[`) now
  work in merge Review: they step through unresolved conflicts, wrapping at either end, and through
  every changed region once all conflicts are resolved. The header's conflict count is now a button
  that jumps to the first unresolved conflict
  ([#23](https://github.com/yennster/differentialis/issues/23)).

### Fixed
- **Command Line Tool** menu fixes ([#21](https://github.com/yennster/differentialis/issues/21)):
  uninstalling now confirms "Command Line Tool Removed" instead of "Installed"; if your installed copy is
  out of date, the app menu now offers **Update Command Line Tool…**; and a
  `/usr/local/bin/differentialis` that isn't Differentialis's is never offered for removal, and
  installing over it asks first.
- **No more duplicate `origin` ref in Custom Comparison.** The reference menu no longer lists a
  remote's HEAD pointer as an extra entry named after the remote (for example `origin`, a duplicate
  of `origin/main`). Branches whose name ends in `/HEAD`, such as `feature/HEAD`, are no longer
  hidden from it ([#20](https://github.com/yennster/differentialis/issues/20)).
- Git snapshots (commits, the index, and conflict stages) now read the way `git checkout` writes
  them, applying `.gitattributes` conversions and smudge filters
  ([#15](https://github.com/yennster/differentialis/issues/15)). With `core.autocrlf` or
  `eol=crlf`, comparing HEAD to the working copy no longer reports a line-ending difference on
  every changed file, and Git LFS files compare as the real file instead of the pointer text. If a
  filter can't run (for example `git-lfs` isn't installed or you're offline) or takes longer than
  30 seconds, the stored blob is shown as before, and LFS files over 256 MB are compared as their
  pointer rather than downloaded. Homebrew and MacPorts locations are searched for filter
  programs such as `git-lfs`, so LFS repositories also work when the app is opened from Finder.
- A **Custom Comparison** or **saved comparison** can now be refreshed: the new **Refresh** toolbar
  button, or **View ▸ Refresh** (`⌘R`), re-reads its file list, so a comparison against the
  **Working Copy** picks up files you edit, stage, create, or revert after opening it, and reloads
  the open file's diff. The selected file stays selected when it is still listed, even if its
  status changed (an untracked file you stage, for example)
  ([#16](https://github.com/yennster/differentialis/issues/16)).
- Image **Difference** no longer misaligns images of different sizes: both are pinned to the
  top-left and compared pixel for pixel, so a screenshot padded or cropped at
  the bottom or right only differs in that strip, which is hatched instead of diffed. Images are
  compared at their full pixel size regardless of DPI, so a 144-dpi and a 72-dpi export of the same
  pixels no longer compare at different scales. The info bar shows **Sizes differ** when A and B
  have different pixel dimensions ([#18](https://github.com/yennster/differentialis/issues/18)).
- Image **Split** and **One-Up** now line up images of different sizes the same way Difference
  does: both sit on one canvas, pinned to the top-left at the same scale, so dragging the divider
  or blinking between A and B no longer shifts pixels that are the same on both sides. The area
  only one image covers is hatched ([#50](https://github.com/yennster/differentialis/issues/50)).
- Text files with no recognised extension (`Makefile`, `.env`, `notes`, …) no longer open as
  **binary** when they contain non-ASCII text
  ([#14](https://github.com/yennster/differentialis/issues/14)). A multi-byte character that
  straddles the 4 KB sniff no longer breaks detection, UTF-16 files with a BOM are recognised
  as text, and other NUL-free 8-bit text (such as Latin-1) diffs as text instead of showing the
  size/SHA card.
- Choosing **Base** for a merge hunk (**Use Base** on a conflict, or **Base** from a resolved hunk's
  ↻ menu) no longer turns the hunk into plain unchanged context. It now shows **Took Base** and keeps
  its source menu, so you can switch back to Left, Right, or Both without refreshing
  ([#13](https://github.com/yennster/differentialis/issues/13)).
- Picking **Both** from the ↻ menu of a hunk where both sides made the same edit no longer
  duplicates its lines, and the hunk label now reads **Took Both** instead of "Both (same)".
- A **3-way merge** now keeps your conflict choices, line-ending choice, Result edits, and
  Review/Result tab when you switch to another sidebar item and back
  ([#11](https://github.com/yennster/differentialis/issues/11)). **Refresh** (`⌘R`) and **Close**
  now ask to save first when the merge has unsaved work, and quitting with an unsaved merge asks
  for confirmation.
- The merge **Result** editor no longer changes what you type: straight quotes stay straight,
  `--` stays two hyphens, and autocorrect and text replacement are off, whatever the system text
  settings say. **Save Merged…** now writes every line with the merge's line ending, so a line
  typed or pasted into a CRLF merge is saved as CRLF instead of a bare LF
  ([#12](https://github.com/yennster/differentialis/issues/12)).
- A commit hash pasted into **Custom Comparison** can no longer be read by git as an option: a
  value starting with `-` (such as `--output=<file>`) is rejected in the popover, dropped from
  saved and restored comparisons, and always passed to git after `--end-of-options`. A side must
  now name a commit: an unknown hash (or a tree-only object) reports "Unknown commit or reference"
  instead of a raw git error, and a branch that shares its name with a tracked file compares
  instead of failing as "ambiguous"
  ([#17](https://github.com/yennster/differentialis/issues/17)).

## [0.3.1] — 2026-10-10

### Fixed
- The **Check for Updates…** menu item's enabled state is now updated on the main actor, removing
  a Swift concurrency warning that would become an error under stricter checking.

## [0.3.0] — 2026-10-10

### Added
- **Paste Text comparisons** — compare snippets without saving them to files first
  ([#5](https://github.com/yennster/differentialis/issues/5)). **File ▸ New Pasted Text Comparison**
  (`⌘T`) or the new **Paste Text** card on the welcome screen opens two side-by-side editors; paste
  or type into each and the diff updates live as you edit — changed lines are tinted with change
  bars, changed characters are highlighted, line numbers run down each side, and the two panes
  scroll together so matching lines stay level.
- **Copy a change across** in a pasted-text comparison: click into a change (or step to it with
  `⌘]` / `⌘[`), then **Copy to B** (`⌥⌘→`) or **Copy to A** (`⌥⌘←`) to make that side match. The next
  change is selected after each copy, and every edit — including copies, Paste, Clear, and **Swap A
  / B** (`⇧⌘S`) — is undoable.
- A pasted-text comparison can flip to the familiar **Diff** view (split or unified, collapsed
  unchanged regions) from the Edit / Diff switch in its toolbar.

## [0.2.2] — 2026-09-02

### Added
- Custom themes can be **converted between Light and Dark** — visible Edit / Convert / Remove
  buttons appear beside the row when a custom theme is selected (also in the card's context
  menu). Converting re-derives the canvas for the target appearance and rescales accents for
  contrast, rather than just moving the theme.
- **Picking a theme for the other appearance switches to that appearance**, so the choice is
  immediately visible.
- File status badges (M, A, D, ?) show a **tooltip naming the status** — "?" is git's
  untracked marker.

### Fixed
- The file lists in repository, changeset, and folder views now **take on the theme's canvas
  color** instead of keeping the system list background (invisible with the default dark theme,
  obvious with custom ones).

## [0.2.1] — 2026-09-02

### Changed
- An **added or deleted image now uses the full canvas**: the existing side fills the view with
  a status chip ("Added — this file doesn't exist on side A"), instead of half the view going to
  a placeholder pane.
- The **Two-Up image divider is draggable** (in both orientations) to resize the panes;
  double-click it to recenter.
- The **split text diff's column divider is draggable** too — the A/B headings follow the
  split, the width is remembered across comparisons, and double-click recenters.

### Fixed
- Selecting a file in a custom comparison, saved comparison, or folder comparison no longer
  resets the file-list pane width (the same stable-pane fix 0.2.0 applied to the repository
  view now covers every split view).

## [0.2.0] — 2026-09-02

### Added
- **Settings window** (⌘,) in the application menu, covering appearance, color themes, and the
  code font size.
- **Light and Dark appearance with an Auto mode** that follows the system setting (the default).
  The whole UI — canvas, hairlines, keycaps, welcome screen — now adapts to either appearance.
- **Color themes**, chosen per appearance: Differentialis, Mariana, Monokai, One Dark, and
  Solarized for dark; Differentialis, Solarized, and GitHub for light.
- **Adjustable code font size** for text comparisons and merges — ⌘+ / ⌘− / ⌘0 in the View menu,
  or from Settings.
- The sidebar now lists **saved comparisons and open changesets under their project**; entries
  whose repository is no longer in Projects keep their own section.
- **Open changesets persist across launches** — custom comparisons you had open are re-resolved
  against their repository on the next start (skipped quietly if the repo is unavailable).
- **Choose the code font family** in Settings — any installed fixed-pitch font, alongside the
  size controls.
- **Theme import and export.** Themes are simple JSON files (export the current theme from
  Settings to get an editable template); imported themes live in Application Support and can be
  removed from their card's context menu.
- **`.tmTheme` import** — bring in any TextMate-format color scheme (e.g. from
  colorsublime.github.io). The importer uses the theme's own `markup.inserted/deleted/changed`
  diff colors when defined and otherwise hue-matches its accent colors onto
  added/removed/modified/conflict slots.
- **A custom theme editor** in Settings — build a theme with color pickers over a live diff
  preview, then save to apply; right-click any theme card to start a new theme from it or edit
  a custom one.
- **Pinch-to-zoom on text comparisons and merges** resizes the code font with the trackpad,
  matching the existing image zoom gesture.
- **Adjustable background gradient** in Settings — separate Light and Dark sliders (with live
  swatches) control how much the canvas shades from top to bottom, from flat up to double the
  theme's own shading.

### Fixed
- The A and B column headings above a split comparison now align with the two columns: A owns the
  left half and B starts at the midpoint, with the view controls tucked into B's half (dropping to
  a second row in narrow windows).
- The repository toolbar separates the repo utilities (refresh, Finder, Terminal) from the Custom
  Comparison action instead of merging all four into one glass group.
- Light appearance readability: recessed backgrounds (diff scroller, segmented controls, commit
  fields, image checkerboard) no longer gray out the whole surface on a light canvas.
- The History and Files pane headers in the repository view share one fixed height, so
  "300 commits" and "Files" sit on the same line across panes.
- Selecting a file or commit no longer resets the repository view's pane widths — the detail
  pane keeps a stable identity, so the split dividers stay where you dragged them.

## [0.1.9] — 2026-07-22

### Fixed
- Opening a Custom Comparison no longer risks leaving the app unresponsive when the popover and
  repository view are dismissed in the same update.

## [0.1.8] — 2026-07-22

### Added
- **Whitespace-aware text comparison.** Choose exact matching, ignore leading/trailing whitespace,
  or ignore all whitespace; the preference carries across comparisons. Files that differ only by
  line endings or their final newline now show that distinction instead of appearing identical.
- **Fast file filtering** for folder comparisons, repository working changes, and commit
  changesets, including name, extension, and status filters with live result counts.
- **Editable merge results.** The Result view is now the exact text that will be saved, supports
  direct edits, clearly marks manual changes, and can be reset from the hunk selections.
- Image comparison now includes explicit **zoom in, zoom out, and Fit** controls, shared pan/zoom
  in Split mode, and a keyboard- and VoiceOver-adjustable split divider.

### Fixed
- The Custom Comparison popover stays open when switching to another app, while still dismissing
  after an in-app outside click. Pasted commit hashes are remembered per repository across popover
  openings and app launches.
- **Git staged and unstaged comparisons now use the correct snapshots.** Staged changes compare a
  reference with the index, unstaged changes compare the index with the working tree, and All
  Changes keeps a coherent layer-aware row even when staged and working edits cancel each other.
  Conflict stages, repositories without a first commit, and SHA-256 repositories are handled too.
- Three-way merge no longer reports conflicts for adjacent independent edits, and text diff no
  longer pairs unrelated neighboring lines as an in-place modification. Single-newline files,
  one-sided formatting edits, and mixed line endings round-trip correctly; incompatible line-ending
  choices are now resolved explicitly.
- Image Split mode now reveals A and B with one shared viewport, while Swap consistently swaps the
  actual sides in every mode. Difference images are rendered only when that mode is selected.
- Folder scans include package contents, report unreadable files and enumeration failures instead
  of calling them identical, and retain stable selection while filtering.
- Opening too many or mismatched inputs now reports a precise error, and a slow repository open can
  no longer replace a newer request. Repository history and diff failures remain visible instead of
  turning into misleading empty states.
- Binary checksums stream from disk and file metadata no longer loads an entire large file merely
  to inspect it.

### Improved
- Comparison controls, status badges, segmented selections, and the image divider have stronger
  contrast and more complete accessibility labels and selected-state traits.
- Comparison headers give both source paths room to breathe and move controls to a second row when
  needed, instead of truncating paths beside unused space or crowding narrow windows.

## [0.1.7] — 2026-07-10

### Fixed
- **No more hangs or crashes on large or unusual files.** The Myers diff engine now trims common
  prefixes/suffixes and caps its search (degrading to a block replacement past the cap) instead of
  allocating unbounded memory on large, dissimilar files — comparing big generated files (lockfiles,
  logs) no longer spins forever and OOM-kills the app. The same guard, plus a long-line cutoff,
  applies to intra-line character highlighting.
- **Fixed a crash when opening comparisons of extensionless or unknown-type files.** Content-type
  detection no longer runs a synchronous `git` subprocess (or reads whole files) from inside a
  SwiftUI view body — it decides from the extension and, only for on-disk files, a small bounded
  byte sniff.
- **Three-way merge no longer loses your work.** Saving a merge with unresolved conflicts used to
  silently write the left side and drop the right; it now warns and writes standard
  `<<<<<<< / ======= / >>>>>>>` conflict markers. Merge output preserves the original file's line
  endings (CRLF/CR) and trailing newline, and **save failures now surface an error** instead of
  being swallowed.
- **Git integration is far more robust.** Filenames with non-ASCII characters, spaces, or renames
  are parsed correctly (all `git` output is now read as NUL-delimited `-z` records); selecting a
  **merge commit** shows its changes (diffed against the first parent) instead of an empty list;
  invalid UTF-8 in git output no longer blanks the whole history; large diffs can't deadlock the
  git subprocess; and the Custom Comparison "Unstaged"/"All Changes" scopes now mean what they say
  (All Changes includes untracked files).
- **UTF-16 and BOM-prefixed text files** are detected and decoded instead of rendering as mojibake.
- **Binary files** are recognized and shown with a size/checksum comparison instead of being
  line-diffed into garbage.
- **Fast file switching no longer shows stale results.** Text, image, folder, and merge views
  discard a slow load once you've moved on, reset cleanly between comparisons, and no longer flash
  the previous file's content.
- **Saved comparisons and recent projects survive corruption and offline drives.** One malformed
  entry no longer wipes the whole list, a corrupt store is quarantined rather than overwritten, and
  repositories on unmounted volumes are kept instead of being silently forgotten at launch.
- **Pinch-to-zoom on images no longer accelerates uncontrollably**, and the drag-and-drop handler on
  the welcome screen no longer races on concurrent file loads or scramble A/B by path.
- Folder comparison now includes **dotfiles and symlinks**, compares files by streaming (constant
  memory, early exit) instead of loading each whole file, and prunes `.git`.

### Added
- **Refresh (⌘R)** re-runs the current diff, folder scan, or merge, and reloads a repository's
  history, working changes, and refs — so on-disk changes show without reopening.
- **Copy Left / Right / Both** from a diff row's right-click menu.
- Next/Previous change now jumps **hunk-to-hunk** rather than line-by-line.
- **In-app updates** — Differentialis now downloads, verifies, installs, and relaunches updates
  itself instead of opening the DMG download page in a browser. The update banner's button
  ("Update") and **Check for Updates…** both install in place; updates are verified with an
  EdDSA-signed appcast attached to the latest GitHub release.
- **`differentialis` command-line launcher.** A thin shell script is bundled inside the app at
  `Contents/Resources/differentialis`; install it from **Differentialis ▸ Install Command Line
  Tool…** (one password prompt, then it's on your `$PATH`). Run `differentialis <repo>`,
  `differentialis <a> <b>`, or `differentialis <base> <mine> <theirs>` to open a diff from any
  directory. It talks to Differentialis by bundle id and works whether the app is already running
  or not — the app now handles the `open` Apple Event (not just launch arguments) and registers as
  a Viewer for folders and files so LaunchServices routes the paths instead of bouncing them. A
  single non-repository path now shows an in-app error instead of doing nothing.

### Changed
- Added **Sparkle** as the app's only third-party dependency, used solely for the self-updater.
  The diff, merge, and git engines remain dependency-free. Releases now carry a monotonic
  `CFBundleVersion` and an `appcast.xml` so installed apps can find and verify new versions.
- **Text layout (Split / Unified) and image comparison mode now persist across files and
  launches.** Switching to Unified for one file diff used to reset to Split when you opened
  another file. The layout choice is now a global default stored in UserDefaults — your last
  choice carries over to the next comparison and survives app relaunch. The same applies to
  image diff modes (⌘1–⌘4).

### Improved
- **Collapsible sidebar panels now show their title when collapsed.** The commit-history,
  changed-files, and changeset-file-list panels display a vertical title (e.g. "HISTORY", "FILES")
  in the collapsed rail so you can tell at a glance what each rail expands to. The expanded
  headers now show the same title horizontally.

## [0.1.6] — 2026-06-24

### Added
- **Right-click a changed file to copy its name or path.** The context menu in the repository /
  changeset file list and the folder-comparison list offers **Copy Name**, **Copy Path**
  (repo-relative), and **Copy Full Path**.

### Fixed
- **Image comparisons no longer get stuck loading for added or deleted files.** When one side of an
  image comparison doesn't exist (a newly added or a deleted file), the view spun on a loading
  indicator forever because it waited for both sides to decode. It now renders whichever side is
  present and shows a clear placeholder explaining the other side is absent.

## [0.1.5] — 2026-06-23

### Fixed
- **Fixed a crash when viewing a diff or running a custom comparison** (e.g. a commit hash against
  a branch). Building a file comparison resolved the repository root by shelling out to git from
  inside a SwiftUI view body; on the main thread that re-entered the render loop and aborted. The
  repository root is now resolved once, off the main thread, so diffs render without crashing.
- **The Commits ⇄ Files toggle is fully clickable again.** Only the small icon was hit-testable, so
  switching modes often did nothing; the whole control (and the panel collapse buttons) now respond.

## [0.1.4] — 2026-06-23

### Fixed
- **Repository view no longer crashes or freezes.** Git commands — and large text diffs and image
  decoding — now run off the main thread instead of blocking it. Previously, opening a repository or
  loading a big diff could hang the UI or crash with a segmentation fault.
- **Sidebar no longer clips its contents.** The project sidebar is now a fixed-width column that the
  repository view's panes can't squeeze, so the logo and labels never get cut off the window's left edge.
- **Repository layout fixes** — the changed-files panel collapses again to give the diff more room, and
  the working-copy / "no working changes" states fill their panes instead of floating to the center.

## [0.1.3] — 2026-06-23

### Added
- **File Properties** comparison viewer — a popover (the ⓘ button in a text or image
  comparison) comparing A/B file metadata: size, type, dates, permissions, and for images the
  dimensions, format, and color space, with differing values highlighted.
- **Collapsible panels** in the repository view — hide the commit / files list or the
  changed-files list (matching collapse controls in each panel header) to give the diff more room.
- **Changelog** link in the Help menu.
- One-Up image mode: a clear **A | B** selector plus keyboard control — Space toggles, ← / →
  pick a side, ⇧⌘S swaps.

### Changed
- Bundle identifier migrated to `app.differentialis.*` to match the differentialis.app domain.

### Fixed
- The update banner summarizes the first real line of the release notes instead of showing a
  raw `## What's new` heading.

## [0.1.2] — 2026-06-23

### Added
- **Projects sidebar** — opened repositories persist in the sidebar, one click away.
- **Commits ⇄ Files** — flip the repository view between commit history and a grouped,
  filterable list of working-copy changes (HEAD vs working tree).
- **Paste a commit hash** in the Custom Comparison popover, or pick from history.
- **Keyboard shortcuts + Help menu** — full menu-bar commands and a Keyboard Shortcuts cheat
  sheet (`⌘/`); bare `[` / `]` also navigate changes.
- **Automatic updates** — checks GitHub Releases on launch and offers the notarized download,
  plus a **Check for Updates…** app-menu command.

### Fixed
- Window could be resized below its content minimum, squishing the layout.
- Sidebar collapsing into a translucent overlay in split-based detail views.

## [0.1.1] — 2026-06-22

### Changed
- Builds are now signed with **Developer ID** and **notarized by Apple**, so they install
  without Gatekeeper warnings.

## [0.1.0] — 2026-06-22

### Added
- Initial release: **text, image, and folder comparison**, **3-way merge**, a **git
  repository browser**, and the **Custom Comparison** popover with saved comparisons.
- Native SwiftUI + Liquid Glass, **zero third-party dependencies**.
- GitHub Actions release workflow that builds and attaches a drag-to-Applications `.dmg`.

[Unreleased]: https://github.com/yennster/differentialis/compare/v0.12.0...HEAD
[0.12.0]: https://github.com/yennster/differentialis/releases/tag/v0.12.0
[0.11.3]: https://github.com/yennster/differentialis/releases/tag/v0.11.3
[0.11.2]: https://github.com/yennster/differentialis/releases/tag/v0.11.2
[0.11.1]: https://github.com/yennster/differentialis/releases/tag/v0.11.1
[0.11.0]: https://github.com/yennster/differentialis/releases/tag/v0.11.0
[0.10.0]: https://github.com/yennster/differentialis/releases/tag/v0.10.0
[0.9.2]: https://github.com/yennster/differentialis/releases/tag/v0.9.2
[0.9.1]: https://github.com/yennster/differentialis/releases/tag/v0.9.1
[0.9.0]: https://github.com/yennster/differentialis/releases/tag/v0.9.0
[0.8.0]: https://github.com/yennster/differentialis/releases/tag/v0.8.0
[0.7.0]: https://github.com/yennster/differentialis/releases/tag/v0.7.0
[0.6.0]: https://github.com/yennster/differentialis/releases/tag/v0.6.0
[0.5.0]: https://github.com/yennster/differentialis/releases/tag/v0.5.0
[0.3.1]: https://github.com/yennster/differentialis/releases/tag/v0.3.1
[0.3.0]: https://github.com/yennster/differentialis/releases/tag/v0.3.0
[0.2.2]: https://github.com/yennster/differentialis/releases/tag/v0.2.2
[0.2.1]: https://github.com/yennster/differentialis/releases/tag/v0.2.1
[0.2.0]: https://github.com/yennster/differentialis/releases/tag/v0.2.0
[0.1.9]: https://github.com/yennster/differentialis/releases/tag/v0.1.9
[0.1.8]: https://github.com/yennster/differentialis/releases/tag/v0.1.8
[0.1.7]: https://github.com/yennster/differentialis/releases/tag/v0.1.7
[0.1.6]: https://github.com/yennster/differentialis/releases/tag/v0.1.6
[0.1.5]: https://github.com/yennster/differentialis/releases/tag/v0.1.5
[0.1.4]: https://github.com/yennster/differentialis/releases/tag/v0.1.4
[0.1.3]: https://github.com/yennster/differentialis/releases/tag/v0.1.3
[0.1.2]: https://github.com/yennster/differentialis/releases/tag/v0.1.2
[0.1.1]: https://github.com/yennster/differentialis/releases/tag/v0.1.1
[0.1.0]: https://github.com/yennster/differentialis/releases/tag/v0.1.0
