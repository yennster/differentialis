import SwiftUI

/// Shown when at least one side isn't text or an image. Rather than line-diffing binary bytes into
/// garbage, it sums up each side (format, size, SHA-256), whether they match, and where they first
/// differ. Two binary property lists can also be compared as XML, in Contents.
struct BinaryComparisonView: View {
    let a: ComparisonSource
    let b: ComparisonSource

    private struct LoadKey: Hashable {
        var a: ComparisonSource
        var b: ComparisonSource
        var revision: Int
    }

    /// The two property lists as XML.
    private struct PropertyListPair: Sendable {
        var a: String
        var b: String
    }

    private struct ContentsKey: Equatable {
        var a: ComparisonSource
        var b: ComparisonSource
        /// Carries both hashes, so files that reload to the same bytes keep their text.
        var result: BinaryComparisonResult?
        var isShown: Bool
        /// Goes up when a refresh follows a failure, so the same bytes are tried again.
        var attempt: Int
    }

    private struct LoadedContents {
        var key: ContentsKey
        var lists: Result<PropertyListPair, Error>
    }

    @State private var result: BinaryComparisonResult?
    @State private var loadRequest: UUID?
    /// The sources `result` describes: reloading the same ones (a refresh, a change on disk) keeps
    /// it on screen until the new one is ready.
    @State private var loadedSources: [ComparisonSource]?
    /// The sources Contents was chosen for. Other files start in Summary.
    @State private var contentsSources: [ComparisonSource]?
    @State private var contents: LoadedContents?
    @State private var contentsAttempt = 0
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(\.fileModeStatus) private var fileModeStatus

    private var loadKey: LoadKey {
        LoadKey(a: a, b: b, revision: changesetRevision)
    }

    private var showsContents: Bool {
        contentsSources == [a, b] && result?.isPropertyLists == true
    }

