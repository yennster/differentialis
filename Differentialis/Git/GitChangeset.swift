import Foundation

extension GitRepository {
    // `makeComparison` is called from SwiftUI view bodies, so this must NEVER shell out to git:
    // `Process.waitUntilExit` pumps the run loop, re-enters the SwiftUI update cycle mid-layout
    // and crashes (AttributeGraph precondition / RootGeometry recursion). A `GitRepository` is
    // always created with its working-tree root as `url` (see AppModel.openRepository), so the
    // root is just `url` — no subprocess needed.
    private var rootURL: URL { url }

    private func source(_ side: GitSide, path: String, label: String) -> ComparisonSource {
        switch side {
        case .ref(let ref): return .gitBlob(repo: rootURL, ref: ref, path: path, label: label)
        case .index: return .gitIndex(repo: rootURL, path: path)
        case .indexStage(let stage):
            // `git show :2:path` / `:3:path` addresses the two unmerged index sides. Representing
            // these as git blobs also keeps file properties and content classification working.
            return .gitBlob(repo: rootURL, ref: ":\(stage)", path: path, label: label)
        case .workingCopy: return .workingCopy(repo: rootURL, path: path)
        case .checkpoint(let file): return .checkpoint(file, repo: rootURL, path: path)
        }
    }

    /// The label of the side before a root commit.
    private static let noParentLabel = "—"

    private func source(_ side: GitSide?, path: String, label: String) -> ComparisonSource {
        guard let side else {
            let name = (path as NSString).lastPathComponent
            // A root commit has no parent to name.
            return .empty(name: label == Self.noParentLabel ? "\(name) (absent)" : "\(name) — \(label) (absent)")
        }
        return source(side, path: path, label: label)
    }

    /// Build a file-level `Comparison` for a changed file between two git sides.
    func makeComparison(file: GitChangedFile,
                        a: GitSide, aLabel: String,
                        b: GitSide, bLabel: String) -> Comparison {
        var comparison = comparisonFromSources(file: file, a: a, aLabel: aLabel, b: b, bLabel: bLabel)
        // A link's destination or a submodule's commit is text, even in `logo.png` or `libfoo.dylib`.
        if file.isLinkOrSubmodule { comparison.mode = .text }
        return comparison
    }

    private func comparisonFromSources(file: GitChangedFile,
                                       a: GitSide, aLabel: String,
                                       b: GitSide, bLabel: String) -> Comparison {
        if let endpoints = file.comparison {
            return Comparison.make(
                a: source(endpoints.a, path: endpoints.aPath, label: endpoints.aLabel),
                b: source(endpoints.b, path: endpoints.bPath, label: endpoints.bLabel),
                title: file.path)
        }

        let aPath = file.oldPath ?? file.path
        let bPath = file.path

        let aSource: ComparisonSource
        if file.status == .added || file.status == .untracked {
            aSource = .empty(name: file.path)
        } else {
            aSource = source(a, path: aPath, label: aLabel)
        }

        let bSource: ComparisonSource
        if file.status == .deleted {
            bSource = .empty(name: file.path)
        } else {
            bSource = source(b, path: bPath, label: bLabel)
        }

        return Comparison.make(a: aSource, b: bSource, title: file.path)
    }

    // MARK: - File history

    /// A revision of a file against its previous version: the file in the commit's first parent
    /// (under its old name, for a rename) against the file as the commit left it. An added file has
    /// no previous version and a deleted one no new version; each reads as an absent side. Like
    /// `makeComparison`, called from view bodies, so it runs no git.
    func makeComparison(previousVersionOf revision: GitFileRevision) -> Comparison {
        let parentLabel = revision.commit.firstParent.map { String($0.prefix(7)) } ?? Self.noParentLabel
        var comparison = Comparison.make(
            a: source(revision.parentSide, path: revision.parentPath, label: parentLabel),
            b: source(revision.side, path: revision.path, label: revision.commit.shortSHA),
            title: "\(revision.path) @ \(revision.commit.shortSHA)")
        if revision.isLinkOrSubmodule { comparison.mode = .text }
        return comparison
    }

