import SwiftUI
import Observation
import UniformTypeIdentifiers

/// An opened changeset (a custom comparison result or a saved comparison) shown as a file list.
struct OpenChangeset: Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String
    var repo: GitRepository
    // The defining sides are kept so the changeset can be persisted and re-resolved
    // on the next launch (see OpenChangesetStore / restoreOpenChangesets).
    var a: CustomSide
    var b: CustomSide
    var sinceMergeBase = false
    var resolved: ResolvedChangeset
    /// Counts finished refreshes, so the open file's diff reloads along with the list
    /// (see `EnvironmentValues.changesetRevision`).
    var revision = 0

    /// Matches RecentProject.path (both standardize the working-tree root) for sidebar nesting.
    var repoPath: String { repo.url.standardizedFileURL.path }

    var persisted: PersistedChangeset {
        PersistedChangeset(title: title, subtitle: subtitle, repoPath: repoPath,
                           a: a, b: b, sinceMergeBase: sinceMergeBase)
    }
}

@MainActor
@Observable
final class AppModel {
    static var shared: AppModel!

    init() {
        AppModel.shared = self
        updater.activeCommandLineWaits = { [weak self] in self?.activeCommandLineWaitCount ?? 0 }
    }

    enum Route: Hashable {
        case welcome
        case repository
        case comparison(UUID)
        case changeset(UUID)
    }

    var route: Route = .welcome {
        didSet {
            // Navigating elsewhere is itself a newer user intent. Cancel the authority of any
            // repository probe that is still running so it cannot pull the app back afterward.
            if route != oldValue { repositoryOpenRequest = UUID() }
        }
    }
    var comparisons: [Comparison] = []
    var changesets: [OpenChangeset] = []

    var repo: GitRepository?
    var repoName: String = ""
    var repoRefs: [GitRef] = []

    var errorMessage: String?
    var showShortcuts = false
    let store = ComparisonStore()
    let projects = RecentProjectsStore()
    let openStore = OpenChangesetStore()
    /// Unsaved edits to files in text comparisons (Copy Change to A / B), by file.
    let fileEdits = FileEditStore()
    let updater = SparkleUpdater()
    var openRepoPath: String?
    private var didProcessLaunchArguments = false
    private var repositoryOpenRequest = UUID()
    private var pastedTextCount = 0
    /// Brings back a window when none is open, so a `--wait` request never lands out of sight.
    /// Set by `RootView`, which has the `openWindow` action.
    @ObservationIgnored var showMainWindow: (@MainActor () -> Void)?

    // MARK: - Opening from paths (command line or `open` Apple Event)

    /// Routes file/folder URLs into the right view. Shared by launch-argument parsing and the
    /// `application(_:open:)` Apple Event handler so `open -a Differentialis <path>` lands in the
    /// app whether it is being launched or already running — not just on a fresh launch.
    func open(urls: [URL]) async {
        guard !urls.isEmpty else { return }
        if urls.count == 1, urls[0].pathExtension == CommandLineWait.requestExtension {
            openWaitRequest(at: urls[0])
            return
        }

        switch urls.count {
        case 1:
            // openRepositoryImpl re-checks isRepository and surfaces "'X' is not a git
            // repository." as an in-app error, so CLI users get feedback instead of a
            // silent no-op on a single non-repo path.
            openRepository(at: urls[0])
            showMainWindow?()
        case 2:
            let nonNull = urls.filter { $0.path != "/dev/null" }
            let kinds = Set(nonNull.map(isDirectory))
            guard kinds.count <= 1 else {
                errorMessage = "Choose either two files or two folders to compare."
                showMainWindow?()
                return
            }
            open(Comparison.make(a: CommandLineWait.source(for: urls[0]),
                                 b: CommandLineWait.source(for: urls[1])))
            showMainWindow?()
        case 3:
            guard urls.allSatisfy({ $0.path == "/dev/null" || !isDirectory($0) }) else {
                errorMessage = "A 3-way merge requires three files: base, left, and right."
                showMainWindow?()
                return
            }
            open(Comparison.merge(base: CommandLineWait.source(for: urls[0]),
                                  left: CommandLineWait.source(for: urls[1]),
                                  right: CommandLineWait.source(for: urls[2])))
            showMainWindow?()
        default:
            errorMessage = "Open one repository, two items to compare, or three files to merge."
            showMainWindow?()
        }
    }

