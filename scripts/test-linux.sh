#!/usr/bin/env bash
#
# Runs the tests that don't need a Mac (diff, merge, git, syntax, and models) with a plain Swift 6.2
# toolchain, so CI has an answer even when no Mac runner is free. The full suite still needs Xcode.
#
#   scripts/test-linux.sh [swift test arguments, e.g. --filter GitComparisonTests]
#
# A new test file runs here unless it is in mac_only. If it doesn't compile on Linux, add the app
# files it needs to `sources`, wrap the tests that need a Mac in `#if canImport(AppKit)`, or list
# the whole file in mac_only.

set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
package="$root/build/linux-tests"

# Files and folders of the app that build without AppKit, SwiftUI, or Sparkle.
sources=(
    Diff
    Git
    Markdown
    Syntax
    App/CommandLineToolStatus.swift
    App/Concurrency.swift
    App/SidebarOrder.swift
    Features/Folder/FolderEntry.swift
    Features/Folder/FolderList.swift
    Features/Folder/FolderListing.swift
    Features/Folder/FolderScanOptions.swift
    Features/Folder/FolderTree.swift
    Features/Image/ImageGeometry.swift
    Features/Image/ImageZoom.swift
    Features/Image/PixelColor.swift
    Features/Image/PixelDifference.swift
    Features/Text/PastedTextAnalysis.swift
    Models/AvailableUpdate.swift
    Models/BinaryFormat.swift
    Models/BinarySummary.swift
    Models/Comparison.swift
    Models/ComparisonModeOverrides.swift
    Models/ComparisonPatch.swift
    Models/ComparisonSource.swift
    Models/ComparisonStore.swift
    Models/ChangedFileOrder.swift
    Models/DiffStats.swift
    Models/FileFingerprint.swift
    Models/FileModeChange.swift
    Models/OpenChangesetStore.swift
    Models/PastedTextDocument.swift
    Models/PropertyListText.swift
    Models/RecentProjectsStore.swift
    Models/ReviewMarks.swift
    Models/SavedComparison.swift
    Models/SkippedUpdate.swift
    Models/SyntaxMerge.swift
    Models/TextFileEncoding.swift
)

# Test files that need a Mac as a whole.
mac_only=(
    ColorblindThemeTests
    CommandLineWaitTests
    DiffEditorDrawingTests
    EditorColorsTests
    FileDropTests
    FileEditTests
    FileWatcherTests
    FilesScopeTests
    FolderAndFilterTests
    HorizontalScrollTests
    ImageAlignmentTests
    ImageDiffTests
    ImageOrientationTests
    MarkdownDrawingTests
    MenuCommandTests
    MergeSessionTests
    PathBarControlsTests
    PixelSamplerTests
    RowTableTests
    ShownImageTests
    ThemeImportTests
)

for name in "${mac_only[@]}"; do
    if [ ! -f "$root/Tests/$name.swift" ]; then
        echo "mac_only lists Tests/$name.swift, which doesn't exist." >&2
        exit 1
    fi
done

# Links are rebuilt every time so renamed and deleted files don't linger; .build stays for speed.
rm -rf "${package:?}/Sources" "${package:?}/Tests"
mkdir -p "$package/Sources/Differentialis" "$package/Tests/DifferentialisTests"
cp "$root/tools/linux-tests/Package.swift" "$package/Package.swift"
ln -s "$root/tools/linux-tests/StandIns.swift" "$package/Sources/Differentialis/"
for source in "${sources[@]}"; do
    [ -e "$root/Differentialis/$source" ] || { echo "Missing Differentialis/$source." >&2; exit 1; }
    ln -s "$root/Differentialis/$source" "$package/Sources/Differentialis/"
done
for test in "$root"/Tests/*.swift; do
    name="$(basename "$test" .swift)"
    [[ " ${mac_only[*]} " == *" $name "* ]] || ln -s "$test" "$package/Tests/DifferentialisTests/"
done

echo "Needs a Mac, not run here: ${mac_only[*]}"
cd "$package"
swift test "$@"
