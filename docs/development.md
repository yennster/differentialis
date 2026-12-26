# Development

[← README](../README.md) · [AGENTS.md](../AGENTS.md) has the detailed architecture guide.

## Requirements

- **macOS 26 (Tahoe)** or later, for the Liquid Glass APIs
- **Xcode 26** / Swift 6
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Build and run

The Xcode project is generated from `project.yml` and isn't committed.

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

## Architecture

```
Differentialis/
├── App/         App lifecycle, routing, menu commands, command-line tool installer
├── Diff/        Myers diff (generic), line diff, char highlights, diff3 merge — pure Swift, unit-tested
├── Syntax/      syntax highlighting tokenizer and language grammars — pure Swift
├── Git/         system-`git` wrapper (Process): log, diff, blobs, refs, changesets
├── Models/      Comparison + ComparisonSource (file / git blob / working copy), saved-comparison store
├── Features/    Text (with paste and merge) · Image · Folder · Repo · Settings · Welcome views
├── DesignSystem/ Liquid Glass components, theme, the app mark
└── Resources/   assets and the bundled command-line launcher
```

The diff and merge engines have **no dependencies**: `MyersDiff` powers both
line- and word-level diffs, and a diff3 algorithm drives the 3-way merge. Git runs through the
system `git` binary.

## Tests

```bash
xcodebuild -project Differentialis.xcodeproj -scheme Differentialis test
```

The suites cover the diff, merge, and syntax engines, patches, file editing, images, folders, themes,
the `--wait` handshake, and git comparisons against real temporary repositories.

[CI](../.github/workflows/ci.yml) runs the same suite on a macOS 26 runner for pushes to `main` and pull
requests that change the app, runs the part that needs no Mac on Linux (`scripts/test-linux.sh`), and checks
the README, docs, and website: every local link and image resolves, and the site's structured data, FAQ,
and sitemap are valid (`python3 scripts/check-site.py` runs that check locally).

## Releases

Merging a change of `MARKETING_VERSION` in `project.yml` publishes a release: once
[CI](../.github/workflows/ci.yml) passes on `main`, it creates the GitHub release from that version's
changelog section and runs the [Release DMG workflow](../.github/workflows/release.yml), which builds
the app, signs and notarizes the `.dmg`, attaches it to the release, and publishes the update feed that
installed copies check.
