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
        }
    }

    private func source(_ side: GitSide?, path: String, label: String) -> ComparisonSource {
        guard let side else {
            let name = (path as NSString).lastPathComponent
            return .empty(name: "\(name) — \(label) (absent)")
        }
        return source(side, path: path, label: label)
    }

    /// Build a file-level `Comparison` for a changed file between two git sides.
    func makeComparison(file: GitChangedFile,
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
        guard file.status == .conflicted, let stages = file.comparison,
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
    func customChangeset(a: CustomSide, b: CustomSide) throws -> ResolvedChangeset {
        let aRef = a.refString
        try validateRevision(aRef, allowsUnbornHead: b.isWorkingCopy)
        if !b.isWorkingCopy { try validateRevision(b.refString) }
        if case .workingCopy(let scope) = b {
            switch scope {
            case .staged:
                let files = try changedFilesFromReferenceToIndex(aRef)
                return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: a.label,
                                         b: .index, bLabel: "Index")
            case .unstaged:
                let files = try unstagedChanges()
                return ResolvedChangeset(files: files, a: .index, aLabel: "Index",
                                         b: .workingCopy, bLabel: "Working Copy")
            case .all:
                let files = try changedFilesAcrossWorkingLayers(aRef, refLabel: a.label)
                return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: a.label,
                                         b: .workingCopy, bLabel: b.label)
            }
        } else {
            let files = try changedFiles(from: aRef, to: b.refString)
            return ResolvedChangeset(files: files, a: .ref(aRef), aLabel: a.label,
                                     b: .ref(b.refString), bLabel: b.label)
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
        let aLabel = parent.map { String($0.prefix(7)) } ?? "—"
        return (files, a, .ref(commit.id), aLabel, commit.shortSHA)
    }
}