    private var contentsKey: ContentsKey {
        ContentsKey(a: a, b: b, result: result, isShown: showsContents, attempt: contentsAttempt)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsContents, case .success(let lists)? = contents?.lists {
                contentsDiff(lists)
            } else {
                summary
            }
        }
        .task(id: loadKey) { await load() }
        .task(id: contentsKey) { await loadContents() }
        .onSourceFilesChange([a, b]) {
            if let changesetRefresh, changesetRefresh.coversDiskChanges {
                changesetRefresh()
            } else {
                fileModeStatus?.refresh()
                await load()
            }
        }
    }

    /// Inside an open changeset, its refresh also reloads this file (see loadKey).
    private func refresh() {
        if let changesetRefresh { changesetRefresh() } else { fileModeStatus?.refresh(); Task { await load() } }
    }

    private var summary: some View {
        VStack(spacing: 0) {
            PathBar(a: a, b: b) {
                HStack(spacing: 8) {
                    if let result {
                        let style = verdictStyle(result.verdict)
                        StatChip(text: style.chip, color: style.color, systemImage: style.icon)
                    }
                    if result?.isPropertyLists == true { contentsSwitch }
                    FilePropertiesButton(a: a, b: b)
                }
            }
            Divider().opacity(0.4)
            if showsContents {
                contentsPlaceholder
            } else {
                content
            }
        }
        // Not on the whole view: the text diff in Contents has its own, which these would hide.
        .focusedSceneValue(\.diffCommands, DiffCommandActions(refresh: { refresh() }))
    }

    private var contentsSwitch: some View {
        GlassSegmentedControl(
            selection: Binding(get: { showsContents }, set: { contentsSources = $0 ? [a, b] : nil }),
            options: [
                .init(value: false, title: "Summary", systemImage: "doc"),
                .init(value: true, title: "Contents", systemImage: "list.bullet.indent"),
            ],
            compact: true)
        .fixedSize()
        .help("Compare the files, or the property lists in them as XML")
    }

    private func contentsDiff(_ lists: PropertyListPair) -> some View {
        TextComparisonView(
            a: .text(content: lists.a, name: a.name), b: .text(content: lists.b, name: b.name),
            rendition: TextRendition(
                a: a, b: b, language: .xml,
                matchMessage: result?.verdict == .identical ? "A and B have the same contents."
                    : "A and B read as the same XML, but the files’ bytes differ.",
                refresh: { refresh() }),
            accessory: AnyView(contentsSwitch))
    }

    /// Contents before there is any: still reading, or why it can't be shown.
    @ViewBuilder
    private var contentsPlaceholder: some View {
        if case .failure(let error)? = contents?.lists {
            ContentUnavailableView("Couldn’t show contents", systemImage: "exclamationmark.triangle",
                                   description: Text(error.localizedDescription))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func verdictStyle(_ verdict: BinaryComparisonVerdict)
        -> (chip: String, color: Color, icon: String, message: String)
    {
        switch verdict {
        case .identical:
            return ("Identical", Theme.added, "checkmark.seal.fill", "These binary files are identical.")
        case .different:
            return ("Different", Theme.modified, "not.equal", "These binary files differ.")
        case .added:
            return ("Added", Theme.added, "plus.circle.fill", "This binary file was added.")
        case .removed:
            return ("Removed", Theme.removed, "minus.circle.fill", "This binary file was removed.")
        case .absent:
            return ("Absent", .secondary, "doc", "Neither side has a file.")
        case .unavailable:
            return ("Unavailable", Theme.conflict, "exclamationmark.triangle.fill",
                    "One or both binary files couldn’t be read.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let result {
            let style = verdictStyle(result.verdict)
            VStack(spacing: 18) {
                Image(systemName: result.verdict == .different ? "doc.on.doc" : style.icon)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(style.color)
                VStack(spacing: 5) {
                    Text(style.message)
                        .font(.system(size: 15, weight: .semibold))
                    ForEach([result.sizeChange, result.firstDifferenceText].compactMap { $0 }, id: \.self) { detail in
                        Text(detail)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                HStack(spacing: 0) {
                    sideCard("A", result.a, accent: Theme.removed)
                    sideCard("B", result.b, accent: Theme.modified)
                }
                .frame(maxWidth: 620)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(40)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The exact count, and a rounded size once that is easier to read.
    private func sizeText(_ size: Int64) -> String {
        let exact = BinaryComparisonResult.byteCount(size)
        guard size >= 1_000 else { return exact }
        return "\(exact) (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))"
    }

    private func sideCard(_ label: String, _ info: BinarySideState, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.badgeForeground)
                .frame(width: 22, height: 22)
                .background(accent, in: RoundedRectangle(cornerRadius: 5))
            switch info {
            case let .present(size, sha, format):
                Text(sizeText(size))
                    .font(.system(size: 13, weight: .semibold))
                    .textSelection(.enabled)
                if let format {
                    Text(format.name).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(sha)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .help("SHA-256: \(sha)")
                    Button { Pasteboard.copy(sha) } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 10.5))
                    }
                    .buttonStyle(.borderless)
                    .help("Copy SHA-256")
                    .accessibilityLabel("Copy SHA-256 of \(label)")
                }
            case .absent:
                Text("Not present").font(.system(size: 12)).foregroundStyle(.secondary)
            case .unreadable:
                Text("Couldn’t read").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .padding(8)
    }

    private func load() async {
        let request = UUID()
        loadRequest = request
        if loadedSources != [a, b] {
            result = nil
            contents = nil
        }
        let a = a, b = b
        let key = loadKey
        let loaded = await offMainCancellable { BinaryComparisonResult.load(a, b) }
        guard !Task.isCancelled, request == loadRequest, key == loadKey, let loaded else { return }
        result = loaded
        loadedSources = [a, b]
        if case .failure? = contents?.lists { contentsAttempt += 1 }
    }

    /// Makes the property lists' text once Contents shows them. The last text stays up while files
    /// that changed are read again.
    private func loadContents() async {
        let key = contentsKey
        guard key.isShown else { return }
        // Text already made for these bytes; a failure is tried again.
        if contents?.key == key, case .success? = contents?.lists { return }
        let a = a, b = b
        let sizes = [key.result?.a, key.result?.b].map { side -> Int64 in
            if case .present(let size, _, _)? = side { return size } else { return 0 }
        }
        let loaded = await offMainCancellable { () -> Result<PropertyListPair, Error> in
            Result {
                guard sizes.allSatisfy({ $0 <= Int64(PropertyListText.maxFileSize) }) else {
                    throw PropertyListText.Failure.tooLarge
                }
                return PropertyListPair(a: try PropertyListText.xml(from: a.loadData()),
                                        b: try PropertyListText.xml(from: b.loadData()))
            }
        }
        guard !Task.isCancelled, key == contentsKey else { return }
        contents = LoadedContents(key: key, lists: loaded)
    }
}
