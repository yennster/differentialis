import SwiftUI

/// Two versions of a Markdown file as they read when rendered, with changed blocks marked.
struct MarkdownPreviewView: View {
    let a: ComparisonSource
    let b: ComparisonSource
    /// Extra controls appended to the toolbar (the pasted-text comparison's Edit / Diff / Preview switch).
    var accessory: AnyView? = nil
    @Environment(\.changesetRefresh) private var changesetRefresh
    @Environment(\.changesetRevision) private var changesetRevision
    @Environment(\.fileModeStatus) private var fileModeStatus
    @Environment(\.comparisonViewAs) private var viewAs
    @Environment(AppModel.self) private var model
    // The text diff's own layout, so switching between the two keeps it.
    @AppStorage("diffLayoutUnified") private var unified = false
    @AppStorage("diffSplitFraction") private var splitFraction = 0.5
    @AppStorage(MarkdownPreviewStyle.storageKey) private var style = MarkdownPreviewStyle.tinted
    @AppStorage(MarkdownPreviewLayout.storageKey) private var layout = MarkdownPreviewLayout.page
    @State private var loaded: Loaded?
    @State private var failure: Failure?
    @State private var loadedSources: [ComparisonSource]?
    @State private var loadRequest: UUID?
    @State private var currentChange: Int?
    @FocusState private var focused: Bool

    private struct Loaded: Sendable {
        var diff: MarkdownDiff
        /// Code colors for each row's code blocks, by line.
        var tokens: [UUID: CodeTokens]
        var sameBytes: Bool
        /// By `MarkdownPicture.id`.
        var pictures: [String: MarkdownPictureFile]
        var pictureFiles: [ComparisonSource]
        /// Both sides' bytes and which pictures they show, so reloading the same ones leaves the view alone.
        var content: [Data]
        /// The files ⌘S would write.
        var files: [URL]
    }

    private struct CodeTokens: Sendable {
        var left: [[SyntaxToken]] = []
        var right: [[SyntaxToken]] = []
        /// Both versions written as one, for tracked changes.
        var woven: [[SyntaxToken]] = []
    }

    private enum Failure: Error {
        case tooLarge
        case tooComplex
        case notANotebook
        case unreadable(String)
    }

    private struct LoadKey: Hashable {
        let a: ComparisonSource
        let b: ComparisonSource
        let revision: Int
        /// Unsaved edits made in the text diff show here too.
        let edits: Int
    }

    private var loadKey: LoadKey {
        LoadKey(a: a, b: b, revision: changesetRevision, edits: model.fileEdits.revision)
    }

