import Foundation

/// Builds the unified patch for a two-way text comparison (Edit ▸ Copy as Patch,
/// File ▸ Export ▸ Unified Diff…). Reads both sides, so call it off the main actor.
enum ComparisonPatch {
    /// The patch header for two sides. Sides from one repository (blobs, the index, the working
    /// copy, or an absent side beside one of those) get a git header with repository-relative
    /// `a/` and `b/` paths, so `git apply` works from the repository root. Anything else (files
    /// outside a repository, pasted text, two repositories) gets a plain `diff -u` header that
    /// names each side by its path or name, and `/dev/null` for an absent side.
    static func header(a: ComparisonSource, b: ComparisonSource) -> UnifiedPatch.Header {
        if let git = gitHeader(a: a, b: b) { return git }
        return .plain(oldLabel: plainLabel(a), newLabel: plainLabel(b))
    }

    /// Whether `make` gives an empty patch for sides holding these bytes, without formatting one:
    /// the bytes match and the header doesn't describe a change on its own. An added or deleted
    /// empty file, or a rename, still makes a header-only patch git can apply. Modes aren't looked up
    /// (that runs git), so a change of permissions alone counts as empty here: ask `modeChange` too.
    static func isEmpty(aData: Data, bData: Data, a: ComparisonSource, b: ComparisonSource) -> Bool {
        guard aData == bData else { return false }
        if case let .git(oldPath, newPath, _, _) = header(a: a, b: b), oldPath != newPath { return false }
        return true
    }

    private static func gitHeader(a: ComparisonSource, b: ComparisonSource) -> UnifiedPatch.Header? {
        func repoPath(_ source: ComparisonSource) -> (repo: URL, path: String)? {
            switch source {
            case .gitBlob(let repo, _, let path, _), .workingCopy(let repo, let path):
                return (repo.standardizedFileURL, path)
            case .file, .symlink, .text, .empty:
                return nil
            }
        }
        switch (repoPath(a), repoPath(b)) {
        case let (old?, new?):
            guard old.repo == new.repo else { return nil }
            // Different paths are a rename: the app finds renames (`-M`) but not copies, so a
            // changeset never pairs two files that both survive.
            return .git(oldPath: old.path, newPath: new.path)
        case let (old?, nil):
            guard case .empty = b else { return nil }
            return .git(oldPath: old.path, newPath: nil)
        case let (nil, new?):
            guard case .empty = a else { return nil }
            return .git(oldPath: nil, newPath: new.path)
        case (nil, nil):
            return nil
        }
    }

    /// `header(a:b:)` with each side's git file mode filled in, so an executable stays executable and
    /// a link stays a link. A mode that can't be read is left out. Runs git.
    private static func headerWithModes(a: ComparisonSource, b: ComparisonSource) -> UnifiedPatch.Header {
        let header = header(a: a, b: b)
        guard case let .git(oldPath, newPath, _, _) = header else { return header }
        func mode(_ source: ComparisonSource) -> String? {
            switch source {
            case .gitBlob where source.checkpointFile != nil:
                return source.checkpointMode
            case .gitBlob(let repo, let ref, let path, _):
                return GitRepository(url: repo).entry(ref: ref, path: path)?.mode
            case .workingCopy(let repo, let path):
                return GitRepository(url: repo).workingCopyMode(path: path)
            case .file, .symlink, .text, .empty:
                return nil
            }
        }
        return .git(oldPath: oldPath, newPath: newPath, oldMode: mode(a), newMode: mode(b))
    }

    /// The change of git file mode between two sides of one repository; nil when the modes match or
    /// aren't known, or a side is absent. Runs git, so call it off the main actor.
    static func modeChange(a: ComparisonSource, b: ComparisonSource) -> FileModeChange? {
        guard case let .git(_?, _?, oldMode, newMode) = headerWithModes(a: a, b: b) else { return nil }
        return FileModeChange(old: oldMode, new: newMode)
    }

    private static func plainLabel(_ source: ComparisonSource) -> String {
        switch source {
        case .file(let url), .symlink(let url): return url.path
        case .text(_, let name): return name
        case .empty: return "/dev/null"
        case .gitBlob, .workingCopy: return source.subtitle
        }
    }

    struct NotUTF8: LocalizedError {
        let name: String
        var errorDescription: String? {
            "“\(name)” isn’t UTF-8 text. A patch is UTF-8, so its lines wouldn’t match this file and it couldn’t be applied."
        }
    }

    /// The patch text, empty when A and B are byte-for-byte the same text (and, in a repository, the
    /// same path and file mode). `line` keeps only the
    /// hunk covering that 1-based A or B line (the current change), numbered as the diff view
    /// numbers lines. Throws `NotUTF8` for a side that isn't UTF-8, unless no line of it is in the patch.
    static func make(a: ComparisonSource, b: ComparisonSource,
                     onlyHunkCovering line: (old: Int?, new: Int?)? = nil) throws -> String {
        try make(a: a, b: b, aData: try a.loadData(), bData: try b.loadData(), onlyHunkCovering: line)
    }

    /// The patch between `aData` and `bData`, headed as `a` and `b`: a side with unsaved edits
    /// passes the edited bytes rather than the file's.
    static func make(a: ComparisonSource, b: ComparisonSource, aData: Data, bData: Data,
                     onlyHunkCovering line: (old: Int?, new: Int?)? = nil) throws -> String {
        let header = headerWithModes(a: a, b: b)
        if aData == bData, !UnifiedPatch.replacesFile(header) {
            // Only the header can say anything (a rename, new permissions), whatever the encoding.
            return line == nil ? UnifiedPatch.format("", "", header: header) : ""
        }
        guard let old = UnifiedPatch.text(from: aData) else { throw NotUTF8(name: a.displayName) }
        guard let new = UnifiedPatch.text(from: bData) else { throw NotUTF8(name: b.displayName) }
        let patchLine = line.map { line in
            (old: line.old.map { UnifiedPatch.patchLine(forViewLine: $0, in: old) },
             new: line.new.map { UnifiedPatch.patchLine(forViewLine: $0, in: new) })
        }
        return UnifiedPatch.format(old, new, header: header, onlyHunkCovering: patchLine)
    }

    /// A file name for the save panel: the compared file's name with `.patch` added.
    static func suggestedFileName(a: ComparisonSource, b: ComparisonSource) -> String {
        func fileName(_ source: ComparisonSource) -> String? {
            switch source {
            case .file(let url), .symlink(let url): return url.lastPathComponent
            case .gitBlob(_, _, let path, _), .workingCopy(_, let path):
                return (path as NSString).lastPathComponent
            case .text, .empty: return nil
            }
        }
        let name = fileName(b) ?? fileName(a) ?? "comparison"
        return name + ".patch"
    }
}