    /// Opens the comparison a waiting `differentialis --wait` asked for (see `CommandLineWait`).
    private func openWaitRequest(at url: URL) {
        let directory = CommandLineWait.directory
        guard let token = CommandLineWait.token(forRequestAt: url, in: directory) else {
            errorMessage = "“\(url.lastPathComponent)” is not a request from the differentialis command-line tool."
            showMainWindow?()
            return
        }
        // The same request delivered twice must not open a second tab the launcher never hears
        // about, and one whose launcher has already exited (and removed it) has nobody waiting.
        guard !comparisons.contains(where: { $0.waitToken == token }),
              FileManager.default.fileExists(atPath: url.path) else { return }
        CommandLineWait.acknowledge(token: token, in: directory)

        do {
            // A few hundred bytes the launcher has just written; small enough to read here.
            let request = try CommandLineWait.parse(Data(contentsOf: url), token: token)
            open(try CommandLineWait.comparison(for: request, isDirectory: { self.isDirectory($0) }))
            showMainWindow?()
        } catch {
            errorMessage = error.localizedDescription
            CommandLineWait.finish(token: token, status: CommandLineWait.unresolved, in: directory)
            showMainWindow?()
        }
    }

    /// Tells a waiting launcher how its comparison ended. A merge succeeds only when its last save
    /// to git's file left no conflict markers, which is what `git mergetool` (with `trustExitCode`)
    /// checks.
    private func finishWaiting(for comparison: Comparison) {
        guard let token = comparison.waitToken else { return }
        let resolved = comparison.mergeSession.map(\.outputResolved) ?? true
        CommandLineWait.finish(token: token,
                               status: resolved ? CommandLineWait.success : CommandLineWait.unresolved)
    }

    /// Open comparisons whose `differentialis --wait` launcher is still blocked on them. Reads
    /// `comparisons`, so observers see it change as they are opened and closed.
    var activeCommandLineWaitCount: Int {
        CommandLineWait.waitingCount(of: comparisons.map(\.waitToken))
    }