    /// Two revisions of a file against each other, `older` on the left, each under the name the
    /// file had in that commit. A revision that deleted the file reads as absent.
    func makeComparison(from older: GitFileRevision, to newer: GitFileRevision) -> Comparison {
        var comparison = Comparison.make(
            a: source(older.side, path: older.path, label: older.commit.shortSHA),
            b: source(newer.side, path: newer.path, label: newer.commit.shortSHA),
            title: "\(newer.path) @ \(older.commit.shortSHA) → \(newer.commit.shortSHA)")
        if older.isLinkOrSubmodule || newer.isLinkOrSubmodule { comparison.mode = .text }
        return comparison
    }

    /// A revision of a file against the working copy at `workingPath` (the name the file has now).
    func makeComparison(_ revision: GitFileRevision, withWorkingCopyAt workingPath: String) -> Comparison {
        var comparison = Comparison.make(
            a: source(revision.side, path: revision.path, label: revision.commit.shortSHA),
            b: source(.workingCopy, path: workingPath, label: "Working Copy"),
            title: "\(workingPath) @ \(revision.commit.shortSHA) → Working Copy")
        if revision.isLinkOrSubmodule { comparison.mode = .text }
        return comparison
    }

    /// Where Show File History starts for a row of a changeset compared `a` → `b`. A row whose
    /// newer side is a commit starts there, under the file's name there (a deletion too: its
    /// history from that commit begins with the deleting commit), and so does one whose older side
    /// is a commit and newer side absent. A working row (newer side the index or the working copy,
    /// or an index → working copy or conflict row) starts at HEAD under its newest name, which the
    /// view maps to HEAD's name for a staged rename, with `workingPath` set when the working copy
    /// has the file. Nil for a file new since HEAD, which has no committed history. Runs no git.
    func fileHistoryTarget(for file: GitChangedFile,
                           a: GitSide, aLabel: String,
                           b: GitSide, bLabel: String) -> FileHistoryTarget? {
        let endpoints = file.comparison ?? GitFileComparison(
            a: (file.status == .added || file.status == .untracked) ? nil : a,
            aPath: file.oldPath ?? file.path, aLabel: aLabel,
            b: file.status == .deleted ? nil : b,
            bPath: file.path, bLabel: bLabel)
        if case .ref(let ref)? = endpoints.b, !endpoints.bPath.isEmpty {
            return FileHistoryTarget(path: endpoints.bPath, start: ref, startLabel: endpoints.bLabel)
        }
        // A commit's deletion: start at the commit that deleted it, which `b` names.
        if endpoints.b == nil, file.comparison == nil, case .ref(let ref) = b, case .ref? = endpoints.a,
           !endpoints.aPath.isEmpty {
            return FileHistoryTarget(path: endpoints.aPath, start: ref, startLabel: bLabel)
        }
        switch endpoints.a {
        case .ref(let ref)? where endpoints.b == nil:
            guard !endpoints.aPath.isEmpty else { return nil }
            return FileHistoryTarget(path: endpoints.aPath, start: ref, startLabel: endpoints.aLabel)
        case .ref?, .index?, .indexStage?, .checkpoint?:
            // A working row. Its newest name (a staged rename's new name, say) is resolved to HEAD's
            // name when the history loads; the deleted side keeps the name it had.
            let path = endpoints.b == nil ? endpoints.aPath : endpoints.bPath
            guard !path.isEmpty else { return nil }
            // An All Changes staged-only row (it carries its endpoints) has the index's bytes in the
            // working copy too; a Staged scope row may not.
            let indexMatchesWorkingCopy = endpoints.b == .index && file.comparison != nil
            let workingPath = (endpoints.b == .workingCopy || indexMatchesWorkingCopy) ? endpoints.bPath : nil
            return FileHistoryTarget(path: path, start: "HEAD", startLabel: "HEAD", workingPath: workingPath)
        case .workingCopy?, nil:
            // Absent before: new since `a`. When `a` is HEAD (the Repository view's working changes)
            // that means no committed history; an older `a` (`v1.0` → Working Copy), or a staged
            // deletion re-created in the working copy, can still have history at HEAD.
            let path = endpoints.bPath
            guard endpoints.b != nil, !path.isEmpty else { return nil }
            // A checkpoint's row, which has no layer, is new since the checkpoint and may have been
            // committed meanwhile, so it says for itself.
            let untracked = file.status == .untracked && file.layer != .stagedAndUnstaged
            let newSinceHead = untracked || file.isNewSinceHead
                || (a == .ref("HEAD") && file.layer != nil && file.layer != .stagedAndUnstaged)
            guard !newSinceHead else { return nil }
            let workingPath = endpoints.b == .workingCopy ? path : nil
            return FileHistoryTarget(path: path, start: "HEAD", startLabel: "HEAD", workingPath: workingPath)
        }
    }

