# Command line

[← README](../README.md)

Features listed under [Unreleased](../CHANGELOG.md#unreleased) in the changelog aren't in the download yet.

## Install the launcher

A thin `differentialis` shell script is bundled inside the app and opens a diff from any
directory. Install it from the app menu: **Differentialis ▸ Install Command Line Tool…** — one
password prompt, then it's on your `$PATH`. (The menu item toggles to **Uninstall…**
once installed, and shows **Update Command Line Tool…** when a newer app ships a newer launcher.)

## Usage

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

## git difftool and git mergetool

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
  file, in the encoding the files share or as UTF-8 when they differ. Once no conflict markers are left,
  saving also closes the merge and git marks the file resolved; a save that still has markers
  keeps the merge open. **Cancel Merge** (or closing without a resolved save) leaves the file unresolved.
- git waits until you finish, even if you close the window; reopen it from the Dock to carry on.
- If the app menu offers **Update Command Line Tool…**, choose it to get `--wait` and `--output`.

## Without the launcher

`open` can launch the app straight into a comparison:

```bash
open Differentialis.app --args fileA.txt fileB.txt      # text or image diff
open Differentialis.app --args folderA folderB          # folder diff
open Differentialis.app --args base.txt mine.txt theirs.txt   # 3-way merge
open Differentialis.app --args /path/to/git/repo        # repository browser
```
