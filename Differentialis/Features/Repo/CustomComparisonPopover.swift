import SwiftUI

struct CustomComparisonPopover: View {
    let repo: GitRepository
    let commits: [GitCommit]
    /// The branch or tag History lists when it isn't HEAD; `commits` then come from it.
    let historyName: String?
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    enum ASideKind: Hashable { case reference, commit }
    enum BSideKind: Hashable { case workingCopy, reference, commit }

    @State private var aKind: ASideKind = .reference
    @State private var bKind: BSideKind = .workingCopy
    @State private var aRef = "HEAD"
    @AppStorage private var aCommit: String
    @State private var bRef = "HEAD"
    /// Set once the user picks a "with:" reference, so the current-branch default can't replace it.
    @State private var bRefPicked = false
    @AppStorage private var bCommit: String
    @State private var bScope: WorkingScope = .all
    @State private var sinceMergeBase = false
    @State private var saving = false
    @State private var saveName = ""

    init(repo: GitRepository, commits: [GitCommit], historyName: String? = nil,
         onClose: @escaping () -> Void) {
        self.repo = repo
        self.commits = commits
        self.historyName = historyName
        self.onClose = onClose
        let draftKey = "customComparison.\(repo.url.standardizedFileURL.path)"
        _aCommit = AppStorage(wrappedValue: "", "\(draftKey).aCommit")
        _bCommit = AppStorage(wrappedValue: "", "\(draftKey).bCommit")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(alignment: .top, spacing: 28) {
                compareColumn
                withColumn
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            mergeBaseToggle
                .padding(.horizontal, 20)
                .padding(.top, 14)
            Divider().padding(.horizontal, 20).padding(.vertical, 14)
            footer
        }
        .padding(.vertical, 16)
        .frame(width: 580)
        .onAppear {
            // Preserve anything the user pasted here across presentations and app launches. Only
            // seed a side from history when that repository has never had a saved draft value.
            // Seed with HEAD's tip, not another branch History happens to be listing.
            let seed = historyName == nil ? commits.first?.id ?? "HEAD" : "HEAD"
            if trimmed(aCommit).isEmpty { aCommit = seed }
            if trimmed(bCommit).isEmpty { bCommit = seed }
        }
        .task {
            // Select the branch by its full name; a detached or unborn HEAD has no branch to select.
            // Leave a ref the user already picked (or swapped in) while git was answering.
            let branch = await offMain { repo.currentBranchRef() }
            guard !bRefPicked, let branch else { return }
            bRef = branch
        }
        .alert("Save comparison", isPresented: $saving) {
            TextField("Name", text: $saveName)
            Button("Save") {
                model.saveCustomComparison(name: saveName.isEmpty ? defaultName : saveName,
                                           a: makeA(), b: makeB(), sinceMergeBase: usesMergeBase)
                onClose()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This comparison will appear under Saved Comparisons.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            HStack(spacing: 0) {
                Text("Custom Comparison ").font(.system(size: 15, weight: .bold))
                Text("in \(model.repoName)").font(.system(size: 15)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { compare() } label: {
                Image(systemName: "arrow.up.forward.app").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.removed)
            .help("Open comparison")
            .disabled(hasInvalidSide)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    // MARK: - Columns

    private var compareColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compare:").font(.system(size: 13, weight: .semibold))
            GlassSegmentedControl(
                selection: $aKind,
                options: [.init(value: .reference, title: "Reference"), .init(value: .commit, title: "Commit")],
                compact: true)
                .disabled(comparesIndexToWorkingTree)
            if comparesIndexToWorkingTree {
                // Unstaged changes are by definition the index against the working tree.
                lockedLabel(icon: "tray.full", text: "Index (staged)")
                    .help("Unstaged changes always compare the index with the working copy")
            } else if aKind == .reference {
                refMenu(selection: $aRef)
            } else {
                commitMenu(selection: $aCommit)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var withColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("with:").font(.system(size: 13, weight: .semibold))
            GlassSegmentedControl(
                selection: $bKind,
                options: [.init(value: .workingCopy, title: "Working Copy"),
                          .init(value: .reference, title: "Reference"),
                          .init(value: .commit, title: "Commit")],
                compact: true)
            switch bKind {
            case .workingCopy: scopeMenu(selection: $bScope)
            case .reference:
                refMenu(selection: Binding(get: { bRef }, set: { bRef = $0; bRefPicked = true }))
            case .commit: commitMenu(selection: $bCommit)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Refs grouped like Tower/Fork. The selection is the ref's full name (`refs/heads/x`,
    /// `refs/tags/x`), so a branch and a tag that share a short name stay distinct to git.
    private func refMenu(selection: Binding<String>) -> some View {
        let refs = model.repoRefs
        return Menu {
            ForEach(refs.filter { $0.kind == .head }) { ref in refButton(ref, selection: selection) }
            refSection("Local Branches", refs.filter { $0.kind == .branch }, selection: selection)
            refSection("Remote Branches", refs.filter { $0.kind == .remoteBranch }, selection: selection)
            refSection("Tags", refs.filter { $0.kind == .tag }, selection: selection)
        } label: {
            menuLabel(icon: "arrow.triangle.branch", text: refDisplayName(selection.wrappedValue))
        }
        .menuStyle(.borderlessButton)
    }

    @ViewBuilder
    private func refSection(_ title: String, _ refs: [GitRef], selection: Binding<String>) -> some View {
        if !refs.isEmpty {
            Section(title) {
                ForEach(refs) { ref in refButton(ref, selection: selection) }
            }
        }
    }

    private func refButton(_ ref: GitRef, selection: Binding<String>) -> some View {
        Button { selection.wrappedValue = ref.fullName } label: {
            Label(ref.name, systemImage: ref.symbol)
        }
    }

    private func refDisplayName(_ value: String) -> String {
        CustomSide.reference(value).label(among: model.repoRefs)
    }

    /// Paste/type any commit hash, or pick one from history. Arbitrary SHAs resolve at compare time.
    private func commitMenu(selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "number").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Paste a commit hash", text: selection)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                Menu {
                    ForEach(commits.prefix(60)) { commit in
                        Button("\(commit.shortSHA)  \(commit.summary)") { selection.wrappedValue = commit.id }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help(historyName.map { "Pick from the history of \($0)" } ?? "Pick from history")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.wellDeep, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))

            if let subject = resolvedSubject(for: selection.wrappedValue) {
                Text(subject).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
    }

    private func resolvedSubject(for hash: String) -> String? {
        let h = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return nil }
        guard !CustomSide.isOptionLike(h) else { return "Not a commit hash or reference" }
        if let c = commits.first(where: { $0.id == h || $0.id.hasPrefix(h) || $0.shortSHA == h }) {
            return c.summary
        }
        return "Resolves “\(h)” when you Compare"
    }

    private func scopeMenu(selection: Binding<WorkingScope>) -> some View {
        Menu {
            ForEach(WorkingScope.allCases, id: \.self) { scope in
                Button(scope.label) { selection.wrappedValue = scope }
            }
        } label: {
            menuLabel(icon: "pencil.and.list.clipboard", text: selection.wrappedValue.label)
        }
        .menuStyle(.borderlessButton)
    }

    private var mergeBaseToggle: some View {
        Toggle(isOn: $sinceMergeBase) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Since common ancestor (A…B)").font(.system(size: 12.5, weight: .medium))
                Text("Only changes made since the sides diverged, like a pull request.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(comparesIndexToWorkingTree)
        .help(comparesIndexToWorkingTree
              ? "Unstaged changes always compare the index with the working copy"
              : "Compare from the merge base of both sides (git diff A...B)")
    }

    private func lockedLabel(icon: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Spacer()
            Image(systemName: "lock").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.wellDeep, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
    }

    private func menuLabel(icon: String, text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Theme.wellDeep, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button { swap() } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.borderless)
            .background(Theme.wellDeep, in: Circle())
            .help(bKind == .workingCopy ? "The working copy can only be on the right" : "Swap sides")
            .disabled(bKind == .workingCopy)

            Spacer()

            Button { saveName = defaultName; saving = true } label: {
                Label("Save", systemImage: "bookmark")
            }
            .buttonStyle(.bordered)
            .disabled(hasInvalidSide)

            Button { compare() } label: {
                Text("Compare").fontWeight(.semibold).padding(.horizontal, 10)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.brand)
            .disabled(hasInvalidSide)
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Logic

    /// Working Copy · Unstaged compares the index with the working tree, so Side A is unused.
    private var comparesIndexToWorkingTree: Bool { bKind == .workingCopy && bScope == .unstaged }
    /// The merge-base toggle has no effect on an index ↔ working tree comparison.
    private var usesMergeBase: Bool { sinceMergeBase && !comparesIndexToWorkingTree }

    private func makeA() -> CustomSide {
        // Side A is ignored for unstaged changes; store HEAD rather than a stale ref that could
        // later fail to resolve (a deleted branch) and drop the saved or restored comparison.
        if comparesIndexToWorkingTree { return .reference("HEAD") }
        return aKind == .reference ? .reference(trimmed(aRef)) : .commit(trimmed(aCommit))
    }
    private func makeB() -> CustomSide {
        switch bKind {
        case .workingCopy: return .workingCopy(bScope)
        case .reference: return .reference(trimmed(bRef))
        case .commit: return .commit(trimmed(bCommit))
        }
    }

    /// Trim pasted refs/hashes — a trailing space or newline from the clipboard otherwise makes
    /// `git` fail with "unknown revision" on an otherwise-valid hash.
    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// An empty side, or one git would parse as an option, can't be compared or saved (unknown
    /// refs still fail cleanly at compare time, once git can look them up off the main thread).
    private var hasInvalidSide: Bool {
        [makeA(), makeB()].contains { $0.hasOptionLikeRef || $0.isEmptyRef }
    }
    private var defaultName: String {
        CustomSide.title(a: makeA(), b: makeB(), sinceMergeBase: usesMergeBase, refs: model.repoRefs)
    }

    private func compare() {
        let a = makeA()
        let b = makeB()
        // Commit dismissal first so the AppKit popover is gone before a fast git operation can
        // replace RepositoryView (and therefore dismantle the popover's positioning view).
        onClose()
        model.runCustomComparison(a: a, b: b, sinceMergeBase: usesMergeBase)
    }

    private func swap() {
        // Swap is only meaningful when both sides are refs/commits (the button is disabled otherwise).
        let oldARef = aRef, oldACommit = aCommit, oldAKind = aKind
        if bKind != .workingCopy {
            aKind = bKind == .reference ? .reference : .commit
            aRef = bRef; aCommit = bCommit
            bKind = oldAKind == .reference ? .reference : .commit
            bRef = oldARef; bCommit = oldACommit
            bRefPicked = true
        }
    }
}