    /// A 3-way merge of an unresolved conflict's index stages: Base is stage 1, Left (Ours) stage 2,
    /// Right (Theirs) stage 3, each an absent (empty) source when git has no such stage, as in an
    /// add/add conflict (no common ancestor). Save writes the working-copy file.
    ///
    /// Nil for a row that is not a conflict; for a conflict where Ours or Theirs deleted the file
    /// (modify/delete, delete/delete), since a merge can only save text, never "deleted", and an
    /// empty file is the wrong resolution; and for images or binary files, which the merge view
    /// can't show and a UTF-8 save would corrupt. Like `makeComparison`, called from view bodies,
    /// so it must not run git: kinds come from the name, or a 4 KB sniff of the working file.
    func conflictMerge(for file: GitChangedFile) -> Comparison? {
        guard file.status == .conflicted, !file.isLinkOrSubmodule, let stages = file.comparison,
              stages.a != nil, stages.b != nil else { return nil }
        let base = source(stages.base, path: file.path, label: "Base")
        let left = source(stages.a, path: stages.aPath, label: stages.aLabel)
        let right = source(stages.b, path: stages.bPath, label: stages.bLabel)
        // A symlink or submodule conflict is not file text: the save would replace a link with a
        // regular file, and a gitlink has no blob to read.
        let workingURL = rootURL.appendingPathComponent(file.path)
        if let type = (try? FileManager.default.attributesOfItem(atPath: workingURL.path))?[.type] as? FileAttributeType,
           type != .typeRegular { return nil }
        let workingFile = ComparisonSource.workingCopy(repo: rootURL, path: file.path)
        guard [base, left, right, workingFile].allSatisfy({ $0.kind == .text }) else { return nil }
        return Comparison.merge(base: base, left: left, right: right,
                                output: rootURL.appendingPathComponent(file.path),
                                title: "Merge: \(file.path)")
    }

    /// Added/deleted line counts for the files of `changeset(forCommit:)`, by path. A separate call
    /// because `--numstat` reads every blob: the file list shows first and the counts follow.
    func lineStats(forCommit commit: GitCommit) throws -> [String: GitLineStat] {
        if let parent = commit.firstParent { return try lineStats(from: parent, to: commit.id) }
        return try lineStats(inCommit: commit.id)
    }

