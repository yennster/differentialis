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

    private static func gitHeader(a: ComparisonSource, b: ComparisonSource) -> UnifiedPatch.Header? {
        func repoPath(_ source: ComparisonSource) -> (repo: URL, path: String)? {
            switch source {
            case .gitBlob(let repo, _, let path, _), .workingCopy(let repo, let path):
                return (repo.standardizedFileURL, path)
            case .file, .text, .empty:
                return nil
            }
        }
        switch (repoPath(a), repoPath(b)) {
        case let (old?, new?):
            guard old.repo == new.repo else { return nil }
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

    private static func plainLabel(_ source: ComparisonSource) -> String {
        switch source {
        case .file(let url): return url.path
        case .text(_, let name): return name
        case .empty: return "/dev/null"
        case .gitBlob, .workingCopy: return source.subtitle
        }
    }

    /// The patch text, empty when A and B are byte-for-byte the same text. `line` keeps only the
    /// hunk covering that 1-based A or B line (the current change).
    static func make(a: ComparisonSource, b: ComparisonSource,
                     onlyHunkCovering line: (old: Int?, new: Int?)? = nil) throws -> String {
        let old = UnifiedPatch.text(from: try a.loadData(), fallback: ComparisonSource.decodeText)
        let new = UnifiedPatch.text(from: try b.loadData(), fallback: ComparisonSource.decodeText)
        return UnifiedPatch.format(old, new, header: header(a: a, b: b), onlyHunkCovering: line)
    }

    /// A file name for the save panel: the compared file's name with `.patch` added.
    static func suggestedFileName(a: ComparisonSource, b: ComparisonSource) -> String {
        func fileName(_ source: ComparisonSource) -> String? {
            switch source {
            case .file(let url): return url.lastPathComponent
            case .gitBlob(_, _, let path, _), .workingCopy(_, let path):
                return (path as NSString).lastPathComponent
            case .text, .empty: return nil
            }
        }
        let name = fileName(b) ?? fileName(a) ?? "comparison"
        return name + ".patch"
    }
}