    var body: some View {
        VStack(spacing: 0) {
            PathBar(a: a, b: b, splitFraction: unified ? 0.5 : splitFraction) { toolbar }
            Divider().opacity(0.4)
            content.codeFontZoomGesture()
        }
        .task(id: loadKey) { await load() }
        .onSourceFilesChange([a, b] + (loaded?.pictureFiles ?? [])) {
            if let changesetRefresh, changesetRefresh.coversDiskChanges {
                changesetRefresh()
            } else {
                fileModeStatus?.refresh()
                await load()
            }
        }
        .focusedSceneValue(\.diffCommands, DiffCommandActions(
            nextChange: changeIDs.isEmpty ? nil : { navigate(1) },
            prevChange: changeIDs.isEmpty ? nil : { navigate(-1) },
            toggleLayout: { unified.toggle() },
            refresh: { refresh() },
            save: editedBuffers.isEmpty ? nil : { save() }))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress("]") { navigate(1); return .handled }
        .onKeyPress("[") { navigate(-1); return .handled }
        .environment(\.openURL, OpenURLAction { url in
            MarkdownLink.openable(url.absoluteString) == nil ? .discarded : .systemAction
        })
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbar: some View {
        if let loaded {
            if !loaded.diff.stats.isIdentical {
                StatChip(text: loaded.diff.stats.summary, color: .primary)
            } else if loaded.sameBytes {
                StatChip(text: "No differences", color: Theme.added)
            } else {
                StatChip(text: "Preview matches", color: Theme.modified)
                    .help("The files differ in ways that don’t show once rendered.")
            }
        }
        if !editedBuffers.isEmpty {
            StatChip(text: "Edited", color: Theme.modified, systemImage: "pencil")
                .help("Unsaved: " + editedBuffers.map { $0.url.lastPathComponent }.joined(separator: ", "))
        }
        HStack(spacing: 6) {
            Button { navigate(-1) } label: { Image(systemName: "chevron.up") }
                .help("Previous change (⌘[)")
                .accessibilityLabel("Previous change")
            Button { navigate(1) } label: { Image(systemName: "chevron.down") }
                .help("Next change (⌘])")
                .accessibilityLabel("Next change")
        }
        .buttonStyle(.borderless)
        .disabled(changeIDs.isEmpty)

        GlassSegmentedControl(
            selection: $unified,
            options: [
                .init(value: false, title: "Split", systemImage: "rectangle.split.2x1"),
                .init(value: true, title: "Unified", systemImage: "list.bullet"),
            ],
            compact: true)
        .fixedSize()

        Menu {
            Picker("Show Changes As", selection: $style) {
                ForEach(MarkdownPreviewStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Layout", selection: $layout) {
                ForEach(MarkdownPreviewLayout.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "highlighter")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show changes as \(style.label.lowercased())")
        .accessibilityLabel("Show Changes As")
        .accessibilityValue(style.label)

        FilePropertiesButton(a: a, b: b)

        if let accessory { accessory }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let loaded {
            if loaded.diff.rows.isEmpty {
                ContentUnavailableView("Nothing to preview", systemImage: Comparison.symbol(for: .markdown))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows(loaded)
            }
        } else if let failure {
            failureState(failure)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func failureState(_ failure: Failure) -> some View {
        ContentUnavailableView {
            switch failure {
            case .tooLarge: Label("Too large to preview", systemImage: "doc.text.magnifyingglass")
            case .tooComplex: Label("Too complex to preview", systemImage: "doc.text.magnifyingglass")
            case .notANotebook: Label("Couldn’t read this notebook", systemImage: "exclamationmark.triangle")
            case .unreadable: Label("Couldn’t load files", systemImage: "exclamationmark.triangle")
            }
        } description: {
            if case .unreadable(let reason) = failure { Text(reason) }
        } actions: {
            if let viewAs {
                Button("View as Text") { viewAs.choose(.text) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rows(_ loaded: Loaded) -> some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(loaded.diff.rows) { row in
                            rowView(row, in: loaded, width: geo.size.width)
                                .id(row.id)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: currentChangeID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .overlay(alignment: .topLeading) {
                if !unified { ColumnSplitHandle(fraction: $splitFraction, width: geo.size.width) }
            }
        }
        .background(Theme.well)
    }

    @ViewBuilder
    private func rowView(_ row: MarkdownDiffRow, in loaded: Loaded, width: CGFloat) -> some View {
        let tokens = loaded.tokens[row.id] ?? CodeTokens()
        let old = row.left.map {
            MarkdownBlockView(id: row.id, version: .old, block: $0, removed: row.leftMarks,
                              whole: row.kind == .deleted ? .removed : nil, style: style, layout: layout, tokens: tokens.left,
                              pictures: loaded.pictures)
        }
        let new = row.right.map {
            MarkdownBlockView(id: row.id, version: .new, block: $0, added: row.rightMarks,
                              whole: row.kind == .inserted ? .added : nil, style: style, layout: layout, tokens: tokens.right,
                              pictures: loaded.pictures)
        }
        Group {
            if !unified {
                HStack(spacing: 0) {
                    cell(old, kind: row.kind)
                        .frame(width: max(0, (width * splitFraction - 0.5).rounded()))
                    Rectangle().fill(.primary.opacity(0.06)).frame(width: 1)
                    cell(new, kind: row.kind)
                }
            } else {
                unifiedRow(row, old: old, new: new, tokens: tokens, pictures: loaded.pictures)
            }
        }
        .background(row.id == currentChangeID ? Theme.brand.opacity(0.12) : .clear)
    }

    @ViewBuilder
    private func unifiedRow(_ row: MarkdownDiffRow, old: MarkdownBlockView?, new: MarkdownBlockView?,
                            tokens: CodeTokens, pictures: [String: MarkdownPictureFile]) -> some View {
        if row.kind != .modified {
            cell(new ?? old, kind: row.kind)
        } else if style == .tracked, let woven = row.woven {
            cell(MarkdownBlockView(id: row.id, version: .woven, block: woven.block, removed: woven.removed,
                                   added: woven.added, style: style, layout: layout, tokens: tokens.woven,
                                   pictures: pictures), kind: .modified)
        } else if style == .cards {
            framed(VStack(alignment: .leading, spacing: 4) {
                old?.equatable().opacity(0.6)
                Divider()
                new?.equatable()
            }, kind: .modified)
        } else {
            VStack(spacing: 0) {
                cell(old, kind: .deleted)
                cell(new, kind: .inserted)
            }
        }
    }

    /// One version of a row's block, or the empty half beside one that only the other side has.
    @ViewBuilder
    private func cell(_ block: MarkdownBlockView?, kind: DiffRow.Kind) -> some View {
        if let block {
            framed(block.equatable(), kind: kind)
        } else {
            Rectangle().fill(style == .tinted ? Theme.well : .clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }

    /// Marks a block as changed, the way the chosen style does.
    private func framed(_ content: some View, kind: DiffRow.Kind) -> some View {
        let color = Theme.color(for: kind)
        let isCard = style == .cards && kind.isChange
        return content
            .padding(.leading, unified ? 40 : 22)
            .padding(.trailing, unified ? 40 : 18)
            .padding(.top, isCard ? 22 : 0)
            .padding(.bottom, isCard ? 7 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { if style == .tinted { Theme.fill(for: kind) } }
            .background(alignment: .leading) {
                switch style {
                case .tinted: Rectangle().fill(color).frame(width: 2.5)
                case .tracked: Capsule().fill(color).frame(width: 3.5).padding(.vertical, 4).padding(.leading, unified ? 24 : 9)
                case .cards: EmptyView()
                }
            }
            .overlay(alignment: .topLeading) {
                if isCard {
                    card(Self.label(for: kind), color: color)
                        .padding(.horizontal, unified ? 24 : 8)
                        .padding(.vertical, 3)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Self.label(for: kind))
    }

    private func card(_ label: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 9)
            .strokeBorder(color, lineWidth: 1.5)
            .overlay(alignment: .topLeading) {
                Text(label)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Theme.badgeForeground)
                    .padding(.horizontal, 9).padding(.vertical, 2)
                    .background(color, in: UnevenRoundedRectangle(topLeadingRadius: 9, bottomTrailingRadius: 9))
            }
            .accessibilityHidden(true)
    }

    private static func label(for kind: DiffRow.Kind) -> String {
        switch kind {
        case .equal: return ""
        case .inserted: return "Added"
        case .deleted: return "Removed"
        case .modified: return "Changed"
        }
    }

    // MARK: - Navigation

    private var changeIDs: [UUID] { loaded?.diff.changeIDs ?? [] }

    private var currentChangeID: UUID? {
        currentChange.flatMap { $0 < changeIDs.count ? changeIDs[$0] : nil }
    }

    private func navigate(_ delta: Int) {
        let count = changeIDs.count
        guard count > 0 else { return }
        currentChange = currentChange.map { ($0 + delta + count) % count } ?? (delta > 0 ? 0 : count - 1)
    }

    // MARK: - Loading and saving

    private var editedBuffers: [FileEditBuffer] { model.fileEdits.dirtyBuffers(for: [a, b], shown: loaded?.files ?? []) }

    private func save() {
        let buffers = editedBuffers
        guard !buffers.isEmpty else { return }
        if model.fileEdits.saveInteractively(buffers) { changesetRefresh?() }
    }

    /// Inside an open changeset, its refresh also reloads this file (see `loadKey`). Unsaved edits stay:
    /// a side that has them shows them, not the file.
    private func refresh() {
        if let changesetRefresh { changesetRefresh() } else { fileModeStatus?.refresh(); Task { await load() } }
    }

    private func load() async {
        let request = UUID()
        loadRequest = request
        let a = a, b = b
        // Reloading the same files keeps the old preview up until the new one is ready.
        if loadedSources != [a, b] {
            loaded = nil
            failure = nil
            currentChange = nil
        }
        let shown = loaded?.content
        let aUnsaved = model.fileEdits.dirtyBuffer(for: a).map { (file: $0.file, text: $0.text) }
        let bUnsaved = model.fileEdits.dirtyBuffer(for: b).map { (file: $0.file, text: $0.text) }
        let result = await offMainCancellable { () -> Result<Loaded?, Failure> in
            do {
                let left = try FileEditStore.load(a, unsaved: aUnsaved)
                let right = try FileEditStore.load(b, unsaved: bUnsaved)
                var content = [left.data, right.data]
                // With more than the two files' own, there are pictures, which may be other ones now.
                if content == shown { return .success(nil) }
                guard !Task.isCancelled else { return .success(nil) }
                var old = try Self.blocks(left.text, of: a)
                guard !Task.isCancelled else { return .success(nil) }
                var new = try Self.blocks(right.text, of: b)
                guard !Task.isCancelled else { return .success(nil) }
                let oldImages = old.flatMap(\.images), newImages = new.flatMap(\.images)
                var pictures: [String: MarkdownPictureFile] = [:]
                var files: [ComparisonSource] = []
                // Only when both sides have a place to look: one side's alone would all seem new.
                if let left = MarkdownPicture.read(oldImages, in: a, side: "a"),
                   let right = MarkdownPicture.read(newImages, in: b, side: "b") {
                    old = old.map { $0.showing(left.pictures) }
                    new = new.map { $0.showing(right.pictures) }
                    files = left.files + right.files
                    for (images, side) in [(oldImages, left), (newImages, right)] {
                        let found = images.compactMap { side.pictures[ExactText($0)] }
                        content += found.map { Data($0.id.utf8) }
                        for picture in found where pictures[picture.id] == nil {
                            pictures[picture.id] = picture.data.flatMap(MarkdownPictureFile.init)
                        }
                    }
                    if content == shown { return .success(nil) }
                }
                guard !Task.isCancelled else { return .success(nil) }
                let diff = MarkdownDiff(old, new)
                return .success(Loaded(diff: diff, tokens: Self.tokens(diff),
                                       sameBytes: a.isAbsent == b.isAbsent && left.data == right.data,
                                       pictures: pictures,
                                       pictureFiles: files,
                                       content: content,
                                       files: [left, right].compactMap { $0.editing?.file?.url }))
            } catch is MarkdownParser.TooComplex {
                return .failure(.tooComplex)
            } catch Notebook.Failure.notANotebook {
                return .failure(.notANotebook)
            } catch Notebook.Failure.tooLarge {
                return .failure(.tooLarge)
            } catch {
                return .failure(.unreadable(error.localizedDescription))
            }
        }
        guard !Task.isCancelled, request == loadRequest else { return }
        loadedSources = [a, b]
        switch result {
        case .success(let new):
            guard let new else { return }
            loaded = new
            failure = nil
            if let current = currentChange {
                currentChange = new.diff.changeIDs.isEmpty ? nil : min(current, new.diff.changeIDs.count - 1)
            }
        case .failure(let reason):
            loaded = nil
            failure = reason
        }
    }

    /// Reads one side by the kind of file it is: MDX and notebooks aren't plain Markdown.
    nonisolated private static func blocks(_ text: String, of source: ComparisonSource) throws -> [MarkdownBlock] {
        guard source.isNotebook else {
            guard text.utf8.count <= MarkdownParser.maximumBytes else { throw Notebook.Failure.tooLarge }
            return try MarkdownParser.blocks(text, isMDX: source.isMDX)
        }
        if text.allSatisfy(\.isWhitespace) { return [] }
        let notebook = try Notebook(Data(text.utf8))
        let size = notebook.cells.reduce(0) { $0 + $1.source.utf8.count }
        guard size <= MarkdownParser.maximumBytes else { throw Notebook.Failure.tooLarge }
        return try notebook.blocks {
            try Task.checkCancellation()
            return try MarkdownParser.blocks($0)
        }
    }

    nonisolated private static func tokens(_ diff: MarkdownDiff) -> [UUID: CodeTokens] {
        func tokens(_ block: MarkdownBlock?) -> [[SyntaxToken]] {
            guard case .code(let name?, let text)? = block?.content,
                  let language = SyntaxLanguage(fenceInfo: Array(name)[...]) else { return [] }
            return SyntaxHighlighter.tokenize(text: text, language: language)
        }
        var result: [UUID: CodeTokens] = [:]
        for row in diff.rows {
            let code = CodeTokens(left: tokens(row.left), right: tokens(row.right), woven: tokens(row.woven?.block))
            if !code.left.isEmpty || !code.right.isEmpty { result[row.id] = code }
        }
        return result
    }
}