    /// Resolve a custom comparison (the "Custom Comparison" popover) into a file list + sides.
    /// The "Compare:" (A) side is always a reference/commit; "with:" (B) may be the working copy.
    ///
    /// With `sinceMergeBase`, Side A is replaced by the common ancestor of A and B (B's commit is
    /// HEAD for a working-copy side), like `git diff A...B` or a pull request diff: only the
    /// changes made on B since it diverged from A are listed, not commits A gained afterwards.
    /// Working Copy · Unstaged always compares the index with the working tree (untracked files
    /// included, see `unstagedChanges`), so it ignores both
    /// Side A and `sinceMergeBase`.
    func customChangeset(a: CustomSide, b: CustomSide, sinceMergeBase: Bool = false) throws -> ResolvedChangeset {
        if case .workingCopy(.unstaged) = b {
            let files = try unstagedChanges()
            return ResolvedChangeset(files: files, a: .index, aLabel: "Index",
                                     b: .workingCopy, bLabel: "Working Copy")
        }

        // Full ref names label as git's short form, which stays unambiguous (`tags/x` vs `heads/x`).
        let refs = [a, b].contains { $0.refString.hasPrefix("refs/") } ? ((try? self.refs()) ?? []) : []
        var aRef = a.refString
        var aLabel = a.label(among: refs)
        let bLabel = b.label(among: refs)
        // HEAD is its own merge base with the working copy's HEAD, so skip the lookup; this also
        // keeps an unborn HEAD (no commits yet) comparable against the empty tree.
        let usesMergeBase = sinceMergeBase && !(b.isWorkingCopy && aRef == "HEAD")
        if usesMergeBase {
            let base = try mergeBase(aRef, b.refString,
                                     aLabel: aLabel, bLabel: b.isWorkingCopy ? "HEAD" : bLabel)
            aRef = base
            aLabel = "\(aLabel) (merge base \(base.prefix(7)))"
        } else {
            try validateRevision(aRef, allowsUnbornHead: b.isWorkingCopy)
            if !b.isWorkingCopy { try validateRevision(b.refString) }
        }

        switch b {
        case .workingCopy(.staged):
            let files = try changedFilesFromReferenceToIndex(aRef)
            return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: aLabel,
                                     b: .index, bLabel: "Index")
        case .workingCopy:
            let files = try changedFilesAcrossWorkingLayers(aRef, refLabel: aLabel)
            return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: aLabel,
                                     b: .workingCopy, bLabel: bLabel)
        case .reference, .commit:
            let files = try changedFiles(from: aRef, to: b.refString)
            return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: aLabel,
                                     b: .ref(b.refString), bLabel: bLabel)
        }
    }

    /// Files changed when viewing a single commit (parent ↔ commit).
    func changeset(forCommit commit: GitCommit) throws -> (files: [GitChangedFile], a: GitSide, b: GitSide, aLabel: String, bLabel: String) {
        let parent = commit.firstParent
        // For a merge commit, `diff-tree <sha>` emits nothing — diff against the first parent so
        // the changeset isn't empty. `diff-tree --root` still handles the parentless root commit.
        let files: [GitChangedFile]
        if let parent {
            files = try changedFiles(from: parent, to: commit.id)
        } else {
            files = try changedFiles(inCommit: commit.id)
        }
        let a: GitSide = .ref(parent ?? "\(commit.id)^")
        let aLabel = parent.map { String($0.prefix(7)) } ?? Self.noParentLabel
        return (files, a, .ref(commit.id), aLabel, commit.shortSHA)
    }

    /// Everything `commit` changed, against the same parent as `changeset(forCommit:)`, as a patch
    /// `git apply` accepts: binary files, file modes, renames, links, and submodules included. Empty
    /// when the commit changed nothing. Text keeps the bytes git stores, so the patch may not be UTF-8.
    ///
    /// An opened repository's configuration isn't trusted here. Programs it names to compare or convert
    /// files, or to watch the working copy, don't run, and settings that would leave out what
    /// `git apply` needs are overridden, including ones `diff-tree` ignores today. Git also reads a
    /// file from the working copy instead of its blob when the index calls it unchanged, which
    /// configuration can make true of an edited file, so it is given an index that doesn't exist:
    /// otherwise uncommitted text could end up in the patch.
    func patch(forCommit commit: GitCommit) throws -> Data {
        let options = ["-c", "core.fsmonitor=false", "-c", "core.quotePath=true",
                       "-c", "diff.suppressBlankEmpty=false", "diff-tree", "--no-commit-id", "-r", "--root", "-M", "-U3",
                       "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "--no-color", "--no-relative",
                       "--src-prefix=a/", "--dst-prefix=b/", "--submodule=short", "--ignore-submodules=none",
                       "--end-of-options"]
        let noIndex = FileManager.default.temporaryDirectory.appendingPathComponent("no-index-\(UUID().uuidString)")
        return try runData(options + (commit.firstParent.map { [$0, commit.id] } ?? [commit.id]),
                           environment: ["GIT_INDEX_FILE": noIndex.path])
    }
}