    /// Releases every waiting launcher as the app quits.
    func finishAllWaits() {
        for comparison in comparisons { finishWaiting(for: comparison) }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    func openFromLaunchArguments() async {
        guard !didProcessLaunchArguments else { return }
        didProcessLaunchArguments = true
        let fm = FileManager.default
        let urls = CommandLine.arguments.dropFirst()
            .filter { fm.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        await open(urls: urls)
    }

    // MARK: - Opening

    func open(_ comparison: Comparison) {
        if !comparisons.contains(where: { $0.id == comparison.id }) {
            comparisons.append(comparison)
        }
        route = .comparison(comparison.id)
    }

    /// Opens a 3-way merge that saves to `output`, or switches to the merge already open for that
    /// file, so a second click doesn't start over and lose its choices. Its Refresh reloads the
    /// stages; a save still asks if the file changed after it first loaded. A `git mergetool`
    /// merge of the same file is not reused: its sources are temporary files git removes.
    func openMerge(_ merge: Comparison) {
        if let output = merge.mergeSession?.output?.standardizedFileURL,
           let existing = comparisons.first(where: {
               $0.mode == .merge && $0.waitToken == nil
                   && $0.mergeSession?.output?.standardizedFileURL == output
           }) {
            route = .comparison(existing.id)
            return
        }
        open(merge)
    }

    /// Opens an empty pasted-text comparison: two editors to type or paste into, no files needed.
    func newPastedTextComparison() {
        pastedTextCount += 1
        open(Comparison.pasted(title: pastedTextCount == 1 ? "Pasted Text" : "Pasted Text \(pastedTextCount)"))
    }

    /// Persisted changesets whose repository was missing/offline at startup; kept out of the
    /// active sidebar list but merged back whenever `open-changesets.json` is written.
    private var unmountedChangesets: [PersistedChangeset] = []
    private var didStartRestore = false

    func openChangeset(_ changeset: OpenChangeset) {
        let persisted = changeset.persisted
        unmountedChangesets.removeAll { $0 == persisted }
        changesets.append(changeset)
        route = .changeset(changeset.id)
        persistOpenChangesets()
    }

    private func persistOpenChangesets() {
        let active = changesets.map(\.persisted)
        openStore.replace(with: OpenChangesetStore.merged(active: active, preserved: unmountedChangesets))
    }

    /// Reopens the changesets from the last session, re-resolving each against its repository.
    /// Failures are skipped quietly — a launch should never start with an error alert. An entry
    /// whose repository is missing or offline (an unmounted volume) stays persisted for a later
    /// launch; one whose repository is there but whose sides no longer resolve (a deleted branch)
    /// is dropped, so it can't linger unseen forever. (Entries with a ref git would read as an
    /// option are also dropped, by `OpenChangesetStore`.)
    func restoreOpenChangesets() async {
        guard !didStartRestore else { return }
        didStartRestore = true
        let persistedItems = openStore.items
        // Every entry counts as preserved until it is probed, so a save triggered by the user
        // while restore is still awaiting git (opening or closing a changeset) can't drop the
        // entries not yet checked.
        for item in persistedItems where !unmountedChangesets.contains(item) {
            unmountedChangesets.append(item)
        }
        var changed = false
        for item in persistedItems {
            let url = URL(fileURLWithPath: item.repoPath)
            let repository = GitRepository(url: url)
            let outcome = await offMain { () -> (isRepository: Bool, resolved: ResolvedChangeset?) in
                guard GitRepository.isRepository(url) else { return (false, nil) }
                return (true, try? repository.customChangeset(
                    a: item.a, b: item.b, sinceMergeBase: item.sinceMergeBase))
            }
            // The user opened (and maybe closed) this same changeset meanwhile: their action wins.
            guard unmountedChangesets.contains(item) else { continue }
            guard outcome.isRepository else { continue }  // offline: stays preserved
            unmountedChangesets.removeAll { $0 == item }
            changed = true
            guard let resolved = outcome.resolved else { continue }  // unresolvable: dropped
            let alreadyOpen = changesets.contains { $0.persisted == item }
            if !alreadyOpen {
                changesets.append(OpenChangeset(title: item.title, subtitle: item.subtitle,
                                                repo: repository, a: item.a, b: item.b,
                                                sinceMergeBase: item.sinceMergeBase,
                                                resolved: resolved))
            }
        }
        if changed { persistOpenChangesets() }
    }

    func comparison(_ id: UUID) -> Comparison? { comparisons.first { $0.id == id } }
    func changeset(_ id: UUID) -> OpenChangeset? { changesets.first { $0.id == id } }

    private var changesetRefreshes = LatestRequests<UUID>()

    func isRefreshingChangeset(_ id: UUID) -> Bool { changesetRefreshes.isPending(id) }

    /// Re-resolves an open changeset's file list from its defining sides, so a Working Copy side
    /// picks up files edited, staged, created, or reverted since it was opened. Git runs off the
    /// main actor. On failure the current list stays and the error is shown; the open file still
    /// reloads, since a failed list refresh says nothing about that file's contents.
    func refreshChangeset(_ id: UUID) async {
        guard let current = changeset(id) else { return }
        let request = changesetRefreshes.begin(id)
        let repository = current.repo, a = current.a, b = current.b
        let sinceMergeBase = current.sinceMergeBase
        let outcome = await offMain { () -> (ResolvedChangeset?, String?) in
            do { return (try repository.customChangeset(a: a, b: b, sinceMergeBase: sinceMergeBase), nil) }
            catch { return (nil, error.localizedDescription) }
        }
        guard changesetRefreshes.finish(id, request),
              let index = changesets.firstIndex(where: { $0.id == id }) else { return }
        if let resolved = outcome.0 {
            changesets[index].resolved = resolved
        } else {
            errorMessage = outcome.1
        }
        changesets[index].revision += 1
    }

    var selectedComparison: Comparison? {
        if case .comparison(let id) = route { return comparison(id) }
        return nil
    }

    // MARK: - Closing

    func closeComparison(_ id: UUID) {
        let closing = comparison(id)
        if let closing, let session = closing.mergeSession {
            // The prompt names the merge rather than switching to it, so closing from the sidebar
            // leaves the current route (and any repository open in flight) alone.
            guard session.confirmDiscardingChanges(before: .close(title: closing.title)) else { return }
        }
        if let closing {
            guard fileEdits.confirmDiscarding(unsavedFilesOnlyIn(fileEdits.dirtyBuffers(for: closing),
                                                                 closingComparison: closing.id),
                                              before: .close(title: closing.title)) else { return }
        }
        comparisons.removeAll { $0.id == id }
        if route == .comparison(id) { route = .welcome }
        if let closing { finishWaiting(for: closing) }
    }

    /// Saving a merge that `git mergetool` opened finishes it, so git can move on.
    func finishMerge(_ session: MergeSession) {
        guard let comparison = comparisons.first(where: { $0.mergeSession === session }) else { return }
        closeComparison(comparison.id)
    }

    /// The unsaved files among `buffers` that no other open tab still shows (an open comparison
    /// of the file, a folder comparison or changeset holding it, or the open repository), so
    /// closing one tab never asks about, or drops, edits another one is showing.
    private func unsavedFilesOnlyIn(_ buffers: [FileEditBuffer], closingComparison: UUID? = nil,
                                    closingChangeset: UUID? = nil) -> [FileEditBuffer] {
        guard !buffers.isEmpty else { return [] }
        var shown = Set<URL>()
        for comparison in comparisons where comparison.id != closingComparison {
            shown.formUnion(fileEdits.dirtyBuffers(for: comparison).map { $0.url })
        }
        var folders = changesets.filter { $0.id != closingChangeset && ($0.a.isWorkingCopy || $0.b.isWorkingCopy) }
            .map { $0.repo.url }
        if let repo { folders.append(repo.url) }
        shown.formUnion(fileEdits.dirtyBuffers(under: folders).map { $0.url })
        return buffers.filter { !shown.contains($0.url) }
    }

    /// Open merges whose choices or Result edits have not been saved.
    var mergesWithUnsavedChanges: [Comparison] {
        comparisons.filter { $0.mergeSession?.hasUnsavedChanges == true }
    }

    func closeChangeset(_ id: UUID) {
        // Only a changeset with a working-copy side can have edited anything.
        if let closing = changeset(id), closing.a.isWorkingCopy || closing.b.isWorkingCopy {
            guard fileEdits.confirmDiscarding(unsavedFilesOnlyIn(fileEdits.dirtyBuffers(under: [closing.repo.url]),
                                                                 closingChangeset: id),
                                              before: .close(title: closing.title)) else { return }
        }
        changesets.removeAll { $0.id == id }
        changesetRefreshes.cancel(id)
        if route == .changeset(id) { route = .welcome }
        persistOpenChangesets()
    }

    // MARK: - Repository

    // Opening a repository runs several git commands (rev-parse, refs). They are hopped off the
    // main actor so the sidebar click never blocks the run loop. The route flips once they finish.
    func openRepository(at url: URL) {
        let request = UUID()
        repositoryOpenRequest = request
        Task { await openRepositoryImpl(at: url, request: request) }
    }

    private func openRepositoryImpl(at url: URL, request: UUID) async {
        guard await offMain({ GitRepository.isRepository(url) }) else {
            guard request == repositoryOpenRequest else { return }
            errorMessage = "“\(url.lastPathComponent)” is not a git repository."
            return
        }
        guard request == repositoryOpenRequest else { return }
        let probe = GitRepository(url: url)
        let info = await offMain { () -> (name: String, refs: [GitRef], root: URL) in
            let root = (try? probe.root()) ?? url
            return (root.lastPathComponent, (try? probe.refs()) ?? [], root)
        }
        guard request == repositoryOpenRequest else { return }
        // Store the repository keyed on its working-tree root, so `rootURL` (used by makeComparison
        // in view bodies) is just `url` and never has to run git on the main thread.
        repo = GitRepository(url: info.root)
        repoName = info.name
        repoRefs = info.refs
        openRepoPath = info.root.standardizedFileURL.path
        projects.record(name: info.name, url: info.root)
        route = .repository
    }

    func openProject(_ project: RecentProject) {
        openRepository(at: project.url)
    }

    func refreshRefs() {
        guard let repo else { return }
        Task {
            let refs = await offMain { (try? repo.refs()) ?? [] }
            guard self.repo?.url == repo.url else { return }
            repoRefs = refs
        }
    }

    // MARK: - Custom comparison

    func runCustomComparison(a: CustomSide, b: CustomSide, sinceMergeBase: Bool = false,
                             name: String? = nil) {
        guard let repo else { return }
        let request = UUID()
        repositoryOpenRequest = request
        let expectedRoute = route
        Task {
            let outcome = await offMain { () -> (ResolvedChangeset?, String?) in
                do { return (try repo.customChangeset(a: a, b: b, sinceMergeBase: sinceMergeBase), nil) }
                catch { return (nil, error.localizedDescription) }
            }
            guard repositoryOpenRequest == request,
                  self.repo?.url == repo.url,
                  route == expectedRoute else { return }
            if let resolved = outcome.0 {
                let title = name ?? CustomSide.title(a: a, b: b, sinceMergeBase: sinceMergeBase,
                                                          refs: repoRefs)
                openChangeset(OpenChangeset(title: title, subtitle: repoName, repo: repo,
                                            a: a, b: b, sinceMergeBase: sinceMergeBase,
                                            resolved: resolved))
            } else {
                errorMessage = outcome.1
            }
        }
    }

    func saveCustomComparison(name: String, a: CustomSide, b: CustomSide, sinceMergeBase: Bool = false) {
        guard let repo else { return }
        Task {
            let root = await offMain { (try? repo.root()) ?? repo.url }
            store.add(SavedComparison(name: name, repoPath: root.standardizedFileURL.path,
                                      a: a, b: b, sinceMergeBase: sinceMergeBase, createdAt: Date()))
        }
    }

    func openSaved(_ saved: SavedComparison) {
        let request = UUID()
        repositoryOpenRequest = request
        Task { await openSavedImpl(saved, request: request) }
    }

    private func openSavedImpl(_ saved: SavedComparison, request: UUID) async {
        let probe = GitRepository(url: saved.repoURL)
        guard await offMain({ GitRepository.isRepository(saved.repoURL) }) else {
            guard request == repositoryOpenRequest else { return }
            errorMessage = "The repository for “\(saved.name)” could not be found."
            return
        }
        guard request == repositoryOpenRequest else { return }
        let info = await offMain { () -> (name: String, refs: [GitRef], root: URL) in
            let root = (try? probe.root()) ?? saved.repoURL
            return (root.lastPathComponent, (try? probe.refs()) ?? [], root)
        }
        guard request == repositoryOpenRequest else { return }
        // Keyed on the working-tree root so makeComparison's rootURL never runs git (see GitChangeset).
        let repository = GitRepository(url: info.root)
        let outcome = await offMain { () -> (ResolvedChangeset?, String?) in
            do {
                return (try repository.customChangeset(a: saved.a, b: saved.b,
                                                       sinceMergeBase: saved.sinceMergeBase), nil)
            }
            catch { return (nil, error.localizedDescription) }
        }
        guard request == repositoryOpenRequest else { return }
        if let resolved = outcome.0 {
            // Commit repository state only after every fallible/async step has succeeded. A saved
            // comparison that was cancelled by newer navigation must not leave its repository
            // installed behind the currently visible route.
            repo = repository
            repoName = info.name
            repoRefs = info.refs
            openRepoPath = info.root.standardizedFileURL.path
            projects.record(name: info.name, url: info.root)
            openChangeset(OpenChangeset(title: saved.name, subtitle: saved.repoName,
                                        repo: repository, a: saved.a, b: saved.b,
                                        sinceMergeBase: saved.sinceMergeBase,
                                        resolved: resolved))
        } else {
            errorMessage = outcome.1
        }
    }

    // MARK: - File pickers

    func chooseFiles(mode: PickMode) {
        switch mode {
        case .text, .image:
            guard let a = pickFile(prompt: "Choose original (A)"),
                  let b = pickFile(prompt: "Choose modified (B)") else { return }
            open(Comparison.make(a: .file(a), b: .file(b)))
        case .folder:
            guard let a = pickFolder(prompt: "Choose folder A"),
                  let b = pickFolder(prompt: "Choose folder B") else { return }
            open(Comparison.make(a: .file(a), b: .file(b)))
        case .merge:
            guard let base = pickFile(prompt: "Choose base (common ancestor)"),
                  let left = pickFile(prompt: "Choose left (mine)"),
                  let right = pickFile(prompt: "Choose right (theirs)") else { return }
            open(Comparison.merge(base: .file(base), left: .file(left), right: .file(right)))
        case .repository:
            guard let folder = pickFolder(prompt: "Choose a git repository") else { return }
            openRepository(at: folder)
        case .pastedText:
            newPastedTextComparison()
        }
    }

    enum PickMode { case text, pastedText, image, folder, merge, repository }

    private func pickFile(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func pickFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
